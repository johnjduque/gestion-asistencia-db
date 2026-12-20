-- ============================================================================
-- MIGRACION UP 150: cosmeticos 2026-12-20, nombre de la institucion semilla con tilde
--   La semilla (schema/seed/11_institucion_infraestructura.sql) guardaba 'Universidad Catolica de Oriente' sin tilde y asi
--   salia en los selectores de la aplicacion. Solo cambia la fila sembrada y solo si conserva el nombre anterior (un nombre
--   ajustado a mano no se toca). Idempotente. Down: 150_institucion_nombre_con_tilde_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 150 UP: nombre de la institucion semilla con tilde';
GO
UPDATE dbo.Institucion
SET nombre = N'Universidad Católica de Oriente'
WHERE id = CAST('B1C2D3E4-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND nombre = N'Universidad Catolica de Oriente' COLLATE Latin1_General_100_CS_AS;
GO
PRINT 'MIGRACION 150 UP: OK';
GO
