USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- E2E H-47 (migracion 91): el plazo del reclamo son N = ASISTENCIA/DIAS_LIMITE_JUSTIFICACION dias naturales desde el dia (local) de la
-- sesion, hasta el FINAL del dia N (23:59:59.9999999 en la zona TIEMPO/ZONA_HORARIA_SQLSERVER). Se guarda y compara en UTC.
-- Antes el limite era la medianoche del dia N + 1 (exclusivo) y "Faltas por reclamar" y el aviso de falta mostraban el dia N + 1 (6 con N = 5).
-- Ejemplo (N = 5, Bogota): sesion el lunes 2027-02-01 => vence el sabado 2027-02-06 23:59:59.9999999 local = 2027-02-07 04:59:59.9999999 UTC.
--   E2EH47_01_FN_FIN_DEL_QUINTO_DIA       sesion de la manana del dia D: limite exacto; se acepta D+5 23:00 y se rechaza D+6 00:01 (hora local)
--   E2EH47_02_SESION_NOCTURNA_DIA_LOCAL   sesion de 20:00 local (01:00 UTC del dia siguiente): el dia D es el local, no el UTC
--   E2EH47_03_PARAMETROS_DIAS_Y_ZONA      el numero de dias y la zona salen de los parametros (sin valores a mano)
--   E2EH47_04_SP_BORDE_QUINTO_DIA         usp_validar_plazo_justificacion_interno con el reloj real: D = hoy-N se admite, D = hoy-N-1 vence (REV_020)
--   E2EH47_05_SESION_REPROGRAMADA         la sesion reprogramada cuenta desde su fecha vigente
--   E2EH47_06_VISTA_MUESTRA_N_DIAS        la fecha limite que ve el estudiante es la fecha de la sesion + N (no N + 1) y coincide con la funcion
--   E2EH47_TRANCOUNT_ZERO
-- Todo dentro de una transaccion revertida: no deja datos ni cambia parametros.
-- ============================================================================
PRINT 'TEST START: test_e2e_h47_plazo_reclamo';
IF OBJECT_ID('tempdb..#h47_expect') IS NOT NULL DROP PROCEDURE #h47_expect;
GO
CREATE PROCEDURE #h47_expect @label VARCHAR(100), @ok BIT
AS
BEGIN
    IF @ok IS NULL OR @ok <> 1
    BEGIN
        DECLARE @mensaje NVARCHAR(400) = CONCAT('TEST FAILED: E2EH47_', @label);
        THROW 52370, @mensaje, 1;
    END
END;
GO

DECLARE @tz NVARCHAR(128) = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
DECLARE @nSemilla INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'DIAS_LIMITE_JUSTIFICACION');
DECLARE @codInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
DECLARE @group UNIQUEIDENTIFIER, @student UNIQUEIDENTIFIER;

SELECT TOP 1 @group = eg.idGrupo, @student = eg.idEstudiante
FROM dbo.uv_estudiante_grupo eg
WHERE eg.codigoEstadoEstudiante = @codInscrita
ORDER BY eg.idGrupo, eg.idEstudiante;

IF @group IS NULL OR @student IS NULL OR @tz IS NULL OR @tz = N'' OR @nSemilla IS NULL OR @nSemilla < 0
    THROW 52371, 'TEST FAILED: E2EH47 fixture o parametros faltantes (semilla local).', 1;

DECLARE @limite DATETIME2(7), @limite2 DATETIME2(7), @esperado DATETIME2(7), @ok BIT, @n INT;
DECLARE @sesion UNIQUEIDENTIFIER, @num INT, @fin DATETIME2(7), @hoyLocal DATE, @fechaSesion DATE, @ultimoDia NVARCHAR(10);
DECLARE @descU NVARCHAR(4000), @descT NVARCHAR(4000), @descE BIT, @limiteSp DATETIME2(7);
DECLARE @vigente BIT, @limiteVista DATETIME2(7);

