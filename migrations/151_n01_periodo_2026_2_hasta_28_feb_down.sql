-- ============================================================================
-- MIGRACION DOWN 151: N-01, devuelve el fin del periodo semilla 2026-2 al 2026-12-30 y el inicio del 2027-1 de prueba al 2027-02-01
--   Solo si las filas conservan las fechas que puso la migracion UP. No borra las sesiones de enero y febrero. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 151 DOWN: N-01, fin del periodo semilla 2026-2 al 2026-12-30';
GO
SET XACT_ABORT ON;
BEGIN TRANSACTION;

UPDATE dbo.PeriodoAcademico
SET fechaInicio = CAST('2027-02-01' AS DATE)
WHERE id = CAST('EE7AF455-7F40-53CE-9C59-FE0B69239650' AS UNIQUEIDENTIFIER)
  AND fechaInicio = CAST('2027-03-01' AS DATE)
  AND EXISTS (SELECT 1 FROM dbo.PeriodoAcademico s
              WHERE s.id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
                AND s.fechaFin = CAST('2027-02-28' AS DATE));

UPDATE dbo.PeriodoAcademico
SET fechaFin = CAST('2026-12-30' AS DATE)
WHERE id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND fechaFin = CAST('2027-02-28' AS DATE);

COMMIT TRANSACTION;
GO
PRINT 'MIGRACION 151 DOWN: OK';
GO
