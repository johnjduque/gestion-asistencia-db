USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_grupo_paginado
--
-- Clasificacion:
--   NON_GOLDEN_PATH_EXTENSION        Consulta paginada institucional
--   READ_QUERY_RESULTSET             Retorna conjunto de filas + totalRegistros
--
-- Proposito:
--   Búsqueda, programación e historial paginado de sesiones de clase para un grupo
--   académico consumiendo uv_auth_sesion. Aplica preservación estricta de SESSION_CONTEXT.
--   CULM-001 B.1 (CONTRACT §2.7.7): agrega al final estaCancelada, codigoTipoCancelacion, motivoCancelacion,
--   nombreDiaFestivo y fechaCancelacionUtc desde uv_sesion_estado (las sesiones canceladas se siguen listando).
--   CULM-001 / DEC-065 (2): un usuario que solo tiene perfil ESTUDIANTE no ve las sesiones extraordinarias pendientes de aprobacion
--   ni las rechazadas por el coordinador (nunca se le anunciaron); docente, coordinador y demas perfiles las ven (con su estado).
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): PASO n, IF con BEGIN/END y solicitud de sesion por uv_solicitud_sesion_registro y
-- uv_estado_solicitud_sesion (antes, las tablas). Mismas columnas y mismas filas.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_grupo_paginado]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idGrupo                 UNIQUEIDENTIFIER,
    @fechaDesde              DATETIME2        = NULL,
    @fechaHasta              DATETIME2        = NULL,
    @numeroSemana            INT              = NULL,
    @numeroPagina            INT              = 1,
    @tamanoPagina            INT              = 10
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    -- Paginación normalizada
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 10 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;

    -- Filtros normalizados
    DECLARE @filtroFechaDesde DATETIME2 = @fechaDesde;
    DECLARE @filtroFechaHasta DATETIME2 = @fechaHasta;
    DECLARE @filtroSemana INT = @numeroSemana;

    -- Control de diagnóstico y contexto
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @esSoloEstudiante BIT = 0;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validación obligatoria de identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validación obligatoria de usuario ejecutor
        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: Validación obligatoria de idGrupo
        IF @estadoResultado = 1 AND (@idGrupoDefecto IS NULL OR @idGrupoDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'Grupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- Rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4 (DEC-065 (2)): perfil exclusivamente ESTUDIANTE => se ocultan las sesiones extraordinarias no aprobadas
        IF EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil up WHERE up.idUsuario = @idUsuarioDefecto AND UPPER(up.nombrePerfil) = 'ESTUDIANTE')
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil up WHERE up.idUsuario = @idUsuarioDefecto AND UPPER(up.nombrePerfil) <> 'ESTUDIANTE')
        BEGIN
            SET @esSoloEstudiante = 1;
        END

        -- PASO 5: Establecer identidad temporal en contexto para uv_auth_sesion
        EXEC dbo.usp_establecer_contexto_usuario_ejecutor @p_idUsuario = @idUsuarioDefecto;

        -- PASO 6: Consulta optimizada de sesiones sobre la vista securizada
        SELECT
            s.id,
            s.idGrupo,
            s.codigoGrupo,
            s.nombreGrupo,
            s.nombre,
            s.numero,
            s.codigo,
            s.numeroSemana,
            s.fechaHoraInicio,
            s.fechaHoraFin,
            COUNT(1) OVER() AS totalRegistros,
            -- CULM-001 B.1 (CONTRACT §2.7.7): estado de la sesion desde uv_sesion_estado
            se.estaCancelada,
            se.codigoTipoCancelacion,
            se.motivoCancelacion,
            se.nombreDiaFestivo,
            se.fechaCancelacionUtc
        FROM dbo.uv_auth_sesion s
        INNER JOIN dbo.uv_sesion_estado se ON se.idSesion = s.id
        WHERE s.idGrupo = @idGrupoDefecto
          AND se.solicitudRechazada = 0   -- BD-6: una solicitud rechazada nunca existio como clase (no entra al cronograma ni al selector)
          AND (@filtroFechaDesde IS NULL OR s.fechaHoraInicio >= @filtroFechaDesde)
          AND (@filtroFechaHasta IS NULL OR s.fechaHoraFin <= @filtroFechaHasta)
          AND (@filtroSemana IS NULL OR s.numeroSemana = @filtroSemana)
          AND (@esSoloEstudiante = 0
               OR NOT EXISTS (SELECT 1 FROM dbo.uv_solicitud_sesion_registro ssol
                              INNER JOIN dbo.uv_estado_solicitud_sesion esol ON esol.id = ssol.idEstado
                              WHERE ssol.idSesion = s.id AND esol.esAprobada = 0))
        ORDER BY s.fechaHoraInicio ASC, s.numero ASC, s.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;

        -- PASO 7: Restaurar el contexto previo
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;

    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): restaurar el contexto previo y propagar el error al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO
