-- ============================================================================
-- MIGRACION UP 120: E2E P3: ambito del coordinador en tiempo real (V2B-106, F-07) y destinatarios del retiro (F-08)
--   Aplica las definiciones vigentes de los objetos listados.
--   Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 120 UP: E2E P3: ambito del coordinador en tiempo real (V2B-106, F-07) y destinatarios del retiro (F-08)';
GO
-- >>> schema/stored-procedures/usp_consultar_audiencias_realtime_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_audiencias_realtime_grupo (CULM-001 C.1, F-TRX-006; CONTRACT §2.5.10, SUPUESTO-C-11, O-11)
--
-- Audiencias del SSE de un grupo para el usuario autenticado, en una fila: esDocenteTitular (Grupo.docente), esEstudianteActivo
-- (matricula MATRICULA/ESTADO_INSCRITA), esAmbitoLectura (programas del grupo en ufn_programas_ambito_ejecutor: coordinador -> sus
-- programas, decano -> los de su facultad; o administrador activo de la institucion del periodo). Sin RBAC por perfil: un grupo
-- inexistente o ajeno devuelve los tres en 0. THROW 51000 solo si faltan la correlacion o el ejecutor.
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, TRY/CATCH de lectura y lecturas por
-- uv_grupo/uv_docente_identidad/uv_estudiante_grupo/uv_periodo_academico (antes, las tablas); mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_audiencias_realtime_grupo]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion y los parametros obligatorios
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idGrupo IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/idGrupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 2: Resolver las tres audiencias del ejecutor sobre el grupo
        SELECT
            esDocenteTitular = CAST(IIF(EXISTS (SELECT 1 FROM dbo.uv_grupo g INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                                                WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioEjecutor), 1, 0) AS BIT),
            esEstudianteActivo = CAST(IIF(EXISTS (
                SELECT 1 FROM dbo.uv_estudiante_grupo eg
                INNER JOIN dbo.uv_estudiante_identidad e ON e.id = eg.idEstudiante
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoInscrita AND e.idUsuario = @idUsuarioEjecutor), 1, 0) AS BIT),
            esAmbitoLectura = CAST(IIF(
                -- E2E P3 (V2B-106, Ola 3 F-07): el coordinador solo entra por el programa RESPONSABLE del grupo (DEC-077); el de otro
                -- programa de una asignatura compartida (o ajeno) no tiene ambito. El decano conserva todos los programas de su facultad.
                EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo_responsable(@idGrupo) r INNER JOIN dbo.ufn_programas_ambito_ejecutor(@idUsuarioEjecutor) a
                        ON a.idPrograma = r.idPrograma AND a.rol = N'COORDINADOR')
                OR EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo(@idGrupo) pg INNER JOIN dbo.ufn_programas_ambito_ejecutor(@idUsuarioEjecutor) a
                           ON a.idPrograma = pg.idPrograma AND a.rol = N'DECANO')
                OR EXISTS (SELECT 1 FROM dbo.uv_grupo g INNER JOIN dbo.uv_periodo_academico pa ON pa.id = g.idPeriodoAcademico
                           INNER JOIN dbo.uv_administrador ad ON ad.idInstitucion = pa.idInstitucion
                           WHERE g.id = @idGrupo AND ad.idUsuario = @idUsuarioEjecutor AND ad.estaActivoAdministrador = 1), 1, 0) AS BIT);
    END TRY
    BEGIN CATCH
        -- PASO 3: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
