USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_matriz_asistencia_grupo_docente_paginado (CIERRE-W3M, punto 1; DEC-066)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001, GRU_*, SEC_002). RBAC DOCENTE titular del grupo (el ambito se valida antes de leer filas).
-- Matriz estudiantes x sesiones del grupo ya cruzada en la base: una pagina de matriculas (orden nombreCompletoEstudiante,
-- idEstudiante, el mismo de usp_consultar_resumen_asistencia_grupo_docente_paginado) y, por cada una, una fila por sesion del
-- grupo (orden numero) con el estado que define uv_asistencia_sesion_horas (tramos entre tomas, DEC-066). @busqueda (opcional,
-- subcadena del nombre o del documento) y la paginacion se aplican a ESTUDIANTES; totalRegistros es el total filtrado de
-- estudiantes (no de celdas). Sin sesiones: una fila por estudiante con idSesion NULL.
-- Celda: codigoEstado = NO_DISPONIBLE (sesion cancelada), SIN_REGISTRO (sin cabecera de asistencia) o el
-- codigoEstadoSesionEstudiante de la vista (PRESENTE, AUSENTE, JUSTIFICADA, PARCIAL, NO_DISPONIBLE); minutosAsistidos y
-- minutosSesion salen de la misma vista.
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, sin ISNULL: (CASE equivalente) y TRY/CATCH
-- de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_matriz_asistencia_grupo_docente_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50,
    @busqueda          NVARCHAR(100) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @busquedaFiltro       NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion, ejecutor, docente titular del grupo y paginacion
        EXEC dbo.usp_validar_consulta_grupo_docente_titular_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto, @idGrupo = @idGrupo,
            @validarPaginacion = 1, @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: Matriz: pagina de estudiantes del grupo por cada sesion con su estado de asistencia
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        WITH alumnos AS (
            SELECT
                idEstudianteGrupo        = eg.id,
                idEstudiante             = eg.idEstudiante,
                nombreCompletoEstudiante = eg.nombreCompletoEstudiante,
                documento                = CAST(ei.numeroIdentificacion AS NVARCHAR(20)),
                codigoEstadoEstudiante   = eg.codigoEstadoEstudiante,
                totalRegistros           = COUNT(1) OVER()
            FROM dbo.uv_estudiante_grupo eg
            INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
            WHERE eg.idGrupo = @idGrupoDefecto
              AND (@busquedaFiltro IS NULL
                   OR CHARINDEX(@busquedaFiltro, ei.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                   OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), ei.numeroIdentificacion)) > 0)
            ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC
            OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
        )
        SELECT
            idEstudianteGrupo        = a.idEstudianteGrupo,
            idEstudiante             = a.idEstudiante,
            nombreCompletoEstudiante = a.nombreCompletoEstudiante,
            documento                = a.documento,
            codigoEstadoEstudiante   = a.codigoEstadoEstudiante,
            totalRegistros           = a.totalRegistros,
            idSesion                 = s.idSesion,
            codigoEstado             = CAST(CASE WHEN s.idSesion IS NULL THEN NULL
                                                 WHEN s.estaCancelada = 1 THEN N'NO_DISPONIBLE'
                                                 WHEN h.idAsistencia IS NULL THEN N'SIN_REGISTRO'
                                                 ELSE h.codigoEstadoSesionEstudiante END AS NVARCHAR(20)),
            minutosAsistidos         = CASE WHEN s.idSesion IS NULL THEN NULL ELSE CASE WHEN h.minutosAsistidos IS NULL THEN 0 ELSE h.minutosAsistidos END END,
            minutosSesion            = CASE WHEN s.idSesion IS NULL THEN NULL
                                            ELSE CASE WHEN s.fechaHoraFin > s.fechaHoraInicio THEN DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin) ELSE 0 END END
        FROM alumnos a
        LEFT JOIN dbo.uv_sesion_estado s ON s.idGrupo = @idGrupoDefecto
        LEFT JOIN dbo.uv_asistencia_sesion_horas h
               ON h.idEstudianteGrupo = a.idEstudianteGrupo AND h.idSesion = s.idSesion AND h.idGrupo = @idGrupoDefecto
        ORDER BY a.nombreCompletoEstudiante ASC, a.idEstudiante ASC, s.numero ASC, s.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
