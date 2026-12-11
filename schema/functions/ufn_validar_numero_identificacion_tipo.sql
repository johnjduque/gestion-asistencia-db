USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-006B (migracion 146): valida el numero de identificacion con la regla de su tipo de documento.
-- El tipo efectivo es @idTipoIdentificacion o, si llega NULL, el de IDENTIDAD/TIPO_IDENTIFICACION_DEFECTO (CC).
-- Es valido si cumple la regla general (ufn_validar_numero_identificacion: 4 a 20 letras A-Z o digitos, sin espacios internos) y,
-- sin espacios al inicio ni al final, mide entre longitudMinima y longitudMaxima del tipo; si el tipo no admite letras
-- (admiteLetras = 0) solo puede tener digitos 0-9. El patron se evalua en intercalacion binaria (rangos ASCII).
-- Devuelve 0 (invalido) para NULL, para un tipo inexistente o sin regla, o si falta el parametro del tipo por defecto.
CREATE OR ALTER FUNCTION [dbo].[ufn_validar_numero_identificacion_tipo] (
    @idTipoIdentificacion UNIQUEIDENTIFIER,
    @numero               NVARCHAR(4000)
)
RETURNS BIT
AS
BEGIN
    DECLARE @resultado      BIT = 0;
    DECLARE @texto          NVARCHAR(4000) = TRIM(@numero);
    DECLARE @idTipoEfectivo UNIQUEIDENTIFIER = @idTipoIdentificacion;
    DECLARE @codigoDefecto  NVARCHAR(50) = dbo.ufn_obtener_parametro_texto(NULL, 'IDENTIDAD', 'TIPO_IDENTIFICACION_DEFECTO');
    DECLARE @admiteLetras   BIT;
    DECLARE @minimo         INT;
    DECLARE @maximo         INT;

    -- 1. Tipo efectivo: el recibido o el tipo por defecto del catalogo
    IF @idTipoEfectivo IS NULL
    BEGIN
        SELECT TOP 1 @idTipoEfectivo = t.id
        FROM dbo.uv_tipo_identificacion t
        WHERE t.tipoIdentificacion = @codigoDefecto
        ORDER BY t.id ASC;
    END

    SELECT TOP 1 @admiteLetras = t.admiteLetras, @minimo = t.longitudMinima, @maximo = t.longitudMaxima
    FROM dbo.uv_tipo_identificacion t
    WHERE t.id = @idTipoEfectivo;

    -- 2. Regla general (incluye NULL, vacio, simbolos y espacios internos)
    IF dbo.ufn_validar_numero_identificacion(@texto) = 0
    BEGIN
        SET @resultado = 0;
    END
    -- 3. Tipo inexistente o sin regla configurada
    ELSE IF @admiteLetras IS NULL OR @minimo IS NULL OR @maximo IS NULL
    BEGIN
        SET @resultado = 0;
    END
    -- 4. Longitud fuera del rango del tipo
    ELSE IF LEN(@texto) < @minimo OR LEN(@texto) > @maximo
    BEGIN
        SET @resultado = 0;
    END
    -- 5. Tipo solo numerico con algun caracter que no es digito
    ELSE IF @admiteLetras = 0 AND @texto COLLATE Latin1_General_BIN2 LIKE N'%[^0-9]%'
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
