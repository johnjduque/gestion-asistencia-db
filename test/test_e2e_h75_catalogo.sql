USE [gestionasistenciadb];
GO
-- E2E 2026-11-30, H-75 (nombres del catalogo sin pulir). Migracion 86.
--   E2EH75_01  dbo.Componente (BAS, ESP, INS, ELE) y dbo.Area (ISW) tienen los nombres con tilde y mayuscula inicial que muestra el Frontend
--   E2EH75_02  usp_resolver_area_componente_asignatura_interno resuelve el componente por codigo o por nombre sin distinguir mayusculas ni
--              tildes: especificas / ESPECIFICAS / Especificas / Específicas / ESP -> el mismo id (y lo mismo con los otros tres)
--   E2EH75_03  idem para el area: Ingenieria de Software / Ingeniería de Software / ISW -> C1D2E3F4-0000-0000-0000-000000000001
--   E2EH75_04  un nombre inexistente sigue rechazado con GEN_001 (area y componente), sin id de salida
-- Solo lectura sobre el catalogo; @@TRANCOUNT = 0 al terminar.
SET NOCOUNT ON;
PRINT 'TEST START: test_e2e_h75_catalogo';
BEGIN TRY
    DECLARE @idBas UNIQUEIDENTIFIER = '63A26358-4651-4A3B-8B94-9481DDA60EC6';
    DECLARE @idIns UNIQUEIDENTIFIER = '412B5540-4CA2-4746-9476-E1DEC7B42BDB';
    DECLARE @idEsp UNIQUEIDENTIFIER = '04ED2BC1-2C56-4116-855F-E2789125FBD2';
    DECLARE @idEle UNIQUEIDENTIFIER = '9A0EFAA3-9840-4FE3-BC04-048FD0E83C4E';
    DECLARE @idIsw UNIQUEIDENTIFIER = 'C1D2E3F4-0000-0000-0000-000000000001';
    DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @mu NVARCHAR(4000), @mt NVARCHAR(4000), @ok BIT;
    DECLARE @idArea UNIQUEIDENTIFIER, @idComp UNIQUEIDENTIFIER, @msg NVARCHAR(400);

    -- E2EH75_01: nombres pulidos (comparacion binaria: la tilde y la mayuscula deben estar en el dato)
    IF NOT EXISTS (SELECT 1 FROM dbo.Componente WHERE id = @idBas AND codigo = N'BAS' AND nombre COLLATE Latin1_General_BIN2 = N'Básicas')
       OR NOT EXISTS (SELECT 1 FROM dbo.Componente WHERE id = @idEsp AND codigo = N'ESP' AND nombre COLLATE Latin1_General_BIN2 = N'Específicas')
       OR NOT EXISTS (SELECT 1 FROM dbo.Componente WHERE id = @idIns AND codigo = N'INS' AND nombre COLLATE Latin1_General_BIN2 = N'Institucionales')
       OR NOT EXISTS (SELECT 1 FROM dbo.Componente WHERE id = @idEle AND codigo = N'ELE' AND nombre COLLATE Latin1_General_BIN2 = N'Electivas')
       OR NOT EXISTS (SELECT 1 FROM dbo.Area WHERE id = @idIsw AND codigo = N'ISW' AND nombre COLLATE Latin1_General_BIN2 = N'Ingeniería de Software')
        THROW 59950, 'TEST FAILED E2EH75_01: los nombres de Componente/Area no estan pulidos (Basicas, Especificas, Institucionales, Electivas, Ingenieria de Software con tilde y mayuscula).', 1;
    PRINT 'TEST_PASS:E2EH75_01_NOMBRES_PULIDOS';

    -- E2EH75_02: componente por codigo o nombre, sin distinguir mayusculas ni tildes
    DECLARE @comp TABLE (n INT IDENTITY(1,1), valor NVARCHAR(100), esperado UNIQUEIDENTIFIER);
    INSERT @comp (valor, esperado) VALUES
        (N'especificas', @idEsp), (N'ESPECIFICAS', @idEsp), (N'Especificas', @idEsp), (N'Específicas', @idEsp), (N' ESPECÍFICAS ', @idEsp), (N'ESP', @idEsp), (N'esp', @idEsp),
        (N'basicas', @idBas), (N'Básicas', @idBas), (N'BAS', @idBas),
        (N'institucionales', @idIns), (N'Institucionales', @idIns), (N'INS', @idIns),
        (N'electivas', @idEle), (N'Electivas', @idEle), (N'ELE', @idEle);
    DECLARE @n INT = 1, @total INT = (SELECT COUNT(*) FROM @comp), @valor NVARCHAR(100), @esperado UNIQUEIDENTIFIER;
    WHILE @n <= @total
    BEGIN
        SELECT @valor = valor, @esperado = esperado FROM @comp WHERE n = @n;
        SELECT @idArea = NULL, @idComp = NULL, @mu = N'', @mt = N'', @ok = 1;
        EXEC dbo.usp_resolver_area_componente_asignatura_interno @area = NULL, @componente = @valor, @obligatorios = 0,
             @idCorrelacion = @corr, @idArea = @idArea OUTPUT, @idComponente = @idComp OUTPUT,
             @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
        IF @ok <> 1 OR @idComp IS NULL OR @idComp <> @esperado
        BEGIN
            SET @msg = N'TEST FAILED E2EH75_02: no resolvio el componente con el valor [' + @valor + N'].';
            THROW 59951, @msg, 1;
        END
        SET @n += 1;
    END
    PRINT 'TEST_PASS:E2EH75_02_COMPONENTE_SIN_TILDES';

    -- E2EH75_03: area por codigo o nombre, con y sin tildes
    DECLARE @areas TABLE (n INT IDENTITY(1,1), valor NVARCHAR(100));
    INSERT @areas (valor) VALUES (N'Ingenieria de Software'), (N'INGENIERIA DE SOFTWARE'), (N'Ingeniería de Software'), (N' ingeniería de software '), (N'ISW'), (N'isw');
    SELECT @n = 1, @total = COUNT(*) FROM @areas;
    WHILE @n <= @total
    BEGIN
        SELECT @valor = valor FROM @areas WHERE n = @n;
        SELECT @idArea = NULL, @idComp = NULL, @mu = N'', @mt = N'', @ok = 1;
        EXEC dbo.usp_resolver_area_componente_asignatura_interno @area = @valor, @componente = NULL, @obligatorios = 0,
             @idCorrelacion = @corr, @idArea = @idArea OUTPUT, @idComponente = @idComp OUTPUT,
             @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
        IF @ok <> 1 OR @idArea IS NULL OR @idArea <> @idIsw
        BEGIN
            SET @msg = N'TEST FAILED E2EH75_03: no resolvio el area con el valor [' + @valor + N'].';
            THROW 59952, @msg, 1;
        END
        SET @n += 1;
    END
    PRINT 'TEST_PASS:E2EH75_03_AREA_SIN_TILDES';

    -- E2EH75_04: un nombre inexistente (aunque se parezca) sigue rechazado con GEN_001
    SELECT @idArea = NULL, @idComp = NULL, @mu = N'', @mt = N'', @ok = 1;
    EXEC dbo.usp_resolver_area_componente_asignatura_interno @area = N'Ingeniería Civil', @componente = N'ESP', @obligatorios = 1,
         @idCorrelacion = @corr, @idArea = @idArea OUTPUT, @idComponente = @idComp OUTPUT,
         @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR @idArea IS NOT NULL OR @idComp IS NOT NULL OR @mt NOT LIKE N'%GEN_001%'
        THROW 59953, 'TEST FAILED E2EH75_04: un area inexistente no fue rechazada con GEN_001.', 1;
    SELECT @idArea = NULL, @idComp = NULL, @mu = N'', @mt = N'', @ok = 1;
    EXEC dbo.usp_resolver_area_componente_asignatura_interno @area = N'ISW', @componente = N'Específicas y mas', @obligatorios = 1,
         @idCorrelacion = @corr, @idArea = @idArea OUTPUT, @idComponente = @idComp OUTPUT,
         @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR @idArea IS NOT NULL OR @idComp IS NOT NULL OR @mt NOT LIKE N'%GEN_001%'
        THROW 59954, 'TEST FAILED E2EH75_04: un componente inexistente no fue rechazado con GEN_001.', 1;
    SELECT @idArea = NULL, @idComp = NULL, @mu = N'', @mt = N'', @ok = 1;
    EXEC dbo.usp_resolver_area_componente_asignatura_interno @area = NULL, @componente = NULL, @obligatorios = 1,
         @idCorrelacion = @corr, @idArea = @idArea OUTPUT, @idComponente = @idComp OUTPUT,
         @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR @mt NOT LIKE N'%GEN_001%'
        THROW 59955, 'TEST FAILED E2EH75_04: area y componente obligatorios vacios no fueron rechazados con GEN_001.', 1;
    PRINT 'TEST_PASS:E2EH75_04_INEXISTENTE_RECHAZADO';

    IF @@TRANCOUNT <> 0 THROW 59999, 'TEST FAILED E2EH75: transaccion abierta.', 1;
    PRINT 'TEST_PASS:E2EH75_TRANCOUNT_ZERO';
    PRINT 'TEST END: test_e2e_h75_catalogo';
END TRY
BEGIN CATCH
    DECLARE @err NVARCHAR(4000) = ERROR_MESSAGE();
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW 59998, @err, 1;
END CATCH
GO
