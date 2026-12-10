-- ============================================================================
-- MIGRACION DOWN 123: revierte la 123 (E2E P3: indicadores de facultades (F5), destinatarios del aviso de festivos (F-09) y metricas coherentes del decano (N9))
--   Elimina los dos procedimientos nuevos y restaura la definicion previa de usp_consultar_kpis_decano.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 123 DOWN: E2E P3: indicadores de facultades (F5), destinatarios del aviso de festivos (F-09) y metricas coherentes del decano (N9)';
GO
DROP PROCEDURE IF EXISTS dbo.usp_consultar_indicadores_facultades;
GO
DROP PROCEDURE IF EXISTS dbo.usp_consultar_destinatarios_festivos_aplicados;
GO
-- >>> schema/stored-procedures/usp_consultar_kpis_decano.sql (definicion previa)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_decano (HU102, HU106, HU144). READ_QUERY_RESULTSET de una fila. Solo lectura.
-- Estudiante = persona con la peor clasificacion de sus matriculas activas de la facultad (D3).
-- Retencion = (regular + riesgo) / total (D2). Ausentismo = faltas / sesiones ejecutadas, ponderado por matricula activa (D1).
-- sesionesEjecutadas = suma por matricula activa (denominador del ausentismo). Aforo = matriculados activos / cupo de los grupos habilitados (D4).
-- Lo que no puede calcularse es NULL; nunca un valor por defecto.
-- CIERRE-W3I: columnas nuevas AL FINAL: totalCoordinadores (coordinadores activos de la facultad) y totalDocentes (docentes con vinculo
-- activo en algun programa de la facultad, contados una sola vez aunque esten en varios programas).
-- BD-7 (2026-11-22): columna AL FINAL horasPeriodo = base real del porcentaje (ATA D2): porcentajeAusentismo = 100 x horasFalta / horasPeriodo. La etiqueta
-- de la interfaz debe decir 'X h de falta sobre Y h del periodo' con horasPeriodo; horasDictadas es solo lo dictado hasta hoy.
-- E2E H-17 (2026-12-03, migracion 94): columna AL FINAL estudiantesCanceladosInasistencia = personas de la facultad con al menos una matricula
-- en estado MATRICULA/ESTADO_CANCELADA_INASISTENCIA en el periodo resuelto. No entran en 'En perdida' (esa cifra sigue contando solo matriculas activas).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas de consulta. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_decano]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idFacultad UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @sesiones INT = 0, @faltas INT = 0;
    DECLARE @tomasDictadas INT = 0, @horasDictadas DECIMAL(12,6) = 0, @horasFalta DECIMAL(12,6) = 0, @horasPeriodo DECIMAL(12,6) = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @programas INT;
    DECLARE @coordinadores INT;
    DECLARE @docentes INT;
    DECLARE @cancelados INT = 0;
    DECLARE @codigoCancelada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @ausentismo DECIMAL(5,2);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_facultad_decano_interno)
        EXEC dbo.usp_resolver_facultad_decano_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idFacultad = @idFacultad OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_facultad_interno)
        EXEC dbo.usp_resolver_periodo_kpi_facultad_interno @idFacultad = @idFacultad, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @programas = (SELECT COUNT(*) FROM dbo.uv_programa p WHERE p.idFacultad = @idFacultad);
        SET @coordinadores = (SELECT COUNT(DISTINCT c.id) FROM dbo.uv_coordinador c WHERE c.idFacultad = @idFacultad AND c.estaActivoCoordinador = 1);
        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idFacultad = @idFacultad AND dp.estaActivoDocentePrograma = 1);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = ISNULL(SUM(IIF(x.peor = 1, 1, 0)), 0),
                    @riesgo = ISNULL(SUM(IIF(x.peor = 2, 1, 0)), 0),
                    @perdida = ISNULL(SUM(IIF(x.peor = 3, 1, 0)), 0)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: las seis sumas en UNA sentencia llevan al optimizador a un plan de ~120 s con 6.3 mil matriculas (la vista recalcula las horas por fila);
            -- cada grupo por separado tarda ~0.1 s. Se parten en dos sentencias con el mismo filtro y el mismo resultado.
            SELECT  @sesiones = ISNULL(SUM(r.sesionesEjecutadas), 0),
                    @faltas = ISNULL(SUM(r.faltasSinJustaCausa), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = ISNULL(SUM(r.tomasDictadas), 0),
                    @horasDictadas = ISNULL(SUM(r.horasDictadas), 0),
                    @horasFalta = ISNULL(SUM(r.horasFalta), 0),
                    @horasPeriodo = ISNULL(SUM(r.horasPeriodo), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @grupos = COUNT(*),
                    @cupo = ISNULL(SUM(g.capacidadMaximaPermitida), 0),
                    @matriculados = ISNULL(SUM(g.estudiantesActivos), 0)
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad) AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1;

            -- E2E H-17: personas (no matriculas) con alguna matricula cancelada por inasistencia en el periodo, de los programas de la facultad
            SELECT  @cancelados = COUNT(DISTINCT egp.idEstudiante)
            FROM    dbo.uv_estudiante_grupo_programa egp
            INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma
            INNER JOIN dbo.uv_grupo g ON g.id = egp.idGrupo
            WHERE   p.idFacultad = @idFacultad AND g.idPeriodoAcademico = @idPeriodo AND egp.codigoEstadoEstudiante = @codigoCancelada;
        END

        -- CULM-001 B.2 (CONTRACT §2.9, DEC-012/DEC-024): ausentismo por horas = 100 * Sigma horasFalta / Sigma horasDictadas de las
        -- matriculas A (antes faltas / sesiones); con sesiones de igual duracion y una toma, identico.
        -- ATA D2: el denominador es Sigma horasPeriodo (horas de todas las sesiones del periodo, no solo las ya dictadas).
        SET @ausentismo = CAST(IIF(@horasPeriodo = 0, NULL, 100.0 * @horasFalta / @horasPeriodo) AS DECIMAL(5,2));

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idFacultad = f.id,
            nombreFacultad = f.nombreFacultad,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalProgramas = @programas,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaRetencion = CAST(IIF(@total = 0, NULL, 100.0 * (@regulares + @riesgo) / @total) AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(IIF(@ausentismo IS NULL, NULL, 100.0 - @ausentismo) AS DECIMAL(5,2)),
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(IIF(@cupo = 0, NULL, 100.0 * @matriculados / @cupo) AS DECIMAL(7,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            tomasDictadas = @tomasDictadas,
            horasDictadas = @horasDictadas,
            horasFalta = @horasFalta,
            totalCoordinadores = @coordinadores,
            totalDocentes = @docentes,
            horasPeriodo = @horasPeriodo,
            estudiantesCanceladosInasistencia = @cancelados
        FROM dbo.uv_facultad f
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE f.id = @idFacultad;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
PRINT 'MIGRACION 123 DOWN: completada';
GO
