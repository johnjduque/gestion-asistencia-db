-- ============================================================================
-- MIGRACION DOWN 148: N-01, devuelve el fin del periodo semilla 2026-2 al 2026-12-15
--   Solo si la fila conserva el fin que puso la migracion UP (2026-12-30). Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 148 DOWN: N-01, fin del periodo semilla 2026-2 al 2026-12-15';
GO
UPDATE dbo.PeriodoAcademico
SET fechaFin = CAST('2026-12-15' AS DATE)
WHERE id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND fechaFin = CAST('2026-12-30' AS DATE);
GO
PRINT 'MIGRACION 148 DOWN: OK';
GO
