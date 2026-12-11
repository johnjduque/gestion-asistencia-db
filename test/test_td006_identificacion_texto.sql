USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- TD-006 (migraciones 140 a 142): el numero de identificacion es texto (NVARCHAR(20)).
--   Regla: sin espacios al inicio ni al final, entre 4 y 20 caracteres, solo A-Z y 0-9; se guarda en mayusculas.
--   TD006_01_COLUMNA_TEXTO_E_INDICE        dbo.Usuario y todas las vistas devuelven NVARCHAR(20); el indice unico (tipo, numero) existe
--   TD006_02_FUNCION_VALIDAR               ufn_validar_numero_identificacion: cedula con ceros, pasaporte, bordes 4 y 20; rechaza 3, 21,
--                                          espacios internos, simbolos, tildes, enie, vacio y NULL
--   TD006_03_FUNCION_NORMALIZAR            ufn_normalizar_numero_identificacion: recorta y pasa a mayusculas; NULL se conserva
--   TD006_04_ALTA_CEROS_Y_LETRAS           usp_sincronizar_usuario_interno conserva los ceros a la izquierda y guarda el pasaporte en mayusculas
--   TD006_05_UNICIDAD_NORMALIZADA          el mismo documento con otra capitalizacion o con espacios se rechaza (ERR_UNICIDAD_DOCUMENTO)
--   TD006_06_RECHAZA_FORMATO_INVALIDO      3 caracteres, espacios internos, simbolos y tildes: estadoResultado = 0 y sin fila nueva
--   TD006_07_PARAMETROS_Y_MENSAJE          limites 4 y 20 y texto del mensaje ERR_NUMERO_IDENTIFICACION_INVALIDO (TD-006B: menciona el tipo)
--   TD-006B (migracion 146): el pasaporte de 04 y 05 se da de alta como PA; la regla por tipo se prueba en test_td006b_identificacion_por_tipo.sql
--   TD006_TRANCOUNT_ZERO
-- Todo corre en UNA transaccion con ROLLBACK final.
-- ============================================================================
IF OBJECT_ID('tempdb..#td006_expect') IS NOT NULL DROP PROCEDURE #td006_expect;
GO
CREATE PROCEDURE #td006_expect @label VARCHAR(100), @ok BIT
AS
BEGIN
    IF @ok IS NULL OR @ok <> 1
    BEGIN
        DECLARE @m NVARCHAR(300) = CONCAT(N'TEST FAILED: ', @label);
        THROW 59700, @m, 1;
    END
END;
GO

PRINT 'TEST START: test_td006_identificacion_texto';

DECLARE @tipoCC UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CC');
-- TD-006B (migracion 146): el pasaporte (PA) admite letras; la cedula (CC) solo digitos. Los casos con letras usan PA.
DECLARE @tipoPA UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'PA');
IF @tipoCC IS NULL OR @tipoPA IS NULL
    THROW 59701, 'TEST FAILED: TD006 faltan los tipos de identificacion CC o PA en el seed.', 1;

DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @ok BIT, @n INT, @mu NVARCHAR(4000), @mt NVARCHAR(4000), @estado BIT, @antes INT, @despues INT;
DECLARE @veintiuno NVARCHAR(4000) = N'123456789012345678901';

