-- ============================================================================
-- MIGRACION DOWN 150: devuelve el nombre de la institucion semilla sin tilde
--   Solo si la fila conserva el nombre que puso la migracion UP. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 150 DOWN: nombre de la institucion semilla sin tilde';
GO
UPDATE dbo.Institucion
SET nombre = N'Universidad Catolica de Oriente'
WHERE id = CAST('B1C2D3E4-0000-0000-0000-000000000001' AS UNIQUEIDENTIFIER)
  AND nombre = N'Universidad Católica de Oriente' COLLATE Latin1_General_100_CS_AS;
GO
PRINT 'MIGRACION 150 DOWN: OK';
GO
