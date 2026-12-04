USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- TD-093 (migracion 96): unicidad de personas y roles en las altas de decano y coordinador.
--   TD093_01  indices unicos, usp_resolver_persona_alta_interno y mensajes DEC_021, COO_004 y COO_005
--   TD093_02  decano con el numero de otra persona pero otro tipo de documento -> persona nueva (antes reutilizaba a la otra)
--   TD093_03  decano con documento de una persona y correo de otra -> ADS_004 sin escrituras
--   TD093_04  decano inactivo -> DEC_021 y sigue inactivo (antes "registrado exitosamente")
--   TD093_05  coordinador activo repetido -> COO_004 sin escrituras (antes "registrado exitosamente")
--   TD093_06  coordinador inactivo -> COO_005 y sigue inactivo
--   TD093_07  coordinador con documento de una persona y correo de otra -> ADS_004 sin escrituras
--   TD093_08  los indices rechazan correo, documento y fila de rol repetidos (2601)
-- Todo corre en UNA transaccion con ROLLBACK final.
-- ============================================================================
IF OBJECT_ID('tempdb..#td093_expect') IS NOT NULL DROP PROCEDURE #td093_expect;
GO
CREATE PROCEDURE #td093_expect @label VARCHAR(100), @ok BIT
AS
BEGIN
    IF @ok IS NULL OR @ok <> 1
    BEGIN
        DECLARE @m NVARCHAR(300) = CONCAT(N'TEST FAILED: ', @label);
        THROW 59650, @m, 1;
    END
END;
GO

PRINT 'TEST START: test_td093_unicidad_altas';

DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a INNER JOIN dbo.Usuario u ON u.id = a.usuario WHERE u.estado = 1 ORDER BY a.id);
DECLARE @inst UNIQUEIDENTIFIER, @uDecano UNIQUEIDENTIFIER, @facultad UNIQUEIDENTIFIER;
SELECT TOP 1 @uDecano = d.usuario, @facultad = f.id, @inst = f.institucion
FROM dbo.Facultad f INNER JOIN dbo.Decano d ON d.id = f.decano
WHERE d.estado = 1 AND f.estado = 1 ORDER BY f.id;
DECLARE @tipoCC UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CC');
DECLARE @tipoCE UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CE');
IF @uAdmin IS NULL OR @uDecano IS NULL OR @tipoCC IS NULL OR @tipoCE IS NULL
    THROW 59651, 'TEST FAILED: TD093 faltan fixtures del seed (administrador, decano con facultad o tipos CC y CE).', 1;

DECLARE @hash NVARCHAR(500) = N'HashBackend_QaTd093Unicidad1234567890';
DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @ok BIT, @n INT, @err INT, @nUsuarios INT, @nDecanos INT, @nCoordinadores INT;
DECLARE @uPersonaA UNIQUEIDENTIFIER = NEWID(), @uPersonaB UNIQUEIDENTIFIER = NEWID(), @uDecInactivo UNIQUEIDENTIFIER = NEWID();
DECLARE @uCoordActivo UNIQUEIDENTIFIER = NEWID(), @uCoordInactivo UNIQUEIDENTIFIER = NEWID();

CREATE TABLE #td093_res (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);

