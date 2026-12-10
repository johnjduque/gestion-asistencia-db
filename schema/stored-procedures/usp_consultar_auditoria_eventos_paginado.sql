USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_auditoria_eventos_paginado (HU172 auditoria de cambios de asistencia)
--
-- Eventos de auditoria (quien, cuando, accion, recurso y resultado) de mas reciente a mas antiguo. No hay valores
-- antes/despues: AuditoriaEvento no los guarda (decision de John, 2026-11-04: se consulta el rastro existente).
-- Filtros: rango [@desdeUtc, @hastaUtc) obligatorio (el backend lo acota a 90 dias y por defecto a los ultimos 7),
-- accion (fragmento que la contiene, sin distinguir mayusculas ni tildes; H-62), tipo e id de recurso, usuario, resultado y @soloAsistencia (1 = solo acciones de asistencia).
-- CULM-001 D.6 (CONTRACT v2 §7.3): al final @idCorrelacionEvento (eventos de una correlacion) y @soloAdministracion
-- (1 = solo rutas que empiezan por AUDITORIA/PREFIJO_RUTA_ADMINISTRACION). @soloAsistencia conserva su defecto 1; T-SQL no
-- distingue un defecto de un valor pasado, asi que el backend envia SIEMPRE los dos parametros explicitos y el SP rechaza
-- (THROW, AUD_002) la combinacion @soloAsistencia = 1 AND @soloAdministracion = 1. [SUPUESTO-D-16]: con mas de una
-- Institucion activa falla con AUD_001 y sin filas (la auditoria no tiene ambito por institucion).
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001 / GEN_002).
-- Ambito: solo perfil ADMINISTRADOR (la auditoria es de la plataforma; AuditoriaEvento no tiene institucion).
-- SESSION_CONTEXT: lo fija el interno de validacion; se captura el previo y SIEMPRE se restaura.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO n enteros (antes 1b), PASO en el CATCH e CASE en lugar de ISNULL sobre los parametros.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_auditoria_eventos_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @desdeUtc           DATETIMEOFFSET(7),
    @hastaUtc           DATETIMEOFFSET(7),
    @accion             VARCHAR(120)     = NULL,
    @tipoRecurso        VARCHAR(120)     = NULL,
    @idRecurso          NVARCHAR(120)    = NULL,
    @idUsuarioActor     UNIQUEIDENTIFIER = NULL,
    @resultado          VARCHAR(20)      = NULL,
    @soloAsistencia     BIT              = 1,
    @idCorrelacionEvento UNIQUEIDENTIFIER = NULL,
    @soloAdministracion BIT              = 0
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @accionFiltro            VARCHAR(120) = NULLIF(TRIM(@accion), '');
    -- H-62: la accion se busca por fragmento ("contiene"), sin distinguir mayusculas ni tildes; % _ [ y \ del texto buscado son literales
    DECLARE @accionPatron            NVARCHAR(400) = CASE WHEN @accionFiltro IS NULL THEN NULL
                                                          ELSE N'%' + REPLACE(REPLACE(REPLACE(REPLACE(@accionFiltro, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'[', N'\[') + N'%' END;
    DECLARE @tipoRecursoFiltro       VARCHAR(120) = NULLIF(TRIM(@tipoRecurso), '');
    DECLARE @idRecursoFiltro         NVARCHAR(120) = NULLIF(TRIM(@idRecurso), '');
    DECLARE @resultadoFiltro         VARCHAR(20) = NULLIF(TRIM(@resultado), '');
    DECLARE @idActorFiltro           NVARCHAR(120) = CONVERT(NVARCHAR(120), @idUsuarioActor);
    DECLARE @prefijoAdministracion   NVARCHAR(240) = dbo.ufn_obtener_parametro('AUDITORIA', 'PREFIJO_RUTA_ADMINISTRACION');
    DECLARE @totalInstituciones      INT;
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil ADMINISTRADOR y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2 (D.6): filtros excluyentes (AUD_002) y [SUPUESTO-D-16] una sola Institucion activa (AUD_001)
        IF @estadoResultado = 1 AND CASE WHEN @soloAsistencia IS NULL THEN 0 ELSE @soloAsistencia END = 1 AND CASE WHEN @soloAdministracion IS NULL THEN 0 ELSE @soloAdministracion END = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'AUD_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            SELECT @totalInstituciones = COUNT(1) FROM dbo.uv_institucion WHERE estaActivaInstitucion = 1;
            IF @totalInstituciones <> 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'AUD_001',
                    @p_param1 = @totalInstituciones,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
                SET @estadoResultado = 0;
            END
        END

        -- PASO 3: Rango de fechas obligatorio (GEN_002)
        IF @estadoResultado = 1 AND (@desdeUtc IS NULL OR @hastaUtc IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'rango de fechas',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            a.id,
            a.occurredAt,
            a.actorId,
            a.actorType,
            a.nombreActor,
            a.action,
            a.resourceType,
            a.resourceId,
            a.result,
            a.correlationId,
            a.httpMethod,
            a.path,
            a.httpStatus,
            a.clientIp,
            a.errorCode,
            a.metadata,
            a.esAccionAsistencia,
            totalRegistros = COUNT(*) OVER()
        FROM dbo.uv_auditoria_evento a
        WHERE
            a.occurredAt >= @desdeUtc
            AND a.occurredAt < @hastaUtc
            AND (@soloAsistencia = 0 OR a.esAccionAsistencia = 1)
            AND (CASE WHEN @soloAdministracion IS NULL THEN 0 ELSE @soloAdministracion END = 0 OR (@prefijoAdministracion IS NOT NULL AND LEN(@prefijoAdministracion) > 0
                                                         AND LEFT(a.path, LEN(@prefijoAdministracion)) = @prefijoAdministracion))
            AND (@idCorrelacionEvento IS NULL OR a.correlationId = @idCorrelacionEvento)
            AND (@accionPatron IS NULL OR a.action COLLATE Latin1_General_100_CI_AI LIKE @accionPatron ESCAPE N'\')
            AND (@tipoRecursoFiltro IS NULL OR a.resourceType = @tipoRecursoFiltro)
            AND (@idRecursoFiltro IS NULL OR a.resourceId = @idRecursoFiltro)
            AND (@idActorFiltro IS NULL OR a.actorId = @idActorFiltro)
            AND (@resultadoFiltro IS NULL OR a.result = @resultadoFiltro)
        ORDER BY a.occurredAt DESC, a.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 5: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): restaurar el contexto previo y propagar el error al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
