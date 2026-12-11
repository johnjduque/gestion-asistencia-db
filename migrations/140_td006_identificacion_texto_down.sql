-- ============================================================================
-- MIGRACION DOWN 140: TD-006, numero de identificacion como texto (tabla, funciones, parametros y mensajes)
--   Devuelve numeroIdentificacion a INT, los limites a 6 y 10 y el texto anterior del mensaje; suelta las funciones nuevas.
--   Falla de forma controlada (THROW, sin cambios) si algun valor no vuelve a entero sin perdida (letras, ceros a la izquierda,
--   espacios o mas de 9 digitos), o si dos valores distintos darian el mismo entero para el mismo tipo de documento.
--   Se aplica despues de 141 y 142 (sus down restauran los procedimientos con INT).
--   Up: 140_td006_identificacion_texto_up.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 140 DOWN: TD-006, numero de identificacion como texto';
GO
-- PASO 1: comprobar que el regreso a entero no pierde informacion
IF EXISTS (SELECT 1 FROM sys.columns
           WHERE object_id = OBJECT_ID('dbo.Usuario') AND name = 'numeroIdentificacion' AND system_type_id <> TYPE_ID('int'))
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.Usuario u
               WHERE TRY_CAST(u.numeroIdentificacion AS INT) IS NULL
                  OR CAST(TRY_CAST(u.numeroIdentificacion AS INT) AS NVARCHAR(20)) <> u.numeroIdentificacion)
    BEGIN
        THROW 51000, N'MIGRACION 140 DOWN: hay numeros de identificacion con letras, ceros a la izquierda, espacios o fuera del rango entero; no se puede volver a INT sin perder datos. No se cambio nada.', 1;
    END
END
GO

-- PASO 2: columna entera de nuevo (el indice unico se suelta y se recrea)
IF EXISTS (SELECT 1 FROM sys.columns
           WHERE object_id = OBJECT_ID('dbo.Usuario') AND name = 'numeroIdentificacion' AND system_type_id <> TYPE_ID('int'))
BEGIN
    IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_Usuario_tipo_numero' AND object_id = OBJECT_ID('dbo.Usuario'))
    BEGIN
        DROP INDEX UX_Usuario_tipo_numero ON dbo.Usuario;
    END
    ALTER TABLE dbo.Usuario ALTER COLUMN numeroIdentificacion INT NOT NULL;
    CREATE UNIQUE NONCLUSTERED INDEX UX_Usuario_tipo_numero ON dbo.Usuario (tipoIdIdentificacion, numeroIdentificacion);
END
GO

-- PASO 3: limites y mensaje anteriores
UPDATE dbo.CatalogoParametro
SET valor = '6', valorDefecto = '6', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MIN_DIGITOS';
UPDATE dbo.CatalogoParametro
SET valor = '10', valorDefecto = '10', fechaModificacion = SYSUTCDATETIME()
WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MAX_DIGITOS';
UPDATE dbo.CatalogoMensajeUsuario
SET contenido = N'El número de identificación debe ser positivo y tener entre 6 y 10 dígitos.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
UPDATE dbo.CatalogoMensajeTecnico
SET contenido = N'Backend (VALIDATION_ERROR, UsuarioErrorCode): El numero de identificacion debe ser positivo y tener entre 6 y 10 digitos.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
GO

-- PASO 4: funciones nuevas fuera
DROP FUNCTION IF EXISTS dbo.ufn_validar_numero_identificacion;
GO
DROP FUNCTION IF EXISTS dbo.ufn_normalizar_numero_identificacion;
GO

-- PASO 5: metadatos de vistas y funciones que leen la columna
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
