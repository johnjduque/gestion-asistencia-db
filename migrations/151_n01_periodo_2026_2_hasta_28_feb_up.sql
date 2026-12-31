-- ============================================================================
-- MIGRACION UP 151: N-01, el periodo semilla 2026-2 termina el 2027-02-28
--   La migracion 148 lo llevo al 2026-12-30: desde el 31-dic no habia periodo vigente (2027-1 aun no empezaba). Los periodos de una
--   institucion no pueden compartir dias (BD-3, PER_012), por eso el 2027-1 de los datos de prueba (scripts/datos-prueba, no esta en
--   la semilla) pasa a empezar el 2027-03-01 en vez del 2027-02-01. Solo cambia esas dos filas y solo si conservan las fechas
--   anteriores (un ajuste a mano no se toca). Si otro periodo de la institucion se cruza con las fechas nuevas, falla sin cambiar nada.
--   No crea sesiones: usp_precargar_sesiones_grupo genera las que faltan. Idempotente.
--   Down: 151_n01_periodo_2026_2_hasta_28_feb_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 151 UP: N-01, fin del periodo semilla 2026-2 al 2027-02-28';
GO
SET XACT_ABORT ON;
BEGIN TRANSACTION;

UPDATE dbo.PeriodoAcademico
SET fechaInicio = CAST('2027-03-01' AS DATE)
WHERE id = CAST('EE7AF455-7F40-53CE-9C59-FE0B69239650' AS UNIQUEIDENTIFIER)
  AND fechaInicio = CAST('2027-02-01' AS DATE)
  AND EXISTS (SELECT 1 FROM dbo.PeriodoAcademico s
              WHERE s.id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
                AND s.fechaFin = CAST('2026-12-30' AS DATE));

UPDATE dbo.PeriodoAcademico
SET fechaFin = CAST('2027-02-28' AS DATE)
WHERE id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND fechaFin = CAST('2026-12-30' AS DATE);

IF @@ROWCOUNT = 1
   AND EXISTS (SELECT 1
               FROM dbo.PeriodoAcademico s
               INNER JOIN dbo.PeriodoAcademico o ON o.institucion = s.institucion AND o.id <> s.id
                                                AND o.fechaInicio <= s.fechaFin AND o.fechaFin >= s.fechaInicio
               WHERE s.id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER))
BEGIN
    ROLLBACK TRANSACTION;
    THROW 53151, 'MIGRACION 151: otro periodo de la institucion se cruza con 2026-2 hasta el 2027-02-28 (PER_012). Ajuste sus fechas y repita.', 1;
END

COMMIT TRANSACTION;
GO
PRINT 'MIGRACION 151 UP: OK';
GO
