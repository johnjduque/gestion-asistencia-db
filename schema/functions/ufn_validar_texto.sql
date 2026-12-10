USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    FUNCTION [dbo].[ufn_validar_texto] (
    @p_texto NVARCHAR(MAX)
)
RETURNS BIT
AS
BEGIN
    DECLARE @resultado BIT = 1;

    -- 1. Validaci?n de Vac?o o Nulo
    -- Si el valor es exactamente '', la funci?n devuelve 0
    IF @p_texto IS NULL OR TRIM(@p_texto) = ''
    BEGIN
        SET @resultado = 0;
    END
    -- 2. Validaci?n de caracteres permitidos (Incluye n?meros 0-9)
    -- Si encuentra algo que NO sea letras, n?meros, tildes o espacios, devuelve 0
    ELSE IF PATINDEX('%[^A-Za-zaeiouaeiouuu0-9 ''-]%', REPLACE(@p_texto, NCHAR(8217), N'''')) > 0
    BEGIN
        SET @resultado = 0;
    END
    -- E2E P3 (Ola 2 F-08 / V2B-073): el guion y el apostrofo (recto o tipografico) se admiten dentro del nombre ('Maria-Jose',
    -- 'O''Neil'), como en el cliente y el servicio web; no al inicio ni al final ni pegados a otro separador o espacio.
    ELSE IF REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'[-'']%' OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[-'']'
         OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[-''][-'' ]%' OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[ ][-'']%'
    BEGIN
        SET @resultado = 0;
    END

    RETURN @resultado;
END;
GO
