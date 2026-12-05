-- ============================================================================
-- MIGRACION DOWN 98: depuracion de soportes en borrador (DEUDA-001 P1: TD-CULM001-D-04)
--   Elimina los dos SP, los dos parametros y el mensaje ARC_007. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 98 DOWN: depuracion de soportes en borrador (DEUDA-001 P1: TD-CULM001-D-04)';
GO
DROP PROCEDURE IF EXISTS dbo.usp_marcar_soporte_huerfano;
GO
DROP PROCEDURE IF EXISTS dbo.usp_consultar_soportes_borrador_vencidos;
GO
DELETE FROM dbo.CatalogoParametro WHERE grupo = 'ARCHIVO' AND clave IN ('ESTADO_HUERFANO', 'DIAS_DEPURACION_BORRADOR');
GO
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'ARC_007';
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'ARC_007';
GO
PRINT 'MIGRACION 98 DOWN: completada';
GO
