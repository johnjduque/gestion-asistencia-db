-- ============================================================================
-- MIGRACION DOWN 100: parametros y mensajes de codigos estables y RBAC por codigo (DEUDA-001 P2: TD-115, TD-007)
--   Borra los parametros PERIODO/ESTADO_*, los mensajes CAT_001..CAT_009, SES_032 y SES_033 y devuelve los perfiles de correccion a los nombres. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 100 DOWN: parametros y mensajes de codigos estables y RBAC por codigo (DEUDA-001 P2: TD-115, TD-007)';
GO
DELETE FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave IN ('ESTADO_PLANEACION', 'ESTADO_ACTIVO', 'ESTADO_CERRADO');
GO
UPDATE dbo.CatalogoParametro SET valor = N'COORDINADOR,ADMINISTRADOR', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'IDENTIDAD' AND clave = 'PERFILES_CORRECCION_ESTUDIANTE' AND valor = N'CD,AD';
UPDATE dbo.CatalogoParametro SET valorDefecto = N'COORDINADOR,ADMINISTRADOR', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'IDENTIDAD' AND clave = 'PERFILES_CORRECCION_ESTUDIANTE' AND valorDefecto = N'CD,AD';
UPDATE dbo.CatalogoParametro SET valor = N'ADMINISTRADOR', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'IDENTIDAD' AND clave = 'PERFILES_CORRECCION_DECANO' AND valor = N'AD';
UPDATE dbo.CatalogoParametro SET valorDefecto = N'ADMINISTRADOR', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'IDENTIDAD' AND clave = 'PERFILES_CORRECCION_DECANO' AND valorDefecto = N'AD';
GO
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('CAT_001', 'CAT_002', 'CAT_003', 'CAT_004', 'CAT_005', 'CAT_006', 'CAT_007', 'CAT_008', 'CAT_009', 'SES_032', 'SES_033');
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('CAT_001', 'CAT_002', 'CAT_003', 'CAT_004', 'CAT_005', 'CAT_006', 'CAT_007', 'CAT_008', 'CAT_009', 'SES_032', 'SES_033');
GO
PRINT 'MIGRACION 100 DOWN: completada';
GO
