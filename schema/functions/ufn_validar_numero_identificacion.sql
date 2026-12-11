USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-006 (migracion 140): valida el numero de identificacion como texto (cedulas con ceros a la izquierda, pasaportes con letras).
-- Es valido si, sin espacios al inicio ni al final, mide entre VALIDACION/NUMERO_IDENTIFICACION_MIN_DIGITOS (4) y
-- VALIDACION/NUMERO_IDENTIFICACION_MAX_DIGITOS (20) caracteres y solo tiene letras A-Z (sin tildes ni enie) y digitos 0-9, sin
-- espacios internos. El patron se evalua en intercalacion binaria para que los rangos sean ASCII y no letras acentuadas.
-- Devuelve 0 (invalido) para NULL, vacio o si faltan los parametros. Reemplaza a ufn_validar_numero (BIGINT, 6 a 10 digitos).
CREATE OR ALTER FUNCTION [dbo].[ufn_validar_numero_identificacion] (
    @numero NVARCHAR(4000)
)
RETURNS BIT
AS
BEGIN
    DECLARE @resultado BIT = 0;
    DECLARE @texto     NVARCHAR(4000) = TRIM(@numero);
    DECLARE @minimo    INT = TRY_CAST(dbo.ufn_obtener_parametro('VALIDACION', 'NUMERO_IDENTIFICACION_MIN_DIGITOS') AS INT);
    DECLARE @maximo    INT = TRY_CAST(dbo.ufn_obtener_parametro('VALIDACION', 'NUMERO_IDENTIFICACION_MAX_DIGITOS') AS INT);

    -- 1. Sin valor o sin limites configurados
    IF @texto IS NULL OR @minimo IS NULL OR @maximo IS NULL
    BEGIN
        SET @resultado = 0;
    END
    -- 2. Longitud fuera de rango
    ELSE IF LEN(@texto) < @minimo OR LEN(@texto) > @maximo
    BEGIN
        SET @resultado = 0;
    END
    -- 3. Algun caracter que no sea letra A-Z ni digito (incluye espacios internos)
    ELSE IF @texto COLLATE Latin1_General_BIN2 LIKE N'%[^0-9A-Za-z]%'
    BEGIN
        SET @resultado = 0;
    END
    ELSE
    BEGIN
        SET @resultado = 1;
    END

    RETURN @resultado;
END;
GO