-- >>> schema/stored-procedures/usp_consultar_destinatarios_retiro_estudiante_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_destinatarios_retiro_estudiante_grupo  (HU051)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (los parametros invalidos se propagan con THROW).
-- Destinatarios del aviso de retiro: el ESTUDIANTE retirado, el DOCENTE titular del grupo y el COORDINADOR del
-- programa (Grupo -> Asignatura -> SemestrePlanEstudio -> PlanEstudio -> Programa.coordinador). Solo el docente
-- titular obtiene filas (otro ejecutor => 0 filas). No exige matricula activa: se consulta despues del retiro.
-- E2E P3 F-08: el estudiante retirado y el docente se avisan aunque el estudiante no pertenezca a ningun programa del grupo.
-- El correo es dato de uso interno del NotificacionPort; el backend no lo expone por HTTP ni lo escribe en logs.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): DECLARE en la cabecera, PASO n, TRY/CATCH de lectura y lecturas por uv_grupo,
-- uv_docente_identidad, uv_programa, uv_coordinador_identidad, uv_estudiante_* y uv_usuario (antes, las tablas); mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_destinatarios_retiro_estudiante_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idEstudiante            UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY

        -- PASO 1: Validar el identificador de correlacion y el ejecutor (VAL_001)
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 2: Rechazo de validacion
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: Destinatarios del aviso (estudiante, docente titular y coordinadores de los programas comunes)
        ;WITH contexto AS (
            SELECT g.id AS idGrupo, g.codigo AS codigoGrupo, g.nombre AS nombreGrupo, g.nombreAsignatura AS nombreAsignatura,
                   d.idUsuario AS usuarioDocente, e.idUsuario AS usuarioEstudiante, eg.idEstudiante AS idEstudiante
            FROM dbo.uv_grupo g
            INNER JOIN dbo.uv_docente_identidad d     ON d.id = g.idDocente
            INNER JOIN dbo.uv_estudiante_grupo eg     ON eg.idGrupo = g.id AND eg.idEstudiante = @idEstudiante
            INNER JOIN dbo.uv_estudiante_identidad e  ON e.id = eg.idEstudiante
            WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioDefecto
        ),
        destinatarios AS (
            -- E2E P3 (Ola 3 F-08): el estudiante retirado y el docente titular se avisan siempre, sea cual sea el programa del estudiante.
            SELECT DISTINCT orden = 1, rolDestinatario = 'ESTUDIANTE', idUsuario = usuarioEstudiante, idGrupo, codigoGrupo, nombreGrupo, nombreAsignatura FROM contexto
            UNION ALL
            SELECT DISTINCT 2, 'DOCENTE', usuarioDocente, idGrupo, codigoGrupo, nombreGrupo, nombreAsignatura FROM contexto
            UNION ALL
            -- CULM-001 B2NM: coordinadores de los programas del estudiante que comparten el grupo (vigencia S1); ninguno si no hay programa comun
            SELECT DISTINCT 3, 'COORDINADOR', c.idUsuario, ctx.idGrupo, ctx.codigoGrupo, ctx.nombreGrupo, ctx.nombreAsignatura
            FROM contexto ctx
            INNER JOIN dbo.uv_grupo_programa gpx      ON gpx.idGrupo = ctx.idGrupo
            INNER JOIN dbo.uv_programa pr             ON pr.id = gpx.idPrograma
            INNER JOIN dbo.uv_coordinador_identidad c ON c.id = pr.idCoordinador
            WHERE EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa epx WHERE epx.idEstudiante = ctx.idEstudiante AND epx.idPrograma = pr.id)
        )
        SELECT
            rolDestinatario  = CAST(dst.rolDestinatario AS VARCHAR(20)),
            idUsuario        = dst.idUsuario,
            nombreCompleto   = CAST(CONCAT_WS(N' ',
                                   NULLIF(TRIM(u.primerNombre), N''),
                                   NULLIF(TRIM(u.segundoNombre), N''),
                                   NULLIF(TRIM(u.primerApellido), N''),
                                   NULLIF(TRIM(u.segundoApellido), N'')) AS NVARCHAR(400)),
            correo           = u.correo,
            idGrupo          = dst.idGrupo,
            codigoGrupo      = dst.codigoGrupo,
            nombreGrupo      = dst.nombreGrupo,
            nombreAsignatura = dst.nombreAsignatura
        FROM destinatarios dst
        INNER JOIN dbo.uv_usuario u ON u.id = dst.idUsuario
        ORDER BY dst.orden ASC;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
PRINT 'MIGRACION 120 UP: completada';
GO
