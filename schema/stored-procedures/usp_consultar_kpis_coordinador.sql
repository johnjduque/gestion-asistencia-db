USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_coordinador (HU065, HU070). READ_QUERY_RESULTSET (1 fila). Solo lectura: sin XACT_ABORT.
-- Ambito: el programa que coordina el ejecutor. Todas las cifras salen de las vistas de resumen (ver CONTRACT §1).
-- CIERRE-W3I: columnas nuevas AL FINAL para que el tablero no cuente en el cliente: totalDocentes (vinculos activos del programa,
-- sin repetir al docente), gruposActivos / cupoTotal / matriculadosActivos / tasaAforo (grupos habilitados del programa en el periodo
-- resuelto) y estudiantesRegistrados (padron del programa: estudiantes con EstudiantePrograma, sin filtrar por matricula).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas OPTION (RECOMPILE). Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_coordinador]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @programadas INT = 0, @vencidas INT = 0, @ejecutadas INT = 0, @sinRegistro INT = 0, @sinProcedencia INT = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @docentes INT;
    DECLARE @estudiantesRegistrados INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idPrograma = @idPrograma AND dp.estaActivoDocentePrograma = 1);
        SET @estudiantesRegistrados = (SELECT COUNT(DISTINCT ep.idEstudiante) FROM dbo.uv_estudiante_programa ep WHERE ep.idPrograma = @idPrograma);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = COUNT(CASE WHEN x.peor = 1 THEN 1 END),
                    @riesgo = COUNT(CASE WHEN x.peor = 2 THEN 1 END),
                    @perdida = COUNT(CASE WHEN x.peor = 3 THEN 1 END)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
                    WHERE   r.idPrograma = @idPrograma AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (RECOMPILE); -- @idPrograma/@idPeriodo se resuelven en los pasos 1 y 2: sin RECOMPILE el plan cacheado queda mal (~130 s con 5000 estudiantes)

            SELECT  @programadas = COUNT(*),
                    @vencidas = COUNT(CASE WHEN c.estaVencida = 1 THEN 1 END),
                    @ejecutadas = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1 THEN 1 END),
                    @sinRegistro = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 0 THEN 1 END),
                    @sinProcedencia = COUNT(CASE WHEN c.procedenciaIndeterminada = 1 THEN 1 END)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = c.idGrupo AND gp.idPrograma = @idPrograma) AND c.idPeriodoAcademico = @idPeriodo
            OPTION (RECOMPILE);

            SELECT  @grupos = COUNT(*),
                    @cupo = CASE WHEN SUM(g.capacidadMaximaPermitida) IS NULL THEN 0 ELSE SUM(g.capacidadMaximaPermitida) END,
                    @matriculados = CASE WHEN SUM(g.estudiantesActivos) IS NULL THEN 0 ELSE SUM(g.estudiantesActivos) END
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = g.id AND gp.idPrograma = @idPrograma)
                    AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1
            OPTION (RECOMPILE);
        END

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idPrograma = p.id,
            nombrePrograma = p.nombrePrograma,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaPermanencia = CAST(CASE WHEN @total = 0 THEN NULL ELSE 100.0 * (@regulares + @riesgo) / @total END AS DECIMAL(5,2)),
            sesionesProgramadas = @programadas,
            sesionesVencidas = @vencidas,
            sesionesEjecutadas = @ejecutadas,
            sesionesVencidasSinRegistro = @sinRegistro,
            sesionesSinProcedenciaTemporal = @sinProcedencia,
            porcentajeCumplimiento = CAST(CASE WHEN @vencidas = 0 THEN NULL ELSE 100.0 * @ejecutadas / @vencidas END AS DECIMAL(5,2)),
            porcentajeProgresoCalendario = CAST(CASE WHEN @programadas = 0 THEN NULL ELSE 100.0 * @vencidas / @programadas END AS DECIMAL(5,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            totalDocentes = @docentes,
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(CASE WHEN @cupo = 0 THEN NULL ELSE 100.0 * @matriculados / @cupo END AS DECIMAL(7,2)),
            estudiantesRegistrados = @estudiantesRegistrados
        FROM dbo.uv_programa p
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE p.id = @idPrograma;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
