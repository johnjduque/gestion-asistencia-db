-- ============================================================================
-- MIGRACION UP 106: tipos del catalogo de mensajes alineados con el backend (DEUDA-002 A: TD-131)
--   CORR_001, KPI_002, FES_003 y FES_009 -> TECHNICAL_ERROR (el backend los publica como fallo tecnico, 500).
--   AQR_006 -> BUSINESS_ERROR (el backend lo publica como conflicto 409).
--   Aplica a CatalogoMensajeUsuario y CatalogoMensajeTecnico; la severidad no cambia. Idempotente (UPDATE por codigo).
--   Down: 106_deuda002_a_td131_tipos_catalogo_down.sql. Semillas: schema/seed/04, 18, 34 y 35.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 106 UP: tipos del catalogo de mensajes (DEUDA-002 A: TD-131)';
GO
UPDATE dbo.CatalogoMensajeUsuario SET tipoMensaje = 'TECHNICAL_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo IN ('CORR_001', 'KPI_002', 'FES_003', 'FES_009') AND tipoMensaje <> 'TECHNICAL_ERROR';
UPDATE dbo.CatalogoMensajeTecnico SET tipoMensaje = 'TECHNICAL_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo IN ('CORR_001', 'KPI_002', 'FES_003', 'FES_009') AND tipoMensaje <> 'TECHNICAL_ERROR';
UPDATE dbo.CatalogoMensajeUsuario SET tipoMensaje = 'BUSINESS_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'AQR_006' AND tipoMensaje <> 'BUSINESS_ERROR';
UPDATE dbo.CatalogoMensajeTecnico SET tipoMensaje = 'BUSINESS_ERROR', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'AQR_006' AND tipoMensaje <> 'BUSINESS_ERROR';
GO
PRINT 'MIGRACION 106 UP: completada';
GO
