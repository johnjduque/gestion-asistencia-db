-- ============================================================================
-- MIGRACION UP 148: N-01 (pruebas finales 2026-12-17), el periodo semilla 2026-2 termina el 2026-12-30
--   La semilla (schema/seed/13_academico_asignaturas.sql) y los datos de prueba fijaban el fin de 2026-2 el 2026-12-15: desde el
--   16-dic no habia periodo vigente (tableros vacios, sin sesiones donde tomar asistencia) y la CI de BD fallaba en
--   test_group_capacity_decoupling (crea una sesion a 2 dias de hoy). Solo cambia la fila sembrada y solo si conserva el fin
--   anterior (un fin ajustado a mano no se toca). Idempotente. Down: 148_n01_periodo_2026_2_hasta_30_dic_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 148 UP: N-01, fin del periodo semilla 2026-2 al 2026-12-30';
GO
UPDATE dbo.PeriodoAcademico
SET fechaFin = CAST('2026-12-30' AS DATE)
WHERE id = CAST('F2A3B4C5-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND fechaFin = CAST('2026-12-15' AS DATE);
GO
PRINT 'MIGRACION 148 UP: OK';
GO