BEGIN TRANSACTION;
BEGIN TRY
    -- Personas de prueba: A y B sin rol (CC), un decano inactivo, un coordinador activo y uno inactivo de la facultad del decano
    INSERT dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
    VALUES (@uPersonaA, @tipoCC, 919300001, N'Persona', N'Qa', N'A', N'Td093', N'persona.a.qa.td093@uco.edu.co', 1, 1),
           (@uPersonaB, @tipoCC, 919300002, N'Persona', N'Qa', N'B', N'Td093', N'persona.b.qa.td093@uco.edu.co', 1, 1),
           (@uDecInactivo, @tipoCC, 919300003, N'Decano', N'Qa', N'Inactivo', N'Td093', N'decano.inactivo.qa.td093@uco.edu.co', 1, 1),
           (@uCoordActivo, @tipoCC, 919300004, N'Coord', N'Qa', N'Activo', N'Td093', N'coord.activo.qa.td093@uco.edu.co', 1, 1),
           (@uCoordInactivo, @tipoCC, 919300005, N'Coord', N'Qa', N'Inactivo', N'Td093', N'coord.inactivo.qa.td093@uco.edu.co', 1, 1);
    INSERT dbo.Decano (id, usuario, estado) VALUES (NEWID(), @uDecInactivo, 0);
    INSERT dbo.Coordinador (id, usuario, facultad, estado) VALUES (NEWID(), @uCoordActivo, @facultad, 1), (NEWID(), @uCoordInactivo, @facultad, 0);

    -- ---------------------------------------------------------------- TD093_01 objetos y mensajes
    SET @ok = IIF((SELECT COUNT(*) FROM sys.indexes WHERE is_unique = 1 AND name IN ('UX_Usuario_correo', 'UX_Usuario_tipo_numero', 'UX_Docente_usuario',
                    'UX_Decano_usuario', 'UX_Coordinador_usuario', 'UX_Estudiante_usuario', 'UX_Administrador_usuario')) = 7
              AND OBJECT_ID('dbo.usp_resolver_persona_alta_interno', 'P') IS NOT NULL
              AND (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('DEC_021', 'COO_004', 'COO_005')) = 3
              AND (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('DEC_021', 'COO_004', 'COO_005')) = 3, 1, 0);
    EXEC #td093_expect 'TD093_01_OBJETOS_Y_MENSAJES', @ok;
    PRINT 'TEST_PASS:TD093_01_OBJETOS_Y_MENSAJES';

    -- ---------------------------------------------------------------- TD093_02 mismo numero, otro tipo -> persona nueva
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_decano @idDecano = NULL, @numeroIdentificacion = 919300001, @primerNombre = N'Nuevo', @segundoNombre = N'',
        @primerApellido = N'Decano', @segundoApellido = N'Ce', @correo = N'decano.ce.qa.td093@uco.edu.co', @idFacultad = NULL, @nombreFacultad = NULL,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin, @idTipoIdIdentificacion = @tipoCE;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 1)
              AND NOT EXISTS (SELECT 1 FROM dbo.Decano WHERE usuario = @uPersonaA)
              AND EXISTS (SELECT 1 FROM dbo.Decano d INNER JOIN dbo.Usuario u ON u.id = d.usuario
                          WHERE u.tipoIdIdentificacion = @tipoCE AND u.numeroIdentificacion = 919300001 AND u.correo = N'decano.ce.qa.td093@uco.edu.co'), 1, 0);
    EXEC #td093_expect 'TD093_02_DECANO_MISMO_NUMERO_OTRO_TIPO', @ok;
    PRINT 'TEST_PASS:TD093_02_DECANO_MISMO_NUMERO_OTRO_TIPO';

    -- ---------------------------------------------------------------- TD093_03 documento de A y correo de B -> ADS_004
    SELECT @nUsuarios = COUNT(*) FROM dbo.Usuario;
    SELECT @nDecanos = COUNT(*) FROM dbo.Decano;
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_decano @idDecano = NULL, @numeroIdentificacion = 919300001, @primerNombre = N'Mixto', @segundoNombre = N'',
        @primerApellido = N'Decano', @segundoApellido = N'', @correo = N'persona.b.qa.td093@uco.edu.co', @idFacultad = NULL, @nombreFacultad = NULL,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ADS_004|%')
              AND (SELECT COUNT(*) FROM dbo.Usuario) = @nUsuarios AND (SELECT COUNT(*) FROM dbo.Decano) = @nDecanos, 1, 0);
    EXEC #td093_expect 'TD093_03_DECANO_DOCUMENTO_Y_CORREO_DE_PERSONAS_DISTINTAS', @ok;
    PRINT 'TEST_PASS:TD093_03_DECANO_ADS_004';

    -- ---------------------------------------------------------------- TD093_04 decano inactivo -> DEC_021
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_decano @idDecano = NULL, @numeroIdentificacion = 919300003, @primerNombre = N'Decano', @segundoNombre = N'Td093',
        @primerApellido = N'Inactivo', @segundoApellido = N'Qa', @correo = N'decano.inactivo.qa.td093@uco.edu.co', @idFacultad = NULL, @nombreFacultad = NULL,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=DEC_021|%')
              AND (SELECT estado FROM dbo.Decano WHERE usuario = @uDecInactivo) = 0, 1, 0);
    EXEC #td093_expect 'TD093_04_DECANO_INACTIVO_DEC_021', @ok;
    PRINT 'TEST_PASS:TD093_04_DECANO_INACTIVO_DEC_021';

    -- ---------------------------------------------------------------- TD093_05 coordinador activo repetido -> COO_004
    SELECT @nCoordinadores = COUNT(*) FROM dbo.Coordinador;
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_coordinador @idCoordinador = NULL, @numeroIdentificacion = 919300004, @primerNombre = N'Coord', @segundoNombre = N'Td093',
        @primerApellido = N'Activo', @segundoApellido = N'Qa', @correo = N'coord.activo.qa.td093@uco.edu.co', @idPrograma = NULL, @idFacultad = @facultad,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uDecano, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=COO_004|%')
              AND (SELECT COUNT(*) FROM dbo.Coordinador) = @nCoordinadores, 1, 0);
    EXEC #td093_expect 'TD093_05_COORDINADOR_REPETIDO_COO_004', @ok;
    PRINT 'TEST_PASS:TD093_05_COORDINADOR_REPETIDO_COO_004';

    -- ---------------------------------------------------------------- TD093_06 coordinador inactivo -> COO_005
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_coordinador @idCoordinador = NULL, @numeroIdentificacion = 919300005, @primerNombre = N'Coord', @segundoNombre = N'Td093',
        @primerApellido = N'Inactivo', @segundoApellido = N'Qa', @correo = N'coord.inactivo.qa.td093@uco.edu.co', @idPrograma = NULL, @idFacultad = @facultad,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uDecano, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=COO_005|%')
              AND (SELECT estado FROM dbo.Coordinador WHERE usuario = @uCoordInactivo) = 0, 1, 0);
    EXEC #td093_expect 'TD093_06_COORDINADOR_INACTIVO_COO_005', @ok;
    PRINT 'TEST_PASS:TD093_06_COORDINADOR_INACTIVO_COO_005';

    -- ---------------------------------------------------------------- TD093_07 coordinador con documento de A y correo de B -> ADS_004
    SELECT @nUsuarios = COUNT(*) FROM dbo.Usuario;
    SELECT @nCoordinadores = COUNT(*) FROM dbo.Coordinador;
    DELETE FROM #td093_res;
    INSERT #td093_res EXEC dbo.usp_crear_coordinador @idCoordinador = NULL, @numeroIdentificacion = 919300001, @primerNombre = N'Mixto', @segundoNombre = N'',
        @primerApellido = N'Coord', @segundoApellido = N'', @correo = N'persona.b.qa.td093@uco.edu.co', @idPrograma = NULL, @idFacultad = @facultad,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uDecano, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = IIF(EXISTS (SELECT 1 FROM #td093_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ADS_004|%')
              AND (SELECT COUNT(*) FROM dbo.Usuario) = @nUsuarios AND (SELECT COUNT(*) FROM dbo.Coordinador) = @nCoordinadores, 1, 0);
    EXEC #td093_expect 'TD093_07_COORDINADOR_ADS_004', @ok;
    PRINT 'TEST_PASS:TD093_07_COORDINADOR_ADS_004';

    -- ---------------------------------------------------------------- TD093_08 los indices rechazan duplicados
    SET @n = 0;
    BEGIN TRY
        INSERT dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
        VALUES (NEWID(), @tipoCC, 919300099, N'X', N'X', N'X', N'X', N'PERSONA.A.QA.TD093@uco.edu.co', 1, 1);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 2601 SET @n += 1;
    END CATCH
    BEGIN TRY
        INSERT dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
        VALUES (NEWID(), @tipoCC, 919300001, N'X', N'X', N'X', N'X', N'otro.qa.td093@uco.edu.co', 1, 1);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 2601 SET @n += 1;
    END CATCH
    BEGIN TRY
        INSERT dbo.Decano (id, usuario) VALUES (NEWID(), @uDecInactivo);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 2601 SET @n += 1;
    END CATCH
    BEGIN TRY
        INSERT dbo.Coordinador (id, usuario, facultad) VALUES (NEWID(), @uCoordActivo, @facultad);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 2601 SET @n += 1;
    END CATCH
    SET @ok = IIF(@n = 4 AND XACT_STATE() = 1, 1, 0);
    EXEC #td093_expect 'TD093_08_INDICES_RECHAZAN_DUPLICADOS', @ok;
    PRINT 'TEST_PASS:TD093_08_INDICES_RECHAZAN_DUPLICADOS';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

IF @@TRANCOUNT <> 0 THROW 59652, 'TEST FAILED: TD093 transaccion abierta.', 1;
PRINT 'TEST_PASS:TD093_TRANCOUNT_ZERO';
PRINT 'TEST END: test_td093_unicidad_altas';
GO
