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
        SET @patron = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;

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
                esMatriculaActiva     = CAST(CASE WHEN m.codigoEstadoEstudiante = @codigoInscrita THEN 1 ELSE 0 END AS BIT),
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
