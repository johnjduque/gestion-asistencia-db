USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_buscar_estudiantes_institucion_paginado (HU157 buscador de estudiantes del administrador)
--
-- Una fila por estudiante de la institucion del administrador ejecutor con las facultades y programas en que esta
-- matriculado y su numero de grupos. Es la entrada a la ficha unificada (usp_consultar_historial_estudiante).
-- @busqueda compara contra nombre, documento y correo, sin distinguir mayusculas ni tildes (H-28, H-30); @idFacultad y @estaActivo acotan el resultado.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil ADMINISTRADOR; filas de uv_auth_estudiante (fail-closed) restringidas a la institucion que
-- administra (uv_administrador). El decano usa su propio directorio (/decano/estudiantes).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- P3 regresion 2026-11-22 (D1): facultades y programas salen solo de los EstudiantePrograma del estudiante (tieneVinculoPrograma = 1);
-- uv_estudiante expande cada grupo a TODOS los programas de su asignatura compartida y inflaba la lista. totalGrupos sigue contando sus grupos.
-- H-24 (E2E 2026-11-30): el universo es todo estudiante con EstudiantePrograma en la institucion, tenga o no grupos (uv_estudiante aporta una
-- fila sin grupo por cada programa donde el estudiante no tiene matriculas); un estudiante sin grupos aparece con totalGrupos = 0.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): PASO n y comentario del CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_buscar_estudiantes_institucion_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idFacultad         UNIQUEIDENTIFIER = NULL,
    @estaActivo         BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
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
            @codigoPerfilRequerido = 'ADMINISTRADOR',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados
        WITH matriculas AS (
            SELECT  e.id, e.idUsuario, e.numeroIdentificacion, e.nombreCompleto, e.estaActivoUsuario,
                    e.idFacultad, e.nombreFacultad, e.nombrePrograma, e.idGrupo, e.tieneVinculoPrograma
            FROM    dbo.uv_auth_estudiante e
            WHERE   e.idInstitucion IN (SELECT a.idInstitucion FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuario)
        ),
        candidatos AS (
            SELECT  m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario,
                    totalGrupos = COUNT(DISTINCT m.idGrupo)
            FROM    matriculas m
            WHERE   (@idFacultad IS NULL OR EXISTS (SELECT 1 FROM matriculas mf WHERE mf.id = m.id AND mf.idFacultad = @idFacultad AND mf.tieneVinculoPrograma = 1))
            GROUP BY m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario
        )
        SELECT
            idEstudiante          = c.id,
            idUsuario             = c.idUsuario,
            numeroIdentificacion  = c.numeroIdentificacion,
            nombreCompleto        = c.nombreCompleto,
            correo                = u.correo,
            estaActivoUsuario     = c.estaActivoUsuario,
            facultades            = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombreFacultad), N', ') WITHIN GROUP (ORDER BY x.nombreFacultad)
                                     FROM (SELECT DISTINCT nombreFacultad FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            programas             = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombrePrograma), N', ') WITHIN GROUP (ORDER BY x.nombrePrograma)
                                     FROM (SELECT DISTINCT nombrePrograma FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            totalGrupos           = c.totalGrupos,
            totalRegistros        = COUNT(*) OVER(),
            -- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
            primerNombre          = u.primerNombre,
            segundoNombre         = u.segundoNombre,
            primerApellido        = u.primerApellido,
            segundoApellido       = u.segundoApellido,
            -- Tipo de documento (codigo corto: CC, TI...), al final para no mover las columnas previas
            tipoIdentificacion    = u.TipoIdentificacion,
            -- E2E H-30: correo verificado (uv_usuario.correoConfirmado); 0 = cuenta con el correo sin verificar. Al final: aditiva.
            correoConfirmado      = CAST(u.correoConfirmado AS BIT)
        FROM candidatos c
        LEFT JOIN dbo.uv_usuario u ON u.id = c.idUsuario
        WHERE
            (@estaActivo IS NULL OR c.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, c.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), c.numeroIdentificacion)) > 0
                OR CHARINDEX(@busquedaFiltro, u.correo COLLATE Latin1_General_100_CI_AI) > 0
            )
        ORDER BY c.nombreCompleto ASC, c.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 3: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): se restaura el contexto y el error, incluido el
        -- rechazo de validacion, se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
