-- ============================================================================
-- MIGRACION UP 140: TD-006, numero de identificacion como texto (tabla, funciones, parametros y mensajes)
--   TD-006 (decision de Sergio, 2026-12-11): dbo.Usuario.numeroIdentificacion pasa de INT a NVARCHAR(20) para admitir pasaportes con
--   letras y cedulas con ceros a la izquierda. Regla: 4 a 20 caracteres, solo A-Z y 0-9, sin espacios; se guarda en mayusculas y sin
--   espacios al inicio ni al final. Los datos existentes conservan el valor (el entero pasado a texto).
--   Crea ufn_normalizar_numero_identificacion y ufn_validar_numero_identificacion, ajusta los limites VALIDACION/NUMERO_IDENTIFICACION_*
--   (4 y 20) y el texto de ERR_NUMERO_IDENTIFICACION_INVALIDO. Los procedimientos viajan en 141 y 142.
--   Down: 140_td006_identificacion_texto_down.sql (falla de forma controlada si algun valor no vuelve a entero sin perdida).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 140 UP: TD-006, numero de identificacion como texto';
GO
-- PASO 1: funciones nuevas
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
-- PASO 2: limites de validacion (4 a 20 caracteres) y texto del mensaje
UPDATE dbo.CatalogoParametro
SET valor = '4', valorDefecto = '4', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MIN_DIGITOS';
UPDATE dbo.CatalogoParametro
SET valor = '20', valorDefecto = '20', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MAX_DIGITOS';
UPDATE dbo.CatalogoMensajeUsuario
SET contenido = N'El número de identificación debe tener entre 4 y 20 caracteres, solo letras y números, sin espacios.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
UPDATE dbo.CatalogoMensajeTecnico
SET contenido = N'Backend (VALIDATION_ERROR, UsuarioErrorCode): El numero de identificacion debe tener entre 4 y 20 caracteres, solo letras y numeros, sin espacios.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
GO

-- PASO 3: columna de texto. El indice unico (tipo, numero) se suelta y se vuelve a crear; el entero pasa a texto sin perder el valor.
IF EXISTS (SELECT 1 FROM sys.columns
           WHERE object_id = OBJECT_ID('dbo.Usuario') AND name = 'numeroIdentificacion' AND system_type_id = TYPE_ID('int'))
BEGIN
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_Usuario_tipo_numero' AND object_id = OBJECT_ID('dbo.Usuario'))
    BEGIN
        DROP INDEX UX_Usuario_tipo_numero ON dbo.Usuario;
    END
    ALTER TABLE dbo.Usuario ALTER COLUMN numeroIdentificacion NVARCHAR(20) NOT NULL;
    CREATE UNIQUE NONCLUSTERED INDEX UX_Usuario_tipo_numero ON dbo.Usuario (tipoIdIdentificacion, numeroIdentificacion);
END
GO

-- PASO 4: metadatos de vistas y funciones que leen la columna
-- Refrescar los metadatos de las vistas y de las funciones en linea que leen dbo.Usuario (dos pasadas: hay vistas sobre vistas).
DECLARE @pasada INT = 1;
DECLARE @nombre NVARCHAR(512);
DECLARE @tipo   CHAR(2);
WHILE @pasada <= 2
BEGIN
    DECLARE refrescar CURSOR LOCAL FAST_FORWARD FOR
        SELECT QUOTENAME(SCHEMA_NAME(o.schema_id)) + N'.' + QUOTENAME(o.name), o.type
        FROM sys.objects o
        WHERE o.type IN ('V', 'IF') AND o.is_ms_shipped = 0
        ORDER BY o.name;
    OPEN refrescar;
    FETCH NEXT FROM refrescar INTO @nombre, @tipo;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF @tipo = 'V'
        BEGIN
            EXEC sys.sp_refreshview @viewname = @nombre;
        END
        ELSE
        BEGIN
            EXEC sys.sp_refreshsqlmodule @name = @nombre;
        END
        FETCH NEXT FROM refrescar INTO @nombre, @tipo;
    END
    CLOSE refrescar;
    DEALLOCATE refrescar;
    SET @pasada = @pasada + 1;
END
GO
