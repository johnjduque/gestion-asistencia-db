USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-006 (migracion 140): el numero de identificacion es texto (cedulas con ceros a la izquierda, pasaportes con letras).
-- Forma normalizada que se guarda y se compara: sin espacios al inicio ni al final y en mayusculas. NULL si el valor es NULL.
-- La validez del formato la decide ufn_validar_numero_identificacion.
CREATE OR ALTER FUNCTION [dbo].[ufn_normalizar_numero_identificacion] (
    @numero NVARCHAR(4000)
)
RETURNS NVARCHAR(4000)
AS
BEGIN
    RETURN UPPER(TRIM(@numero));
END;
GO
