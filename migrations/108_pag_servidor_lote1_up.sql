-- ============================================================================
-- MIGRACION UP 108: paginacion en servidor, lote 1 (Mis grupos del docente y Mis materias del estudiante)
--   PAG-SERVIDOR (decision de John 2026-12-06: todas las tablas paginan y filtran en la BD).
--   Crea usp_consultar_grupos_docente_paginado y usp_consultar_materias_estudiante_paginado y concede EXECUTE al rol runtime.
--   No cambia SP existentes. Contrato: docs/work-items/PAG-SERVIDOR/CONTRACT.md.
--   Down: 108_pag_servidor_lote1_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 108 UP: paginacion en servidor, lote 1 (Mis grupos del docente y Mis materias del estudiante)';
GO
-- >>> schema/stored-procedures/usp_consultar_grupos_docente_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_grupos_docente_paginado (PAG-SERVIDOR lote 1, 2026-12-06)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Grupos donde el ejecutor es docente titular ("Mis grupos" e inicio del docente), con la busqueda, el nivel formativo y la
-- paginacion resueltos en la BD (antes llegaban todos al navegador por /docente/asignaturas). Mismo contenido que esa lista:
-- una fila por grupo con el programa alfabeticamente primero del grupo (E2E H-32), su tipo de programa (HU058), la matricula
-- activa y el cupo del grupo (uv_grupo) y su periodo academico. Orden: asignatura, grupo, programa, id del grupo.
-- @busqueda: sin tildes ni mayusculas sobre nombre de la asignatura, nombre del grupo, codigo de la asignatura o del grupo.
-- @idTipoPrograma: solo los grupos cuyo programa mostrado es de ese nivel formativo (NULL = todos).
-- @idGrupo: solo ese grupo si el ejecutor es su titular (abrir un grupo desde un enlace sin traer la lista; NULL = todos).
-- Validacion compartida (correlacion, ejecutor, RBAC DOCENTE, PAG_001) en usp_validar_consulta_paginada_interno; THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_grupos_docente_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @idTipoPrograma UNIQUEIDENTIFIER = NULL,
    @idGrupo        UNIQUEIDENTIFIER = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor DOCENTE y paginacion
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'DO',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        -- PASO 3: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: patron de busqueda (comodines escapados)
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

        -- PASO 5: grupos del docente (una fila por grupo, programa alfabeticamente primero), filtrados y paginados
        SELECT  idAsignatura             = g.idAsignatura,
                nombreAsignatura         = g.nombreAsignatura,
                codigoAsignatura         = a.codigo,
                idGrupo                  = g.id,
                nombreGrupo              = g.nombre,
                codigoGrupo              = g.codigo,
                idPrograma               = pr.id,
                nombrePrograma           = pr.nombrePrograma,
                idTipoPrograma           = pr.idTipoPrograma,
                nombreTipoPrograma       = pr.nombreTipoPrograma,
                estudiantesActivos       = g.estudiantesActivos,
                capacidadMaximaPermitida = g.capacidadMaximaPermitida,
                nombreDocente            = di.nombreCompleto,
                idPeriodoAcademico       = g.idPeriodoAcademico,
                nombrePeriodoAcademico   = pa.nombre,
                totalRegistros           = COUNT(*) OVER()
        FROM    dbo.uv_grupo g
        INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
        INNER JOIN dbo.uv_asignatura a ON a.id = g.idAsignatura
        INNER JOIN dbo.uv_programa pr
                ON pr.id = (SELECT TOP 1 gp.idPrograma
                            FROM dbo.uv_grupo_programa gp
                            INNER JOIN dbo.uv_programa p2 ON p2.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id
                            ORDER BY p2.nombrePrograma, p2.id)
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = g.idPeriodoAcademico
        WHERE   di.idUsuario = @idUsuarioValidado
          AND   (@idTipoPrograma IS NULL OR pr.idTipoPrograma = @idTipoPrograma)
          AND   (@idGrupo IS NULL OR g.id = @idGrupo)
          AND   (@patron IS NULL
                 OR UPPER(g.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(g.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(a.codigo AS NVARCHAR(50))) LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(g.codigo AS NVARCHAR(50))) LIKE @patron ESCAPE N'\')
        ORDER BY g.nombreAsignatura, g.nombre, pr.nombrePrograma, g.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_materias_estudiante_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_materias_estudiante_paginado (PAG-SERVIDOR lote 1, 2026-12-06)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- "Mis materias" del estudiante con la busqueda y la paginacion resueltas en la BD. Mismas filas, mismas columnas y mismo orden
-- que usp_consultar_materias_estudiante (la inscrita siempre; la cancelada por inasistencia y la retirada solo del periodo
-- vigente), mas codigoAsignatura y nombreDocente (antes el navegador los cruzaba con el horario para buscar) y totalRegistros.
-- @busqueda: sin tildes ni mayusculas sobre nombre o codigo de la asignatura, nombre del grupo o nombre del docente.
-- Validacion compartida (correlacion, ejecutor, RBAC ESTUDIANTE, PAG_001) en usp_validar_consulta_paginada_interno; THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_materias_estudiante_paginado]
(
    @idUsuario     UNIQUEIDENTIFIER,
    @busqueda      NVARCHAR(100) = NULL,
    @numeroPagina  INT           = 1,
    @tamanoPagina  INT           = 20,
    @idCorrelacion UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @codigoInscrita          NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoCancelada         NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @codigoRetirada          NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(10));
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor ESTUDIANTE y paginacion
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'ES',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        -- PASO 3: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: patron de busqueda (comodines escapados)
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

        -- PASO 5: materias del estudiante (mismas reglas que usp_consultar_materias_estudiante), filtradas y paginadas
        WITH materias AS (
            SELECT DISTINCT
                idAsignatura          = m.idAsignatura,
                nombreAsignatura      = m.nombreAsignatura,
                idGrupo               = m.idGrupo,
                nombreGrupo           = m.nombreGrupo,
                creditos              = m.creditos,
                codigoEstadoMatricula = CAST(m.codigoEstadoEstudiante AS VARCHAR(5)),
                nombreEstadoMatricula = CAST(e.nombre AS NVARCHAR(100)),
                esMatriculaActiva     = CAST(IIF(m.codigoEstadoEstudiante = @codigoInscrita, 1, 0) AS BIT),
                codigoAsignatura      = a.codigo,
                nombreDocente         = di.nombreCompleto
            FROM dbo.uv_materia_estudiante m
            INNER JOIN dbo.uv_estado_estudiante_grupo e ON e.codigo = m.codigoEstadoEstudiante
            INNER JOIN dbo.uv_grupo g ON g.id = m.idGrupo
            INNER JOIN dbo.uv_asignatura a ON a.id = m.idAsignatura
            LEFT JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
            WHERE m.idUsuario = @idUsuarioValidado
              AND (m.codigoEstadoEstudiante = @codigoInscrita
                   OR (m.codigoEstadoEstudiante IN (@codigoCancelada, @codigoRetirada) AND g.grupoEstaHablitado = 1))
        )
        SELECT  x.idAsignatura, x.nombreAsignatura, x.idGrupo, x.nombreGrupo, x.creditos,
                x.codigoEstadoMatricula, x.nombreEstadoMatricula, x.esMatriculaActiva,
                x.codigoAsignatura, x.nombreDocente,
                totalRegistros = COUNT(*) OVER()
        FROM    materias x
        WHERE   @patron IS NULL
             OR UPPER(x.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
             OR UPPER(CAST(x.codigoAsignatura AS NVARCHAR(50))) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
             OR UPPER(x.nombreGrupo) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
             OR UPPER(x.nombreDocente) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
        ORDER BY x.esMatriculaActiva DESC, x.nombreAsignatura ASC, x.nombreGrupo ASC, x.idGrupo ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/security/rol_asistencias_runtime_pag_servidor_lote1.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 1 (2026-12-06): "Mis grupos" del docente y "Mis materias" del estudiante paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_grupos_docente_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_grupos_docente_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_materias_estudiante_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_materias_estudiante_paginado] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 108 UP: completada';
GO
