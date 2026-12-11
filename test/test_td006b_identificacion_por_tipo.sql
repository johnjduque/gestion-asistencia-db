USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- TD-006B (migracion 146): el numero de identificacion se valida con la regla de su tipo (decision de Sergio, 2026-12-11).
--   CC: solo digitos, 6 a 10 | TI: solo digitos, 6 a 11 | CE: solo digitos, 6 a 10 | PEP: solo digitos, 6 a 15 | PA: letras y digitos, 5 a 20
--   TD006B_01_COLUMNAS_Y_SEMILLA        TipoIdentificacion tiene admiteLetras, longitudMinima y longitudMaxima (NOT NULL, CHECK) con la
--                                       regla sembrada; uv_tipo_identificacion la expone
--   TD006B_02_FUNCION_POR_TIPO          ufn_validar_numero_identificacion_tipo: CC con letra y CC de 5 digitos rechazadas, bordes por tipo,
--                                       PA alfanumerico aceptado, PEP de 15 digitos aceptado, tipo NULL usa el defecto CC, tipo inexistente,
--                                       numero NULL, vacio y simbolos rechazados
--   TD006B_03_SINCRONIZAR_POR_TIPO      usp_sincronizar_usuario_interno rechaza CC con letras (ERR_NUMERO_IDENTIFICACION_INVALIDO, sin fila)
--                                       y acepta el pasaporte alfanumerico en mayusculas
--   TD006B_04_RESOLVER_ALTA_POR_TIPO    usp_resolver_persona_alta_interno: tipo NULL (defecto CC) con letras se rechaza; el mismo numero como PA
--                                       pasa; una persona existente conserva su documento
--   TD006B_05_CORREGIR_POR_TIPO         usp_corregir_documento_usuario_interno (soloValidar): CC con letras se rechaza; PA alfanumerico pasa
--   TD006B_06_MENSAJE                   texto del mensaje ERR_NUMERO_IDENTIFICACION_INVALIDO menciona el tipo de documento
--   TD006B_TRANCOUNT_ZERO
-- Todo corre en UNA transaccion con ROLLBACK final.
-- ============================================================================
IF OBJECT_ID('tempdb..#td006b_expect') IS NOT NULL DROP PROCEDURE #td006b_expect;
GO
CREATE PROCEDURE #td006b_expect @label VARCHAR(100), @ok BIT
AS
BEGIN
    IF @ok IS NULL OR @ok <> 1
    BEGIN
        DECLARE @m NVARCHAR(300) = CONCAT(N'TEST FAILED: ', @label);
        THROW 59710, @m, 1;
    END
END;
GO

PRINT 'TEST START: test_td006b_identificacion_por_tipo';

DECLARE @tipoCC  UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CC');
DECLARE @tipoTI  UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'TI');
DECLARE @tipoCE  UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CE');
DECLARE @tipoPEP UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'PEP');
DECLARE @tipoPA  UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'PA');
IF @tipoCC IS NULL OR @tipoTI IS NULL OR @tipoCE IS NULL OR @tipoPEP IS NULL OR @tipoPA IS NULL
    THROW 59711, 'TEST FAILED: TD006B faltan tipos de identificacion en el seed.', 1;

DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @ok BIT, @mu NVARCHAR(4000), @mt NVARCHAR(4000), @estado BIT, @antes INT, @despues INT;
DECLARE @msgInvalido NVARCHAR(4000) = (SELECT contenido FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO');
DECLARE @idTipoAlta UNIQUEIDENTIFIER, @idUsuarioAlta UNIQUEIDENTIFIER, @idUsuarioPa UNIQUEIDENTIFIER, @cambiado BIT;

BEGIN TRANSACTION;
BEGIN TRY
    -- ===================================================================== 01
    SET @ok = CASE WHEN (SELECT COUNT(*) FROM sys.columns c
                         WHERE c.object_id = OBJECT_ID('dbo.TipoIdentificacion') AND c.is_nullable = 0
                           AND ((c.name = 'admiteLetras' AND c.system_type_id = TYPE_ID('bit'))
                             OR (c.name IN ('longitudMinima', 'longitudMaxima') AND c.system_type_id = TYPE_ID('int')))) = 3
                    AND EXISTS (SELECT 1 FROM sys.check_constraints k WHERE k.name = 'CK_TipoIdentificacion_longitud')
                    AND (SELECT COUNT(*) FROM dbo.uv_tipo_identificacion v
                         INNER JOIN (VALUES ('CC', 0, 6, 10), ('TI', 0, 6, 11), ('CE', 0, 6, 10), ('PEP', 0, 6, 15), ('PA', 1, 5, 20))
                                    AS r (codigo, letras, minimo, maximo)
                                 ON r.codigo = v.tipoIdentificacion AND r.letras = v.admiteLetras
                                AND r.minimo = v.longitudMinima AND r.maximo = v.longitudMaxima) = 5
                   THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_01_COLUMNAS_Y_SEMILLA', @ok;
    BEGIN TRY
        UPDATE dbo.TipoIdentificacion SET longitudMinima = 12 WHERE id = @tipoCC;
        SET @ok = 0;
    END TRY
    BEGIN CATCH
        SET @ok = CASE WHEN ERROR_NUMBER() = 547 THEN 1 ELSE 0 END;
    END CATCH;
    EXEC #td006b_expect 'TD006B_01_COLUMNAS_Y_SEMILLA (CHECK minimo <= maximo)', @ok;
    PRINT 'TEST_PASS:TD006B_01_COLUMNAS_Y_SEMILLA';

    -- ===================================================================== 02
    SET @ok = CASE WHEN dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'1017000001') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'123456') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'00123456') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N' 123456 ') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'12345') = 0           -- CC de 5 digitos
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'12345678901') = 0     -- CC de 11 digitos
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'10170A0001') = 0      -- CC con letra
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, N'ab123456') = 0        -- CC con letras minusculas
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoTI, N'12345678901') = 1     -- TI de 11
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoTI, N'123456789012') = 0    -- TI de 12
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoTI, N'1234567A') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCE, N'1234567890') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCE, N'12345678901') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCE, N'E1234567') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPEP, N'123456789012345') = 1  -- PEP de 15
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPEP, N'1234567890123456') = 0 -- PEP de 16
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPEP, N'12345') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'AB123456') = 1        -- PA alfanumerico
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'ab12c') = 1           -- PA de 5
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'12345678901234567890') = 1
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'AB12') = 0            -- PA de 4
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'AB-12345') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'AB 12345') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'ÑB12345') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(NULL, N'1017000001') = 1         -- tipo NULL => CC
                    AND dbo.ufn_validar_numero_identificacion_tipo(NULL, N'AB123456') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(NULL, N'12345') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(NEWID(), N'1017000001') = 0      -- tipo inexistente
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoCC, NULL) = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'') = 0
                    AND dbo.ufn_validar_numero_identificacion_tipo(@tipoPA, N'１２３４５６') = 0
                   THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_02_FUNCION_POR_TIPO', @ok;
    PRINT 'TEST_PASS:TD006B_02_FUNCION_POR_TIPO';

    -- ===================================================================== 03
    SELECT @antes = COUNT(*) FROM dbo.Usuario;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'AB123456',
        @primerApellido = N'Cedula', @segundoApellido = N'', @primerNombre = N'Letras', @segundoNombre = N'',
        @correo = N'cc.letras.td006b@uco.edu.co', @password = N'HashBackend_QaTd006b', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SELECT @despues = COUNT(*) FROM dbo.Usuario;
    SET @ok = CASE WHEN @estado = 0 AND @antes = @despues AND @mu = @msgInvalido THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_03_SINCRONIZAR_POR_TIPO (CC con letras)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = N'12345',
        @primerApellido = N'Cedula', @segundoApellido = N'', @primerNombre = N'Corta', @segundoNombre = N'',
        @correo = N'cc.corta.td006b@uco.edu.co', @password = N'HashBackend_QaTd006b', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SELECT @despues = COUNT(*) FROM dbo.Usuario;
    SET @ok = CASE WHEN @estado = 0 AND @antes = @despues AND @mu = @msgInvalido THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_03_SINCRONIZAR_POR_TIPO (CC de 5 digitos)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoPA, @numeroIdentificacion = N' xy98765z ',
        @primerApellido = N'Pasaporte', @segundoApellido = N'', @primerNombre = N'Intercambio', @segundoNombre = N'',
        @correo = N'pa.td006b@uco.edu.co', @password = N'HashBackend_QaTd006b', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SELECT @idUsuarioPa = u.id FROM dbo.uv_usuario u WHERE u.correo = N'pa.td006b@uco.edu.co' AND u.numeroIdentificacion = N'XY98765Z';
    SET @ok = CASE WHEN @estado = 1 AND @idUsuarioPa IS NOT NULL THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_03_SINCRONIZAR_POR_TIPO (PA alfanumerico)', @ok;
    EXEC dbo.usp_sincronizar_usuario_interno
        @idTipoIdIdentificacion = @tipoPEP, @numeroIdentificacion = N'123456789012345',
        @primerApellido = N'Permiso', @segundoApellido = N'', @primerNombre = N'Especial', @segundoNombre = N'',
        @correo = N'pep.td006b@uco.edu.co', @password = N'HashBackend_QaTd006b', @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 1 AND EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE correo = N'pep.td006b@uco.edu.co' AND numeroIdentificacion = N'123456789012345')
                   THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_03_SINCRONIZAR_POR_TIPO (PEP de 15 digitos)', @ok;
    PRINT 'TEST_PASS:TD006B_03_SINCRONIZAR_POR_TIPO';

    -- ===================================================================== 04
    SET @idTipoAlta = NULL;
    EXEC dbo.usp_resolver_persona_alta_interno
        @idTipoIdIdentificacion = @idTipoAlta OUTPUT, @numeroIdentificacion = N'AB123456', @correo = N'nuevo.td006b@uco.edu.co',
        @codigoRol = 'DECANO', @validarCorreoInstitucional = 0, @idUsuario = @idUsuarioAlta OUTPUT, @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 0 AND @idTipoAlta = @tipoCC AND @mu = @msgInvalido THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_04_RESOLVER_ALTA_POR_TIPO (tipo NULL => CC con letras)', @ok;
    SET @idTipoAlta = @tipoPA;
    EXEC dbo.usp_resolver_persona_alta_interno
        @idTipoIdIdentificacion = @idTipoAlta OUTPUT, @numeroIdentificacion = N'AB123456', @correo = N'nuevo.td006b@uco.edu.co',
        @codigoRol = 'DECANO', @validarCorreoInstitucional = 0, @idUsuario = @idUsuarioAlta OUTPUT, @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 1 AND @idUsuarioAlta IS NULL THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_04_RESOLVER_ALTA_POR_TIPO (PA alfanumerico)', @ok;
    -- Persona existente con documento que ya no cumple la regla (dato anterior): conserva su documento y no se rechaza por formato
    UPDATE dbo.Usuario SET tipoIdIdentificacion = @tipoCC WHERE id = @idUsuarioPa;
    SET @idTipoAlta = @tipoCC;
    EXEC dbo.usp_resolver_persona_alta_interno
        @idTipoIdIdentificacion = @idTipoAlta OUTPUT, @numeroIdentificacion = N'XY98765Z', @correo = N'pa.td006b@uco.edu.co',
        @codigoRol = 'DECANO', @validarCorreoInstitucional = 0, @idUsuario = @idUsuarioAlta OUTPUT, @idCorrelacion = @corr,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @estado OUTPUT;
    SET @ok = CASE WHEN @estado = 1 AND @idUsuarioAlta = @idUsuarioPa THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_04_RESOLVER_ALTA_POR_TIPO (persona existente)', @ok;
    UPDATE dbo.Usuario SET tipoIdIdentificacion = @tipoPA WHERE id = @idUsuarioPa;
    PRINT 'TEST_PASS:TD006B_04_RESOLVER_ALTA_POR_TIPO';

    -- ===================================================================== 05
    EXEC dbo.usp_corregir_documento_usuario_interno
        @idUsuario = @idUsuarioPa, @idTipoIdIdentificacion = @tipoCC, @numeroIdentificacion = NULL, @motivo = N'Cambio de tipo TD-006B',
        @idCorrelacion = @corr, @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT,
        @estadoResultado = @estado OUTPUT, @documentoCambiado = @cambiado OUTPUT, @soloValidar = 1;
    SET @ok = CASE WHEN @estado = 0 AND @mu = @msgInvalido THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_05_CORREGIR_POR_TIPO (pasa a CC con letras)', @ok;
    EXEC dbo.usp_corregir_documento_usuario_interno
        @idUsuario = @idUsuarioPa, @idTipoIdIdentificacion = NULL, @numeroIdentificacion = N'zz12345', @motivo = N'Correccion TD-006B',
        @idCorrelacion = @corr, @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT,
        @estadoResultado = @estado OUTPUT, @documentoCambiado = @cambiado OUTPUT, @soloValidar = 1;
    SET @ok = CASE WHEN @estado = 1 AND @cambiado = 1 THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_05_CORREGIR_POR_TIPO (PA alfanumerico)', @ok;
    PRINT 'TEST_PASS:TD006B_05_CORREGIR_POR_TIPO';

    -- ===================================================================== 06
    SET @ok = CASE WHEN @msgInvalido = N'El número de identificación no cumple el formato de su tipo de documento: la cédula, la tarjeta de identidad, la cédula de extranjería y el PEP solo admiten números; el pasaporte admite letras y números; sin espacios.'
                   THEN 1 ELSE 0 END;
    EXEC #td006b_expect 'TD006B_06_MENSAJE', @ok;
    PRINT 'TEST_PASS:TD006B_06_MENSAJE';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg NVARCHAR(4000) = CONCAT(N'TEST FAILED: TD006B ', ERROR_MESSAGE());
    THROW 59719, @msg, 1;
END CATCH;

IF @@TRANCOUNT <> 0
    THROW 59718, 'TEST FAILED: TD006B_TRANCOUNT_ZERO', 1;
PRINT 'TEST_PASS:TD006B_TRANCOUNT_ZERO';
IF OBJECT_ID('tempdb..#td006b_expect') IS NOT NULL DROP PROCEDURE #td006b_expect;
GO
