USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_historial_grupos_docente_programa (HU094)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET + totalRegistros (THROW ante ejecutor nulo).
-- Ficha del docente para el COORDINADOR: historial de los grupos que el docente dicto o dicta en el programa del
-- coordinador, en todos los periodos (filtro opcional por periodo), del mas reciente al mas antiguo.
--   - el programa se resuelve del ejecutor (usp_resolver_programa_coordinador_interno; KPI_001 si no coordina);
--   - el docente debe tener una vinculacion (activa o inactiva) con ese programa; si no, GEN_001 (indistinguible de
--     un docente inexistente, para no revelar docentes de otros programas);
--   - estadoPeriodo: VIGENTE / FINALIZADO / PROXIMO segun la fecha local (TIEMPO.ZONA_HORARIA_SQLSERVER);
--   - las columnas resumen* agregan TODO el historial del docente en el programa (no dependen del filtro de periodo
--     ni de la pagina) y se repiten en cada fila.
-- Paginacion acotada como R2 (pagina >= 1, tamano 1..100). Solo lectura: sin XACT_ABORT.
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): vinculo y periodo por uv_docente_programa/uv_periodo_academico_fechas (antes, las tablas) y
-- TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_historial_grupos_docente_programa]
(
    @idUsuarioEjecutor   UNIQUEIDENTIFIER,
    @idCorrelacion       UNIQUEIDENTIFIER,
    @idDocente           UNIQUEIDENTIFIER,
    @idPeriodoAcademico  UNIQUEIDENTIFIER = NULL,
    @numeroPagina        INT              = 1,
    @tamanoPagina        INT              = 10
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS

    -- REC4 (estilo): variables declaradas en la cabecera; las que dependen de un paso previo se asignan con SET en ese paso.
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 10 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @zonaHoraria NVARCHAR(100) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(100));
    DECLARE @hoyLocal DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATE);

BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @validarUmbrales = 0,
            @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;

        -- PASO 2: Validacion de negocio (VAL_001)
        IF @idDocente IS NULL
        BEGIN
            SET @msgP1 = CAST(N'Docente' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: Validacion de negocio (GEN_001)
        IF NOT EXISTS (SELECT 1 FROM dbo.uv_docente_programa dp WHERE dp.idDocente = @idDocente AND dp.idPrograma = @idPrograma)
        BEGIN
            SET @msgP1 = CAST(N'Docente' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Consulta y retorno de resultados
        ;WITH historial AS (
            SELECT
                g.id, g.codigo, g.nombre, g.idAsignatura, g.nombreAsignatura,
                g.idPeriodoAcademico, pa.codigo AS codigoPeriodo, pa.nombre AS nombrePeriodo,
                pa.fechaInicio, pa.fechaFin,
                estadoPeriodo = CASE
                                    WHEN @hoyLocal < pa.fechaInicio THEN 'PROXIMO'
                                    WHEN @hoyLocal > pa.fechaFin THEN 'FINALIZADO'
                                    ELSE 'VIGENTE'
                                END,
                g.capacidadMaximaPermitida, g.estudiantesActivos, g.estudiantesFinalizados,
                g.estudiantesCanceladosVoluntad, g.estudiantesCanceladosInasistencia
            FROM dbo.uv_grupo g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            WHERE g.idDocente = @idDocente
              AND EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gpx WHERE gpx.idGrupo = g.id AND gpx.idPrograma = @idPrograma)
        ),
        resumen AS (
            SELECT
                totalGrupos      = COUNT(*),
                totalPeriodos    = COUNT(DISTINCT h.idPeriodoAcademico),
                gruposVigentes   = SUM(CASE WHEN h.estadoPeriodo = 'VIGENTE' THEN 1 ELSE 0 END),
                activosVigentes  = SUM(CASE WHEN h.estadoPeriodo = 'VIGENTE' THEN h.estudiantesActivos ELSE 0 END)
            FROM historial h
        )
        -- PASO 5: Consulta y retorno de resultados (CASE sobre agregacion: SUM de un historial vacio es NULL)
        SELECT
            idGrupo                           = h.id,
            codigoGrupo                       = h.codigo,
            nombreGrupo                       = h.nombre,
            idAsignatura                      = h.idAsignatura,
            nombreAsignatura                  = h.nombreAsignatura,
            idPeriodoAcademico                = h.idPeriodoAcademico,
            codigoPeriodoAcademico            = h.codigoPeriodo,
            nombrePeriodoAcademico            = h.nombrePeriodo,
            fechaInicioPeriodo                = h.fechaInicio,
            fechaFinPeriodo                   = h.fechaFin,
            estadoPeriodo                     = CAST(h.estadoPeriodo AS NVARCHAR(10)),
            capacidadMaxima                   = h.capacidadMaximaPermitida,
            estudiantesActivos                = h.estudiantesActivos,
            estudiantesFinalizados            = h.estudiantesFinalizados,
            estudiantesCanceladosVoluntad     = h.estudiantesCanceladosVoluntad,
            estudiantesCanceladosInasistencia = h.estudiantesCanceladosInasistencia,
            resumenTotalGrupos                = r.totalGrupos,
            resumenTotalPeriodos              = r.totalPeriodos,
            resumenGruposVigentes             = CASE WHEN r.gruposVigentes IS NULL THEN 0 ELSE r.gruposVigentes END,
            resumenEstudiantesActivosVigentes = CASE WHEN r.activosVigentes IS NULL THEN 0 ELSE r.activosVigentes END,
            totalRegistros                    = COUNT(*) OVER()
        FROM historial h
        CROSS JOIN resumen r
        WHERE (@idPeriodoAcademico IS NULL OR h.idPeriodoAcademico = @idPeriodoAcademico)
        ORDER BY h.fechaInicio DESC, h.nombreAsignatura ASC, h.codigo ASC, h.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