BEGIN TRANSACTION;
BEGIN TRY
    -- ---------------------------------------------------------------- 01 funcion: fin del quinto dia, con fechas fijas
    -- Sesion del lunes 2027-02-01, 09:00 local (fin a las 10:00 local). Limite = fin del dia local D + N, en UTC.
    SET @fin = CAST(CAST('2027-02-01T10:00:00' AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    SET @limite = dbo.ufn_calcular_fecha_limite_justificacion(@fin);
    SET @esperado = CAST(CAST(DATEADD(NANOSECOND, -100, CAST(DATEADD(DAY, @nSemilla + 1, CAST('2027-02-01' AS DATE)) AS DATETIME2(7))) AS DATETIME2(7))
                         AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    SET @ok = IIF(@limite = @esperado
                  -- la fecha local del limite es la del sabado: fecha de la sesion + N, no + N + 1
                  AND CAST(@limite AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATE) = DATEADD(DAY, @nSemilla, CAST('2027-02-01' AS DATE))
                  AND CAST(@limite AT TIME ZONE 'UTC' AT TIME ZONE @tz AS TIME(7)) = CAST('23:59:59.9999999' AS TIME(7))
                  -- ejemplo del producto (N = 5, Bogota): vence el sabado 2027-02-06 23:59:59.9999999 local = 2027-02-07 04:59:59.9999999 UTC
                  AND (@nSemilla <> 5 OR @tz <> N'SA Pacific Standard Time' OR @limite = '2027-02-07T04:59:59.9999999'), 1, 0);
    EXEC #h47_expect '01_FN_FIN_DEL_QUINTO_DIA', @ok;
    -- Se acepta el dia D + N a las 23:00 locales y se rechaza el dia D + N + 1 a las 00:01 locales (criterio de admision: instante <= limite)
    SET @ok = IIF(CAST(DATEADD(HOUR, 23, CAST(DATEADD(DAY, @nSemilla, CAST('2027-02-01' AS DATE)) AS DATETIME2(7))) AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' <= @limite
                  AND CAST(DATEADD(MINUTE, 1, CAST(DATEADD(DAY, @nSemilla + 1, CAST('2027-02-01' AS DATE)) AS DATETIME2(7))) AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' > @limite
                  -- el instante siguiente al limite es exactamente 00:00:00 local del dia D + N + 1
                  AND DATEADD(NANOSECOND, 100, @limite) = CAST(CAST(DATEADD(DAY, @nSemilla + 1, CAST('2027-02-01' AS DATE)) AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7)), 1, 0);
    EXEC #h47_expect '01_FN_ACEPTA_D5_2300_RECHAZA_D6_0001', @ok;
    PRINT 'TEST_PASS:E2EH47_01_FN_FIN_DEL_QUINTO_DIA';

    -- ---------------------------------------------------------------- 02 sesion nocturna: el dia D es el dia local, no el dia UTC
    -- 20:00 local = 01:00 UTC del dia siguiente; la sesion termina a las 21:30 local (02:30 UTC del 2027-02-02). Mismo dia local D = 2027-02-01.
    SET @fin = CAST(CAST('2027-02-01T21:30:00' AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    SET @limite2 = dbo.ufn_calcular_fecha_limite_justificacion(@fin);
    SET @ok = IIF(@limite2 = @limite
                  AND (@tz <> N'SA Pacific Standard Time' OR CAST(@fin AS DATE) = CAST('2027-02-02' AS DATE)), 1, 0);
    EXEC #h47_expect '02_SESION_NOCTURNA_DIA_LOCAL', @ok;
    PRINT 'TEST_PASS:E2EH47_02_SESION_NOCTURNA_DIA_LOCAL';

    -- ---------------------------------------------------------------- 03 el numero de dias y la zona salen de los parametros
    UPDATE dbo.CatalogoParametro SET valor = N'2' WHERE grupo = 'ASISTENCIA' AND clave = 'DIAS_LIMITE_JUSTIFICACION';
    SET @fin = CAST(CAST('2027-02-01T10:00:00' AS DATETIME2(7)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    SET @limite2 = dbo.ufn_calcular_fecha_limite_justificacion(@fin);
    SET @ok = IIF(CAST(@limite2 AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATETIME2(7)) = '2027-02-03T23:59:59.9999999'
                  AND (@tz <> N'SA Pacific Standard Time' OR @limite2 = '2027-02-04T04:59:59.9999999'), 1, 0);
    EXEC #h47_expect '03_PARAMETROS_DIAS', @ok;
    UPDATE dbo.CatalogoParametro SET valor = CAST(@nSemilla AS NVARCHAR(20)) WHERE grupo = 'ASISTENCIA' AND clave = 'DIAS_LIMITE_JUSTIFICACION';
    UPDATE dbo.CatalogoParametro SET valor = N'UTC' WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER';
    SET @limite2 = dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T10:00:00');
    SET @ok = IIF(@limite2 = DATEADD(NANOSECOND, -100, CAST(DATEADD(DAY, @nSemilla + 1, CAST('2027-02-01' AS DATE)) AS DATETIME2(7))), 1, 0);
    EXEC #h47_expect '03_PARAMETROS_ZONA', @ok;
    UPDATE dbo.CatalogoParametro SET valor = @tz WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER';
    PRINT 'TEST_PASS:E2EH47_03_PARAMETROS_DIAS_Y_ZONA';

    -- ---------------------------------------------------------------- 04 SP real con el reloj real: D = hoy - N se admite; D = hoy - N - 1 vence
    SET @hoyLocal = CAST((SYSUTCDATETIME() AT TIME ZONE 'UTC') AT TIME ZONE @tz AS DATE);
    SET @num = 1 + (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @group);
    -- sesion del dia hoy-N (00:30 a 01:30 local: el dia se decide por la fecha local, la hora no importa)
    SET @sesion = NEWID();
    SET @fin = CAST(DATEADD(MINUTE, 90, CAST(DATEADD(DAY, -@nSemilla, @hoyLocal) AS DATETIME2(7))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin)
    VALUES (@sesion, N'QA H47 dia N', @num, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @group, DATEADD(HOUR, -1, @fin), @fin);
    SELECT @descU = N'', @descT = N'', @descE = 1, @limiteSp = NULL;
    EXEC dbo.usp_validar_plazo_justificacion_interno @idSesion = @sesion, @idCorrelacion = NULL, @fechaLimiteUtc = @limiteSp OUTPUT,
        @mensajeUsuarioResultado = @descU OUTPUT, @mensajeTecnicoResultado = @descT OUTPUT, @estadoResultado = @descE OUTPUT;
    SET @ok = IIF(@descE = 1
                  AND CAST(@limiteSp AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATETIME2(7)) = CAST(DATEADD(NANOSECOND, -100, CAST(DATEADD(DAY, 1, @hoyLocal) AS DATETIME2(7))) AS DATETIME2(7))
                  AND SYSUTCDATETIME() <= @limiteSp, 1, 0);
    EXEC #h47_expect '04_SP_DIA_N_SE_ADMITE', @ok;
    -- sesion del dia hoy-N-1: el plazo termino anoche a las 23:59:59.9999999 (ultimo dia admitido = ayer)
    SET @sesion = NEWID();
    SET @fin = CAST(DATEADD(MINUTE, 90, CAST(DATEADD(DAY, -(@nSemilla + 1), @hoyLocal) AS DATETIME2(7))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin)
    VALUES (@sesion, N'QA H47 dia N+1', @num + 1, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @group, DATEADD(HOUR, -1, @fin), @fin);
    SELECT @descU = N'', @descT = N'', @descE = 1, @limiteSp = NULL;
    EXEC dbo.usp_validar_plazo_justificacion_interno @idSesion = @sesion, @idCorrelacion = NULL, @fechaLimiteUtc = @limiteSp OUTPUT,
        @mensajeUsuarioResultado = @descU OUTPUT, @mensajeTecnicoResultado = @descT OUTPUT, @estadoResultado = @descE OUTPUT;
    SET @ultimoDia = CONVERT(NVARCHAR(10), DATEADD(DAY, -1, @hoyLocal), 23);
    SET @ok = IIF(@descE = 0
                  AND SYSUTCDATETIME() > @limiteSp
                  AND @descT LIKE N'DBCODE=REV[_]020|%'
                  AND @descU = CONCAT(N'El plazo para justificar esta inasistencia venció el ', @ultimoDia, N'.'), 1, 0);
    EXEC #h47_expect '04_SP_DIA_N_MAS_1_VENCE', @ok;
    PRINT 'TEST_PASS:E2EH47_04_SP_BORDE_QUINTO_DIA';

    -- ---------------------------------------------------------------- 05 sesion reprogramada: cuenta desde su fecha vigente
    SET @sesion = NEWID();
    SET @fin = CAST(DATEADD(MINUTE, 90, CAST(DATEADD(DAY, -20, @hoyLocal) AS DATETIME2(7))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin)
    VALUES (@sesion, N'QA H47 reprogramada', @num + 2, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @group, DATEADD(HOUR, -1, @fin), @fin);
    SELECT @descU = N'', @descT = N'', @descE = 1, @limiteSp = NULL;
    EXEC dbo.usp_validar_plazo_justificacion_interno @idSesion = @sesion, @idCorrelacion = NULL, @fechaLimiteUtc = @limiteSp OUTPUT,
        @mensajeUsuarioResultado = @descU OUTPUT, @mensajeTecnicoResultado = @descT OUTPUT, @estadoResultado = @descE OUTPUT;
    SET @ok = IIF(@descE = 0 AND @descT LIKE N'DBCODE=REV[_]020|%', 1, 0);
    EXEC #h47_expect '05_REPROGRAMADA_ANTES_VENCIDA', @ok;
    -- se reprograma al dia hoy-2: el plazo se cuenta desde la fecha vigente
    SET @fin = CAST(DATEADD(MINUTE, 90, CAST(DATEADD(DAY, -2, @hoyLocal) AS DATETIME2(7))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2(7));
    UPDATE dbo.Sesion SET procedenciaTemporal = N'UTC_V2', fechaHoraInicio = DATEADD(HOUR, -1, @fin), fechaHoraFin = @fin WHERE id = @sesion;
    SELECT @descU = N'', @descT = N'', @descE = 1, @limiteSp = NULL;
    EXEC dbo.usp_validar_plazo_justificacion_interno @idSesion = @sesion, @idCorrelacion = NULL, @fechaLimiteUtc = @limiteSp OUTPUT,
        @mensajeUsuarioResultado = @descU OUTPUT, @mensajeTecnicoResultado = @descT OUTPUT, @estadoResultado = @descE OUTPUT;
    SET @ok = IIF(@descE = 1
                  AND CAST(@limiteSp AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATE) = DATEADD(DAY, @nSemilla - 2, @hoyLocal), 1, 0);
    EXEC #h47_expect '05_REPROGRAMADA_DESPUES_VIGENTE', @ok;
    PRINT 'TEST_PASS:E2EH47_05_SESION_REPROGRAMADA';

    -- ---------------------------------------------------------------- 06 lo que ve el estudiante: fecha de la sesion + N dias (no N + 1)
    SELECT @fechaSesion = CAST((fechaHoraFin AT TIME ZONE 'UTC') AT TIME ZONE @tz AS DATE),
           @limiteVista = fechaLimiteJustificacionUtc, @vigente = plazoJustificacionVigente
    FROM dbo.uv_sesion_estudiante_reclamo WHERE idSesion = @sesion AND idEstudiante = @student;
    SET @ok = IIF(@limiteVista IS NOT NULL
                  AND DATEDIFF(DAY, @fechaSesion, CAST(@limiteVista AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATE)) = @nSemilla
                  AND @limiteVista = dbo.ufn_calcular_fecha_limite_justificacion((SELECT fechaHoraFin FROM dbo.Sesion WHERE id = @sesion))
                  AND @vigente = 1, 1, 0);
    EXEC #h47_expect '06_VISTA_MUESTRA_N_DIAS', @ok;
    PRINT 'TEST_PASS:E2EH47_06_VISTA_MUESTRA_N_DIAS';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    DECLARE @fallo NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' (linea ', ERROR_LINE(), N')');
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW 52372, @fallo, 1;
END CATCH
GO

IF @@TRANCOUNT = 0
    AND EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND valor <> N'UTC')
    AND NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre LIKE N'QA H47 %')
    PRINT 'TEST_PASS:E2EH47_TRANCOUNT_ZERO';
ELSE
    THROW 52373, 'TEST FAILED: E2EH47_TRANCOUNT_ZERO (transaccion abierta, parametro alterado o sesiones de prueba sin revertir).', 1;
GO
DROP PROCEDURE #h47_expect;
GO
