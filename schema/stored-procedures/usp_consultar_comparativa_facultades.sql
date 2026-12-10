USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_comparativa_facultades (HU139). READ_QUERY_RESULTSET sin paginar. Solo lectura.
-- Una fila por facultad de la institucion (activas e inactivas, D4). Mismas definiciones que usp_consultar_kpis_institucion.
-- Orden: ausentismo descendente (NULL al final), luego nombre.
-- CULM-001 D.8 (CONTRACT D 9.2, DEC-012/DEC-024, HU139): porcentajeAusentismo por HORAS = ROUND(100 x SUM(horasFalta) / SUM(horasDictadas), 2)
-- (NULL si no hay horas dictadas) sobre las matriculas activas con vinculo en la facultad (cada matricula una sola vez);
-- sesionesEjecutadas y faltasSinJustaCausa siguen en sesiones. Columnas nuevas al final: horasDictadas y horasFalta (horas, 2 decimales).
-- ATA D2 (ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS B): el denominador del porcentaje pasa a horasPeriodo (horas de todas las sesiones del periodo:
-- programadas, vencidas y futuras; sin canceladas ni solicitudes no aprobadas). horasDictadas se sigue mostrando como lo dictado hasta hoy.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_comparativa_facultades]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idInstitucion UNIQUEIDENTIFIER;
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @codigoInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_institucion_administrador_interno)
        EXEC dbo.usp_resolver_institucion_administrador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idInstitucion = @idInstitucion OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_institucion_interno)
        EXEC dbo.usp_resolver_periodo_kpi_institucion_interno @idInstitucion = @idInstitucion, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 3: indicadores por facultad (CASE sobre agregacion: conteos y sumas de los CTE agregados; sin filas valen 0)
        WITH persona AS (
            SELECT  p.idFacultad, r.idEstudiante,
                    peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
            FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
            INNER JOIN dbo.uv_programa p ON p.id = r.idPrograma
            WHERE   p.idInstitucion = @idInstitucion AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante = @codigoInscrita
            GROUP BY p.idFacultad, r.idEstudiante
        ),
        conteo AS (
            SELECT  idFacultad,
                    total = COUNT(*),
                    regulares = SUM(CASE WHEN peor = 1 THEN 1 ELSE 0 END),
                    riesgo = SUM(CASE WHEN peor = 2 THEN 1 ELSE 0 END),
                    perdida = SUM(CASE WHEN peor = 3 THEN 1 ELSE 0 END)
            FROM    persona
            GROUP BY idFacultad
        ),
        asistencia AS (
            SELECT  p.idFacultad,
                    sesiones = SUM(r.sesionesEjecutadas),
                    faltas = SUM(r.sesionesConFaltaSinJustaCausa),
                    -- CULM-001 D.8: horas dictadas y de falta sin justa causa de las mismas matriculas
                    horasDictadas = CAST(SUM(r.horasDictadas) AS DECIMAL(19,6)),
                    horasFalta = CAST(SUM(r.horasFalta) AS DECIMAL(19,6)),
                    horasPeriodo = CAST(SUM(r.horasPeriodo) AS DECIMAL(19,6))
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            INNER JOIN (SELECT DISTINCT p.idFacultad, idEstudianteGrupo = egp.id
                        FROM dbo.uv_estudiante_grupo_programa egp
                        INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma
                        WHERE p.idInstitucion = @idInstitucion) p ON p.idEstudianteGrupo = r.idEstudianteGrupo
            WHERE   r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante = @codigoInscrita
            GROUP BY p.idFacultad
        ),
        programas AS (
            SELECT idFacultad, total = COUNT(*) FROM dbo.uv_programa WHERE idInstitucion = @idInstitucion GROUP BY idFacultad
        ),
        resultado AS (
            SELECT
                idFacultad = f.id,
                nombreFacultad = f.nombreFacultad,
                estaActivaFacultad = CAST(f.estaActivaFacultad AS BIT),
                totalProgramas = CASE WHEN pr.total IS NULL THEN 0 ELSE pr.total END,
                totalEstudiantes = CASE WHEN c.total IS NULL THEN 0 ELSE c.total END,
                estudiantesRiesgo = CASE WHEN c.riesgo IS NULL THEN 0 ELSE c.riesgo END,
                estudiantesPerdida = CASE WHEN c.perdida IS NULL THEN 0 ELSE c.perdida END,
                tasaRetencion = CAST(CASE WHEN CASE WHEN c.total IS NULL THEN 0 ELSE c.total END = 0 THEN NULL ELSE 100.0 * (c.regulares + c.riesgo) / c.total END AS DECIMAL(5,2)),
                sesionesEjecutadas = CASE WHEN a.sesiones IS NULL THEN 0 ELSE a.sesiones END,
                faltasSinJustaCausa = CASE WHEN a.faltas IS NULL THEN 0 ELSE a.faltas END,
                porcentajeAusentismo = CAST(CASE WHEN CASE WHEN a.horasPeriodo IS NULL THEN 0 ELSE a.horasPeriodo END = 0 THEN NULL ELSE ROUND(100.0 * a.horasFalta / a.horasPeriodo, 2) END AS DECIMAL(5,2)),
                horasDictadas = CAST(CASE WHEN a.horasDictadas IS NULL THEN 0 ELSE a.horasDictadas END AS DECIMAL(12,2)),
                horasFalta = CAST(CASE WHEN a.horasFalta IS NULL THEN 0 ELSE a.horasFalta END AS DECIMAL(12,2))
            FROM dbo.uv_facultad f
            LEFT JOIN programas pr ON pr.idFacultad = f.id
            LEFT JOIN conteo c ON c.idFacultad = f.id
            LEFT JOIN asistencia a ON a.idFacultad = f.id
            WHERE f.idInstitucion = @idInstitucion
        )
        -- PASO 4: retorno ordenado por ausentismo
        SELECT idFacultad, nombreFacultad, estaActivaFacultad, totalProgramas, totalEstudiantes, estudiantesRiesgo, estudiantesPerdida,
               tasaRetencion, sesionesEjecutadas, faltasSinJustaCausa, porcentajeAusentismo, horasDictadas, horasFalta
        FROM resultado
        ORDER BY CASE WHEN porcentajeAusentismo IS NULL THEN 1 ELSE 0 END ASC, porcentajeAusentismo DESC, nombreFacultad ASC, idFacultad ASC;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