BEGIN TRANSACTION;
BEGIN TRY
    -- ===================================================================== 01
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM sys.columns c
                                WHERE c.object_id = OBJECT_ID('dbo.Usuario') AND c.name = 'numeroIdentificacion'
                                  AND c.system_type_id = TYPE_ID('nvarchar') AND c.max_length = 40 AND c.is_nullable = 0)
                    AND NOT EXISTS (SELECT 1 FROM sys.columns c INNER JOIN sys.views v ON v.object_id = c.object_id
                                    WHERE c.name = 'numeroIdentificacion' AND NOT (c.system_type_id = TYPE_ID('nvarchar') AND c.max_length = 40))
                    AND EXISTS (SELECT 1 FROM sys.indexes i WHERE i.name = 'UX_Usuario_tipo_numero' AND i.object_id = OBJECT_ID('dbo.Usuario') AND i.is_unique = 1)
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_01_COLUMNA_TEXTO_E_INDICE', @ok;
    PRINT 'TEST_PASS:TD006_01_COLUMNA_TEXTO_E_INDICE';

    -- ===================================================================== 02
    SET @ok = CASE WHEN dbo.ufn_validar_numero_identificacion(N'1017000001') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'00123456') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'AB123456') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'ab123456') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'ABCD') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'1234') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'12345678901234567890') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'  AB1234  ') = 1
                    AND dbo.ufn_validar_numero_identificacion(N'123') = 0
                    AND dbo.ufn_validar_numero_identificacion(@veintiuno) = 0
                    AND dbo.ufn_validar_numero_identificacion(N'AB 1234') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'AB-1234') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'AB.1234') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'ÁB1234') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'ÑU1234') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'ß12345') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'１２３４５６') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'') = 0
                    AND dbo.ufn_validar_numero_identificacion(N'    ') = 0
                    AND dbo.ufn_validar_numero_identificacion(NULL) = 0
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_02_FUNCION_VALIDAR', @ok;
    PRINT 'TEST_PASS:TD006_02_FUNCION_VALIDAR';

    -- ===================================================================== 03
    SET @ok = CASE WHEN dbo.ufn_normalizar_numero_identificacion(N'  ab12cd34 ') = N'AB12CD34'
                    AND dbo.ufn_normalizar_numero_identificacion(N'00123456') = N'00123456'
                    AND dbo.ufn_normalizar_numero_identificacion(NULL) IS NULL
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_03_FUNCION_NORMALIZAR', @ok;
    PRINT 'TEST_PASS:TD006_03_FUNCION_NORMALIZAR';

    -- ===================================================================== 04
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoPA, @numeroIdentificacion = N'  ab12cd34 ',
        @primerApellido = N'Pasaporte', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'pasaporte.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 1
                    AND EXISTS (SELECT 1 FROM dbo.Usuario WHERE correo = N'pasaporte.qa.td006@uco.edu.co' AND numeroIdentificacion = N'AB12CD34')
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_04_ALTA_CEROS_Y_LETRAS (pasaporte)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'00123456',
        @primerApellido = N'Cedula', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'cedula.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 1
                    AND EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo = N'cedula.qa.td006@uco.edu.co' AND numeroIdentificacion = N'00123456')
                    AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo = N'cedula.qa.td006@uco.edu.co' AND numeroIdentificacion = N'123456')
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_04_ALTA_CEROS_Y_LETRAS (ceros a la izquierda)', @ok;
    PRINT 'TEST_PASS:TD006_04_ALTA_CEROS_Y_LETRAS';

    -- ===================================================================== 05
    SELECT @antes = COUNT(*) FROM dbo.Usuario;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoPA, @numeroIdentificacion = N' Ab12Cd34',
        @primerApellido = N'Otro', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'otro.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SELECT @despues = COUNT(*) FROM dbo.Usuario;
    SET @ok = CASE WHEN @estado = 0 AND @antes = @despues AND (@mt LIKE N'%AB12CD34%' OR @mt LIKE N'%ERR_UNICIDAD_DOCUMENTO%') THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_05_UNICIDAD_NORMALIZADA', @ok;
    PRINT 'TEST_PASS:TD006_05_UNICIDAD_NORMALIZADA';

    -- ===================================================================== 06
    SELECT @antes = COUNT(*) FROM dbo.Usuario;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'123',
        @primerApellido = N'Corto', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'corto.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 0 THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_06_RECHAZA_FORMATO_INVALIDO (3 caracteres)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'AB 1234',
        @primerApellido = N'Espacio', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'espacio.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 0 THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_06_RECHAZA_FORMATO_INVALIDO (espacio interno)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'AB-1234',
        @primerApellido = N'Simbolo', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'simbolo.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 0 THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_06_RECHAZA_FORMATO_INVALIDO (simbolo)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'ÁB1234',
        @primerApellido = N'Tilde', @segundoApellido = N'', @primerNombre = N'Qa', @segundoNombre = N'',
        @correo = N'tilde.qa.td006@uco.edu.co', @password = N'HashBackend_QaTd006', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 0 THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_06_RECHAZA_FORMATO_INVALIDO (tilde)', @ok;
    SELECT @despues = COUNT(*) FROM dbo.Usuario;
    SET @ok = CASE WHEN @antes = @despues THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_06_RECHAZA_FORMATO_INVALIDO (sin filas nuevas)', @ok;
    PRINT 'TEST_PASS:TD006_06_RECHAZA_FORMATO_INVALIDO';

    -- ===================================================================== 07
    SET @ok = CASE WHEN (SELECT valor FROM dbo.CatalogoParametro WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MIN_DIGITOS') = '4'
                    AND (SELECT valor FROM dbo.CatalogoParametro WHERE grupo = 'VALIDACION' AND clave = 'NUMERO_IDENTIFICACION_MAX_DIGITOS') = '20'
                    AND EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario
                                WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO'
                                  AND contenido = N'El número de identificación no cumple el formato de su tipo de documento: la cédula, la tarjeta de identidad, la cédula de extranjería y el PEP solo admiten números; el pasaporte admite letras y números; sin espacios.')
                   THEN 1 ELSE 0 END;
    EXEC #td006_expect 'TD006_07_PARAMETROS_Y_MENSAJE', @ok;
    PRINT 'TEST_PASS:TD006_07_PARAMETROS_Y_MENSAJE';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg NVARCHAR(4000) = CONCAT(N'TEST FAILED: TD006 ', ERROR_MESSAGE());
    THROW 59799, @msg, 1;
END CATCH;

IF @@TRANCOUNT <> 0
    THROW 59798, 'TEST FAILED: TD006_TRANCOUNT_ZERO', 1;
PRINT 'TEST_PASS:TD006_TRANCOUNT_ZERO';
IF OBJECT_ID('tempdb..#td006_expect') IS NOT NULL DROP PROCEDURE #td006_expect;
GO
