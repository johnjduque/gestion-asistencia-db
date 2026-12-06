-- ============================================================================
-- MIGRACION DOWN 105: reintento por BD del borrado del objeto de soportes huerfanos (DEUDA-002 C: TD-130)
--   Elimina los dos SP, la restriccion, la columna y el mensaje ARC_008. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 105 DOWN: reintento por BD del borrado del objeto de soportes huerfanos (DEUDA-002 C: TD-130)';
GO
DROP PROCEDURE IF EXISTS dbo.usp_marcar_objeto_soporte_borrado;
GO
DROP PROCEDURE IF EXISTS dbo.usp_consultar_soportes_huerfanos_pendientes_borrado;
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'CK_ArchivoSoporte_BorradoObjeto')
    ALTER TABLE [dbo].[ArchivoSoporte] DROP CONSTRAINT [CK_ArchivoSoporte_BorradoObjeto];
GO
IF COL_LENGTH('dbo.ArchivoSoporte', 'fechaBorradoObjetoUtc') IS NOT NULL
    ALTER TABLE [dbo].[ArchivoSoporte] DROP COLUMN [fechaBorradoObjetoUtc];
GO
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'ARC_008';
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'ARC_008';
GO
PRINT 'MIGRACION 105 DOWN: completada';
GO
