USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-001 P2 / TD-007 (b): el detalle de un error nativo capturado en un CATCH sale con el prefijo DBCODE=SYS_001| (una sola vez),
-- como todo rechazo del sistema, para que el backend lo clasifique por codigo y no por texto. Lo usan los CATCH de los SP de comando.
-- Auditoria P2 (I-1): si el error capturado ya lleva su propio codigo (THROW 52xxx / 51000 con DBCODE=<codigo>| lanzado dentro del TRY, o el
-- tecnico de un interno relanzado), se devuelve tal cual: un unico DBCODE al inicio y es el del origen; solo un error nativo sale como SYS_001.
CREATE OR ALTER  FUNCTION [dbo].[ufn_obtener_detalle_error] (@idCorrelacion UNIQUEIDENTIFIER) RETURNS NVARCHAR(MAX) AS
BEGIN     
	DECLARE @tipo AS NVARCHAR(50) = 'ERROR'
	DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION')
	DECLARE @mensajeError NVARCHAR(4000) = ERROR_MESSAGE()
	IF @mensajeError LIKE N'DBCODE=%' RETURN @mensajeError
	RETURN CONCAT('DBCODE=SYS_001|', [dbo].[ufn_obtener_mensaje_desde_plantilla](@idCorrelacionDefecto, @tipo, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(), ERROR_PROCEDURE(), ERROR_LINE(), @mensajeError))
END
GO
