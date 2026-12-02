USE [gestionasistenciadb];
GO
-- E2E 2026-11-30, Medias de la BD (migracion 87). Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EM_H31_01  usp_registrar_o_actualizar_plan_estudio rechaza con PLA_007 un INP que no es YYYY ni YYYYP, con el anio fuera de
--                [PLAN_ESTUDIO/INP_ANIO_MINIMO, anio actual + INP_ANIOS_FUTURO] o con un periodo fuera de 1..INP_PERIODO_MAXIMO; no escribe
--   E2EM_H31_02  acepta un anio (YYYY), un anio con periodo (YYYYP) y los extremos del rango; persiste el plan
--   E2EM_H31_03  con un parametro INP_* invalido (no entero) responde GEN_001 y no escribe (fail-closed)
--   E2EM_H30_01  usp_buscar_estudiantes_institucion_paginado (lista del administrador) devuelve correoConfirmado al final,
--                reflejando Usuario.correoConfirmado (0 = correo sin verificar)
--   E2EM_TRANCOUNT_ZERO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_medias_plan_inp';

DECLARE @prog1 UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_programa ORDER BY id);
DECLARE @coord1 UNIQUEIDENTIFIER = (
    SELECT TOP 1 ci.idUsuario FROM dbo.uv_programa p JOIN dbo.uv_coordinador_identidad ci ON ci.id = p.idCoordinador
    WHERE p.id = @prog1 AND ci.estaActivoUsuario = 1);
IF @prog1 IS NULL OR @coord1 IS NULL
    THROW 59960, 'TEST FAILED: E2EM fixtures de programa/coordinador ausentes.', 1;

CREATE TABLE #r (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);
CREATE TABLE #adm (idEstudiante UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion INT, nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
    estaActivoUsuario BIT, facultades NVARCHAR(MAX), programas NVARCHAR(MAX), totalGrupos INT, totalRegistros INT,
    primerNombre NVARCHAR(100), segundoNombre NVARCHAR(100), primerApellido NVARCHAR(100), segundoApellido NVARCHAR(100), tipoIdentificacion NVARCHAR(20),
    correoConfirmado BIT);

BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @corr UNIQUEIDENTIFIER, @expU NVARCHAR(4000), @expT NVARCHAR(4000), @msg NVARCHAR(400);
    DECLARE @anioMin INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_ANIO_MINIMO');
    DECLARE @aniosFuturo INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_ANIOS_FUTURO');
    DECLARE @periodoMax INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_PERIODO_MAXIMO');
    IF ISNULL(@anioMin, 0) <= 0 OR ISNULL(@aniosFuturo, 0) <= 0 OR ISNULL(@periodoMax, 0) <= 0
        THROW 59961, 'TEST FAILED: E2EM_H31 faltan los parametros PLAN_ESTUDIO/INP_ANIO_MINIMO, INP_ANIOS_FUTURO o INP_PERIODO_MAXIMO (migracion 87 sin aplicar).', 1;
    DECLARE @anioMax INT = YEAR(SYSUTCDATETIME()) + @aniosFuturo;
    DECLARE @anioMinTxt NVARCHAR(10) = CONVERT(NVARCHAR(10), @anioMin), @anioMaxTxt NVARCHAR(10) = CONVERT(NVARCHAR(10), @anioMax);
    DECLARE @conteoPlanes INT = (SELECT COUNT(*) FROM dbo.PlanEstudio);
    DECLARE @plan UNIQUEIDENTIFIER;

    -- ===== E2EM_H31_01: rechazos con PLA_007, sin escribir =====
    DECLARE @malos TABLE (n INT IDENTITY(1,1), inp INT);
    INSERT @malos (inp) VALUES (1800), (999), (18001), (@anioMax + 1), ((@anioMax + 1) * 10 + 1), ((@anioMin) * 10), ((@anioMin) * 10 + @periodoMax + 1),
        ((@anioMin - 1) * 10 + 1), (123456), (1000000);
    DECLARE @i INT = 1, @total INT = (SELECT COUNT(*) FROM @malos), @inp INT;
    WHILE @i <= @total
    BEGIN
        SELECT @inp = inp FROM @malos WHERE n = @i;
        SET @plan = NEWID(); SET @corr = NEWID();
        TRUNCATE TABLE #r;
        INSERT #r EXEC dbo.usp_registrar_o_actualizar_plan_estudio
            @idPlanEstudio = @plan, @idPrograma = @prog1, @inp = @inp, @idCorrelacion = @corr, @idUsuarioEjecutor = @coord1;
        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PLA_007', @p_param1 = @anioMinTxt, @p_param2 = @anioMaxTxt,
            @mensajeUsuarioResultado = @expU OUTPUT, @mensajeTecnicoResultado = @expT OUTPUT;
        IF NOT EXISTS (SELECT 1 FROM #r WHERE estadoResultado = 0 AND idCorrelacion = @corr AND mensajeUsuarioResultado = @expU
            AND mensajeTecnicoResultado = CONCAT(@expT, ' Correlacion: ', @corr))
           OR EXISTS (SELECT 1 FROM dbo.PlanEstudio WHERE id = @plan)
        BEGIN
            SET @msg = CONCAT(N'TEST FAILED: E2EM_H31_01 el INP ', @inp, N' debe rechazarse con PLA_007 sin escribir.');
            THROW 59962, @msg, 1;
        END
        SET @i += 1;
    END
    IF (SELECT COUNT(*) FROM dbo.PlanEstudio) <> @conteoPlanes
        THROW 59963, 'TEST FAILED: E2EM_H31_01 un rechazo escribio planes.', 1;
    PRINT 'TEST_PASS:E2EM_H31_01_INP_FUERA_DE_RANGO_RECHAZADO';

    -- ===== E2EM_H31_02: aceptados =====
    DECLARE @buenos TABLE (n INT IDENTITY(1,1), inp INT);
    DECLARE @y INT = (SELECT TOP 1 v FROM (VALUES (1991), (1992), (1993), (1994), (1995), (1996), (1997), (1998)) t(v)
                      WHERE v >= @anioMin AND NOT EXISTS (SELECT 1 FROM dbo.PlanEstudio WHERE programa = @prog1 AND inp IN (v, v * 10 + 1, v * 10 + @periodoMax)) ORDER BY v);
    IF @y IS NULL THROW 59964, 'TEST FAILED: E2EM_H31_02 no hay un anio libre para el fixture.', 1;
    INSERT @buenos (inp) VALUES (@y), (@y * 10 + 1), (@y * 10 + @periodoMax), (@anioMax), (@anioMax * 10 + 1);
    DELETE b FROM @buenos b WHERE EXISTS (SELECT 1 FROM dbo.PlanEstudio WHERE programa = @prog1 AND inp = b.inp);
    SET @i = 1; SET @total = (SELECT COUNT(*) FROM @buenos);
    WHILE @i <= @total
    BEGIN
        SELECT @inp = inp FROM @buenos WHERE n = @i;
        SET @plan = NEWID(); SET @corr = NEWID();
        TRUNCATE TABLE #r;
        INSERT #r EXEC dbo.usp_registrar_o_actualizar_plan_estudio
            @idPlanEstudio = @plan, @idPrograma = @prog1, @inp = @inp, @idCorrelacion = @corr, @idUsuarioEjecutor = @coord1;
        IF NOT EXISTS (SELECT 1 FROM #r WHERE estadoResultado = 1 AND idCorrelacion = @corr)
           OR NOT EXISTS (SELECT 1 FROM dbo.PlanEstudio WHERE id = @plan AND programa = @prog1 AND inp = @inp AND estado = 1)
        BEGIN
            SET @msg = CONCAT(N'TEST FAILED: E2EM_H31_02 el INP ', @inp, N' debe aceptarse y persistirse.');
            THROW 59965, @msg, 1;
        END
        SET @i += 1;
    END
    IF @total < 3 THROW 59966, 'TEST FAILED: E2EM_H31_02 se probaron menos de 3 valores validos.', 1;
    PRINT 'TEST_PASS:E2EM_H31_02_INP_VALIDO_ACEPTADO';

    -- ===== E2EM_H31_03: parametro invalido => GEN_001, sin escribir =====
    UPDATE dbo.CatalogoParametro SET valor = N'no-numerico' WHERE grupo = 'PLAN_ESTUDIO' AND clave = 'INP_ANIO_MINIMO';
    SET @plan = NEWID(); SET @corr = NEWID();
    TRUNCATE TABLE #r;
    INSERT #r EXEC dbo.usp_registrar_o_actualizar_plan_estudio
        @idPlanEstudio = @plan, @idPrograma = @prog1, @inp = @anioMax, @idCorrelacion = @corr, @idUsuarioEjecutor = @coord1;
    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_001', @p_param1 = N'PLAN_ESTUDIO/INP_*',
        @mensajeUsuarioResultado = @expU OUTPUT, @mensajeTecnicoResultado = @expT OUTPUT;
    IF NOT EXISTS (SELECT 1 FROM #r WHERE estadoResultado = 0 AND mensajeUsuarioResultado = @expU)
       OR EXISTS (SELECT 1 FROM dbo.PlanEstudio WHERE id = @plan)
        THROW 59967, 'TEST FAILED: E2EM_H31_03 con un parametro INP_* invalido debe responder GEN_001 sin escribir.', 1;
    UPDATE dbo.CatalogoParametro SET valor = CONVERT(NVARCHAR(10), @anioMin) WHERE grupo = 'PLAN_ESTUDIO' AND clave = 'INP_ANIO_MINIMO';
    PRINT 'TEST_PASS:E2EM_H31_03_PARAMETRO_INVALIDO_FAIL_CLOSED';

    -- ===== E2EM_H30_01: correoConfirmado en la lista de estudiantes del administrador =====
    DECLARE @uAdm UNIQUEIDENTIFIER = (SELECT TOP 1 a.idUsuario FROM dbo.uv_administrador a WHERE a.idUsuario IN (SELECT idUsuario FROM dbo.uv_usuario WHERE estaActivoUsuario = 1) ORDER BY a.idUsuario);
    DECLARE @idUsr UNIQUEIDENTIFIER, @doc INT, @idEst UNIQUEIDENTIFIER;
    IF @uAdm IS NULL THROW 59968, 'TEST FAILED: E2EM_H30_01 no hay un administrador activo para el fixture.', 1;
    SET @corr = NEWID();
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 1;
    SELECT TOP 1 @idEst = idEstudiante, @idUsr = idUsuario, @doc = numeroIdentificacion FROM #adm;
    IF @idEst IS NULL THROW 59969, 'TEST FAILED: E2EM_H30_01 el administrador no ve ningun estudiante para el fixture.', 1;

    DECLARE @estado INT = 0;
    WHILE @estado <= 1
    BEGIN
        UPDATE dbo.Usuario SET correoConfirmado = @estado WHERE id = @idUsr;
        TRUNCATE TABLE #adm;
        SET @corr = NEWID();
        INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 20,
            @busqueda = @doc;
        IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @idEst AND correoConfirmado = @estado)
            THROW 59970, 'TEST FAILED: E2EM_H30_01 la lista del administrador no refleja correoConfirmado.', 1;
        SET @estado += 1;
    END
    PRINT 'TEST_PASS:E2EM_H30_01_CORREO_CONFIRMADO_EN_LISTA_ADMIN';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @err NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' (linea ', ERROR_LINE(), N')');
    PRINT @err;
    THROW;
END CATCH
DROP TABLE #r; DROP TABLE #adm;
IF @@TRANCOUNT <> 0 THROW 59971, 'TEST FAILED: E2EM_TRANCOUNT transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EM_TRANCOUNT_ZERO';
GO
