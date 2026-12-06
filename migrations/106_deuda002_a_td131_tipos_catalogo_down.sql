-- ============================================================================
-- MIGRACION DOWN 106: tipos del catalogo de mensajes (DEUDA-002 A: TD-131)
--   Restaura los tipos previos: CORR_001, KPI_002 y FES_009 -> BUSINESS_ERROR; FES_003 -> VALIDATION_ERROR; AQR_006 -> TECHNICAL_ERROR.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 106 DOWN: tipos del catalogo de mensajes (DEUDA-002 A: TD-131)';
GO
UPDATE dbo.CatalogoMensajeUsuario SET tipoMensaje = 'BUSINESS_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo IN ('CORR_001', 'KPI_002', 'FES_009') AND tipoMensaje <> 'BUSINESS_ERROR';
UPDATE dbo.CatalogoMensajeTecnico SET tipoMensaje = 'BUSINESS_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo IN ('CORR_001', 'KPI_002', 'FES_009') AND tipoMensaje <> 'BUSINESS_ERROR';
UPDATE dbo.CatalogoMensajeUsuario SET tipoMensaje = 'VALIDATION_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'FES_003' AND tipoMensaje <> 'VALIDATION_ERROR';
UPDATE dbo.CatalogoMensajeTecnico SET tipoMensaje = 'VALIDATION_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'FES_003' AND tipoMensaje <> 'VALIDATION_ERROR';
UPDATE dbo.CatalogoMensajeUsuario SET tipoMensaje = 'TECHNICAL_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'AQR_006' AND tipoMensaje <> 'TECHNICAL_ERROR';
UPDATE dbo.CatalogoMensajeTecnico SET tipoMensaje = 'TECHNICAL_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'AQR_006' AND tipoMensaje <> 'TECHNICAL_ERROR';
GO
PRINT 'MIGRACION 106 DOWN: completada';
GO
