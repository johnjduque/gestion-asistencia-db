USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-002 A / TD-131 (lado BD): el tipo del catalogo de mensajes refleja lo que el backend publica.
--   CORR_001, KPI_002, FES_003 y FES_009 son fallos tecnicos (500) -> TECHNICAL_ERROR.
--   AQR_006 (PIN repetido, reintento) se publica como 409 -> BUSINESS_ERROR.
--   Aplica a CatalogoMensajeUsuario y CatalogoMensajeTecnico. La severidad no cambia.
-- 01  tipo de los cinco codigos en ambos catalogos
-- 02  la severidad conserva el valor previo (CORR_001 ALTO/CRITICO, KPI_002 CRITICO, FES_003 y FES_009 MEDIO, AQR_006 BAJO)
-- ============================================================================
PRINT 'TEST START: test_deuda002_a_td131_tipos_catalogo';
GO

DECLARE @esperados TABLE (codigo VARCHAR(100) PRIMARY KEY, tipo VARCHAR(50) NOT NULL);
INSERT INTO @esperados (codigo, tipo) VALUES
    ('CORR_001', 'TECHNICAL_ERROR'), ('KPI_002', 'TECHNICAL_ERROR'), ('FES_003', 'TECHNICAL_ERROR'),
    ('FES_009', 'TECHNICAL_ERROR'), ('AQR_006', 'BUSINESS_ERROR');
DECLARE @malos NVARCHAR(MAX) = (
    SELECT STRING_AGG(CONCAT(x.catalogo, ':', x.codigo, '=', ISNULL(x.tipoMensaje, 'AUSENTE'), '(esperado ', x.tipo, ')'), '; ')
    FROM (
        SELECT 'usuario' AS catalogo, e.codigo, e.tipo, m.tipoMensaje FROM @esperados e LEFT JOIN dbo.CatalogoMensajeUsuario m ON m.codigo = e.codigo
        UNION ALL
        SELECT 'tecnico', e.codigo, e.tipo, m.tipoMensaje FROM @esperados e LEFT JOIN dbo.CatalogoMensajeTecnico m ON m.codigo = e.codigo
    ) x
    WHERE x.tipoMensaje IS NULL OR x.tipoMensaje <> x.tipo);
IF @malos IS NOT NULL
    THROW 57990, 'TEST FAILED: DEUDA002_A_TD131_01_TIPOS_DEL_CATALOGO tipos distintos de los publicados por el backend.', 1;
PRINT 'TEST_PASS:DEUDA002_A_TD131_01_TIPOS_DEL_CATALOGO';
GO

DECLARE @cambiadas INT = (
    SELECT COUNT(1) FROM dbo.CatalogoMensajeUsuario
    WHERE (codigo = 'KPI_002' AND severidad <> 'CRITICO') OR (codigo = 'FES_003' AND severidad <> 'MEDIO')
       OR (codigo = 'FES_009' AND severidad <> 'MEDIO') OR (codigo = 'AQR_006' AND severidad <> 'BAJO')
       OR (codigo = 'CORR_001' AND severidad <> 'ALTO'));
IF @cambiadas <> 0
    THROW 57991, 'TEST FAILED: DEUDA002_A_TD131_02 la severidad del catalogo de usuario cambio.', 1;
PRINT 'TEST_PASS:DEUDA002_A_TD131_02_SEVERIDAD_SIN_CAMBIO';
GO
