USE [gestionasistenciadb];
GO
-- E2E paquete P2 (2026-12-10; migraciones 116 a 119): sesiones, tomas, reclamos y revisiones de cancelacion. Todo dentro de una transaccion revertida.
--   E2EP2_01  V2B-112   una toma recien abierta no se cierra para abrir otra (TOM_013); con el parametro en 0 se abre la siguiente
--   E2EP2_02  V2B-134/135  ajustar el horario de una sesion cancelada (SES_038), con tomas o en curso (SES_034) se rechaza; renombrarla sigue valido
--   E2EP2_03  V2B-133/093, F-05/06/07  periodo (SES_035), festivo (SES_036), duracion minima (SES_037) y ventana (HOR_008) al crear y al ajustar
--   E2EP2_04  V2B-187   el ajuste v2 conserva UTC_GENERADOR
--   E2EP2_05  N3        SES_017 no cuenta las sesiones canceladas
--   E2EP2_06  V2B-157/158  el reclamo sobre una sesion cancelada (REV_031), que no inicio (REV_032) o con tomas sin la toma (REV_030) no crea asistencia
--   E2EP2_07  ola 4     sesionesProgramadas del resumen del docente no cuenta las sesiones canceladas por un festivo
--   E2EP2_08  N12       un reclamo de un periodo cerrado responde PER_008
--   E2EP2_TRANCOUNT_ZERO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_p2_sesiones_reclamos';
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_b2nm_asignatura_compartida.sql
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    UPDATE dbo.Grupo SET programaResponsable = @progA WHERE id = @grupoG;
    DECLARE @tz SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @hoyLocal DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATE);
    -- el periodo del fixture vence en una fecha fija: se ajusta para que la prueba no dependa del dia en que corre
    UPDATE dbo.PeriodoAcademico SET fechaInicio = DATEADD(DAY, -60, @hoyLocal), fechaFin = DATEADD(DAY, 30, @hoyLocal) WHERE id = @periodo;
    UPDATE dbo.DiaFestivo SET estaActivo = 0;
    CREATE TABLE #p2_r (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL, estadoResultado BIT NOT NULL);
    CREATE TABLE #p2_a (idCorrelacion UNIQUEIDENTIFIER NULL, mu NVARCHAR(4000) NULL, mt NVARCHAR(4000) NULL, estado BIT NOT NULL,
        idToma UNIQUEIDENTIFIER NULL, numero SMALLINT NULL, codigoModo NVARCHAR(20) NULL, usaCodigoQr BIT NULL, fechaAperturaUtc DATETIME2(0) NULL,
        ventanaCierreUtc DATETIME2(0) NULL, totalTomasSesion INT NULL, horasToma DECIMAL(12,6) NULL,
        idTomaCerradaAnterior UNIQUEIDENTIFIER NULL, numeroTomaCerradaAnterior SMALLINT NULL, totalAusentesMarcadosAnterior INT NULL);
    DECLARE @fin DATETIME2, @ini DATETIME2;   -- los argumentos de EXEC no admiten expresiones
    DECLARE @tipoManual UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoCancelacionSesion WHERE codigo = N'DOCENTE' ORDER BY id);
    DECLARE @tipoFestivo UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoCancelacionSesion WHERE codigo = N'FESTIVO');
    -- hora local HH:MM de un dia futuro (hoy + n) expresada en UTC (procedencia UTC_V2)
    DECLARE @dia3 DATETIME2 = CAST(DATEADD(DAY, 3, @hoyLocal) AS DATETIME2);

    IF OBJECT_ID(N'dbo.ufn_sesion_esta_en_curso', N'FN') IS NULL OR OBJECT_ID(N'dbo.usp_validar_sesion_calendario_interno', N'P') IS NULL
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_parametro WHERE grupo = 'TOMA_ASISTENCIA' AND clave = 'SEGUNDOS_MINIMOS_ENTRE_TOMAS')
       OR EXISTS (SELECT 1 FROM (VALUES ('TOM_013'), ('SES_034'), ('SES_035'), ('SES_036'), ('SES_037'), ('SES_038'), ('REV_030'), ('REV_031'), ('REV_032')) m(codigo)
                  WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario u WHERE u.codigo = m.codigo) OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_tecnico t WHERE t.codigo = m.codigo))
        THROW 59900, 'TEST FAILED E2EP2_00: faltan objetos, parametro o mensajes del paquete P2 (migraciones 116 a 119).', 1;

    -- ------------------------------------------------------------------ E2EP2_01 (V2B-112): doble apertura de toma
    DECLARE @sNow UNIQUEIDENTIFIER = NEWID();
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sNow, N'P2 en curso', 9901, N'P2-NOW', 1, @grupoG, DATEADD(MINUTE, -30, SYSUTCDATETIME()), DATEADD(MINUTE, 90, SYSUTCDATETIME()), N'UTC_V2');
    INSERT #p2_a EXEC dbo.usp_abrir_toma_asistencia @idSesion = @sNow, @codigoModo = N'MANUAL', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_a WHERE estado = 1 AND numero = 1)
        THROW 59901, 'TEST FAILED E2EP2_01: la primera apertura debe abrir la toma 1.', 1;
    TRUNCATE TABLE #p2_a;
    INSERT #p2_a EXEC dbo.usp_abrir_toma_asistencia @idSesion = @sNow, @codigoModo = N'MANUAL', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_a WHERE estado = 0 AND mt LIKE N'DBCODE=TOM[_]013|%')
       OR (SELECT COUNT(*) FROM dbo.TomaAsistencia WHERE sesion = @sNow) <> 1
       OR (SELECT COUNT(*) FROM dbo.TomaAsistencia t INNER JOIN dbo.EstadoTomaAsistencia e ON e.id = t.estado WHERE t.sesion = @sNow AND e.estaAbierta = 1) <> 1
        THROW 59902, 'TEST FAILED E2EP2_01: la segunda apertura inmediata debe responder TOM_013 sin cerrar la primera ni crear otra toma.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'0' WHERE grupo = 'TOMA_ASISTENCIA' AND clave = 'SEGUNDOS_MINIMOS_ENTRE_TOMAS';
    TRUNCATE TABLE #p2_a;
    INSERT #p2_a EXEC dbo.usp_abrir_toma_asistencia @idSesion = @sNow, @codigoModo = N'MANUAL', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_a WHERE estado = 1 AND numero = 2)
       OR (SELECT COUNT(*) FROM dbo.TomaAsistencia t INNER JOIN dbo.EstadoTomaAsistencia e ON e.id = t.estado WHERE t.sesion = @sNow AND e.estaAbierta = 1) <> 1
        THROW 59903, 'TEST FAILED E2EP2_01: con el parametro en 0 la siguiente apertura cierra la anterior y abre la toma 2.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'5' WHERE grupo = 'TOMA_ASISTENCIA' AND clave = 'SEGUNDOS_MINIMOS_ENTRE_TOMAS';
    PRINT 'TEST_PASS:E2EP2_01_DOBLE_APERTURA_TOMA';

    -- ------------------------------------------------------------------ E2EP2_02 (V2B-134/135): ajustar sesiones cancelada, con tomas o en curso
    DECLARE @sCan UNIQUEIDENTIFIER = NEWID(), @sTom UNIQUEIDENTIFIER = NEWID(), @idToma UNIQUEIDENTIFIER;
    DECLARE @i4 DATETIME2 = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 1, @dia3)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    DECLARE @i5 DATETIME2 = DATEADD(DAY, 1, @i4);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sCan, N'P2 cancelada', 9902, N'P2-CAN', 1, @grupoG, @i4, DATEADD(HOUR, 2, @i4), N'UTC_V2'),
           (@sTom, N'P2 con toma', 9903, N'P2-TOM', 1, @grupoG, @i5, DATEADD(HOUR, 2, @i5), N'UTC_V2');
    INSERT dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, idCorrelacion) VALUES (@sCan, @tipoManual, N'P2 cancelada', NULL, @uT, @c);
    EXEC #culm001_b2_crear_toma @idSesion = @sTom, @idToma = @idToma OUTPUT;
    SET @ini = DATEADD(HOUR, 1, @i4); SET @fin = DATEADD(HOUR, 3, @i4);
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sCan, @nombre = N'P2 cancelada', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]038|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sCan AND fechaHoraInicio = @i4)
        THROW 59910, 'TEST FAILED E2EP2_02: ajustar una sesion cancelada debe responder SES_038 sin modificarla.', 1;
    TRUNCATE TABLE #p2_r;
    SET @ini = DATEADD(HOUR, 1, @i5); SET @fin = DATEADD(HOUR, 3, @i5);
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sTom, @nombre = N'P2 con toma', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]034|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sTom AND fechaHoraInicio = @i5)
        THROW 59911, 'TEST FAILED E2EP2_02: ajustar el horario de una sesion con tomas debe responder SES_034 sin modificarla.', 1;
    TRUNCATE TABLE #p2_r;
    SET @ini = @i5; SET @fin = DATEADD(HOUR, 2, @i5);
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sTom, @nombre = N'P2 renombrada', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sTom AND nombre = N'P2 renombrada')
        THROW 59912, 'TEST FAILED E2EP2_02: renombrar una sesion con tomas sin cambiar su horario debe seguir siendo valido.', 1;
    TRUNCATE TABLE #p2_r;
    SET @ini = DATEADD(HOUR, 1, SYSUTCDATETIME()); SET @fin = DATEADD(HOUR, 3, SYSUTCDATETIME());
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sNow, @nombre = N'P2 en curso', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]034|%')
        THROW 59913, 'TEST FAILED E2EP2_02: mover una sesion en curso debe responder SES_034.', 1;
    PRINT 'TEST_PASS:E2EP2_02_AJUSTAR_CANCELADA_CON_TOMAS_EN_CURSO';

    -- ------------------------------------------------------------------ E2EP2_03: periodo, festivo, duracion minima y ventana
    DECLARE @sAj UNIQUEIDENTIFIER = NEWID();
    DECLARE @i6 DATETIME2 = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 3, @dia3)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sAj, N'P2 ajustable', 9904, N'P2-AJ', 1, @grupoG, @i6, DATEADD(HOUR, 2, @i6), N'UTC_V2');
    -- periodo (SES_035): hoy + 40 queda fuera del periodo (vence hoy + 30), al crear y al ajustar
    SET @ini = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 40, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 fuera periodo', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sAj, @nombre = N'P2 ajustable', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF (SELECT COUNT(*) FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]035|%') <> 2
       OR EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'P2 fuera periodo') OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sAj AND fechaHoraInicio = @i6)
        THROW 59920, 'TEST FAILED E2EP2_03: crear o ajustar fuera del periodo del grupo debe responder SES_035 sin escribir.', 1;
    -- festivo (SES_036)
    TRUNCATE TABLE #p2_r;
    DECLARE @fFest DATE = DATEADD(DAY, 6, @hoyLocal);
    INSERT dbo.DiaFestivo (id, fecha, nombre, fuente, estaActivo, fechaCargaUtc, idCorrelacionCarga) VALUES (NEWID(), @fFest, N'Festivo P2', N'PRUEBA', 1, SYSUTCDATETIME(), @c);
    SET @ini = CAST(DATEADD(HOUR, 8, CAST(@fFest AS DATETIME2)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 festivo', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]036|%' AND mensajeUsuarioResultado LIKE N'%Festivo P2%')
       OR EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'P2 festivo')
        THROW 59921, 'TEST FAILED E2EP2_03: crear en un dia festivo debe responder SES_036 con el nombre del festivo.', 1;
    -- duracion minima (SES_037): 30 minutos
    TRUNCATE TABLE #p2_r;
    SET @ini = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 7, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(MINUTE, 30, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 corta', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sAj, @nombre = N'P2 ajustable', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF (SELECT COUNT(*) FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]037|%') <> 2
       OR EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'P2 corta')
        THROW 59922, 'TEST FAILED E2EP2_03: una sesion de 30 minutos (minimo 60) debe responder SES_037 al crear y al ajustar.', 1;
    -- ventana (HOR_008): 05:00-07:00 y 21:00-23:00 locales
    TRUNCATE TABLE #p2_r;
    SET @ini = CAST(DATEADD(HOUR, 5, DATEADD(DAY, 8, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 madrugada', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    SET @ini = CAST(DATEADD(HOUR, 21, DATEADD(DAY, 8, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 noche', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sAj, @nombre = N'P2 ajustable', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF (SELECT COUNT(*) FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=HOR[_]008|%') <> 3
       OR EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre IN (N'P2 madrugada', N'P2 noche'))
        THROW 59923, 'TEST FAILED E2EP2_03: 05:00-07:00 y 21:00-23:00 deben responder HOR_008 (ventana 06:00-22:00) al crear y al ajustar.', 1;
    -- los limites de la ventana se aceptan: 06:00-08:00 y 20:00-22:00
    TRUNCATE TABLE #p2_r;
    SET @ini = CAST(DATEADD(HOUR, 6, DATEADD(DAY, 9, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 limite ini', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    SET @ini = CAST(DATEADD(HOUR, 20, DATEADD(DAY, 9, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2); SET @fin = DATEADD(HOUR, 2, @ini);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 limite fin', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF (SELECT COUNT(*) FROM #p2_r WHERE estadoResultado = 1) <> 2 OR (SELECT COUNT(*) FROM dbo.Sesion WHERE nombre IN (N'P2 limite ini', N'P2 limite fin')) <> 2
        THROW 59924, 'TEST FAILED E2EP2_03: 06:00-08:00 y 20:00-22:00 estan dentro de la ventana y deben aceptarse.', 1;
    PRINT 'TEST_PASS:E2EP2_03_CALENDARIO_PERIODO_FESTIVO_DURACION_VENTANA';

    -- ------------------------------------------------------------------ E2EP2_04 (V2B-187): el ajuste v2 conserva la procedencia UTC_GENERADOR
    DECLARE @sGen UNIQUEIDENTIFIER = NEWID();
    DECLARE @i10 DATETIME2 = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 10, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sGen, N'P2 generada', 8801, N'P2-GEN', 1, @grupoG, @i10, DATEADD(HOUR, 2, @i10), N'UTC_GENERADOR');
    TRUNCATE TABLE #p2_r;
    SET @ini = DATEADD(HOUR, 1, @i10); SET @fin = DATEADD(HOUR, 3, @i10);
    INSERT #p2_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sGen, @nombre = N'P2 generada', @fechaHoraInicio = @ini, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 1)
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sGen AND fechaHoraInicio = @ini AND procedenciaTemporal = N'UTC_GENERADOR')
        THROW 59930, 'TEST FAILED E2EP2_04: ajustar con v2 una sesion UTC_GENERADOR debe mover el horario y conservar la procedencia.', 1;
    PRINT 'TEST_PASS:E2EP2_04_AJUSTE_CONSERVA_PROCEDENCIA';

    -- ------------------------------------------------------------------ E2EP2_05 (N3): SES_017 no cuenta las canceladas
    DECLARE @sBase UNIQUEIDENTIFIER = NEWID();
    DECLARE @i11 DATETIME2 = CAST(DATEADD(HOUR, 10, DATEADD(DAY, 11, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sBase, N'P2 base', 8802, N'P2-BAS', 1, @grupoG, @i11, DATEADD(HOUR, 2, @i11), N'UTC_V2');
    TRUNCATE TABLE #p2_r;
    SET @fin = DATEADD(HOUR, 2, @i11);
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 solapada', @fechaHoraInicio = @i11, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]017|%')
        THROW 59940, 'TEST FAILED E2EP2_05: una sesion que se cruza con otra vigente debe responder SES_017.', 1;
    INSERT dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, idCorrelacion) VALUES (@sBase, @tipoManual, N'P2 base cancelada', NULL, @uT, @c);
    TRUNCATE TABLE #p2_r;
    INSERT #p2_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'P2 solapada', @fechaHoraInicio = @i11, @fechaHoraFin = @fin, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'P2 solapada')
        THROW 59941, 'TEST FAILED E2EP2_05: la sesion cancelada no cuenta para el cruce de horario (SES_017): la nueva debe crearse.', 1;
    PRINT 'TEST_PASS:E2EP2_05_SOLAPE_IGNORA_CANCELADAS';

    -- ------------------------------------------------------------------ E2EP2_06 (V2B-157/158): reclamos sobre sesion cancelada, futura o con tomas
    DECLARE @sRCan UNIQUEIDENTIFIER = NEWID(), @sRFut UNIQUEIDENTIFIER = NEWID(), @sRTom UNIQUEIDENTIFIER = NEWID(), @pas DATETIME2 = DATEADD(DAY, -1, SYSUTCDATETIME());
    DECLARE @iFut DATETIME2 = DATEADD(DAY, 2, SYSUTCDATETIME()), @tomaR UNIQUEIDENTIFIER;
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sRCan, N'P2 reclamo cancelada', 8803, N'P2-RC', 1, @grupoG, DATEADD(HOUR, -2, @pas), @pas, N'UTC_V2'),
           (@sRFut, N'P2 reclamo futura', 8804, N'P2-RF', 1, @grupoG, @iFut, DATEADD(HOUR, 2, @iFut), N'UTC_V2'),
           (@sRTom, N'P2 reclamo con toma', 8805, N'P2-RT', 1, @grupoG, DATEADD(HOUR, -2, @pas), @pas, N'UTC_V2');
    INSERT dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, idCorrelacion) VALUES (@sRCan, @tipoManual, N'P2 reclamo cancelada', NULL, @uT, @c);
    EXEC #culm001_b2_crear_toma @idSesion = @sRTom, @idToma = @tomaR OUTPUT;
    DECLARE @asistAntes INT = (SELECT COUNT(*) FROM dbo.Asistencia a WHERE a.sesion IN (@sRCan, @sRFut, @sRTom));
    TRUNCATE TABLE #p2_r;
    INSERT #p2_r EXEC dbo.usp_radicar_solicitud_revision_asistencia_v2 @idEstudiante = @eA, @idSesion = @sRCan, @categoria = N'CAL', @justificacion = N'P2 sesion cancelada', @idArchivoSoporte = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uEA;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=REV[_]031|%')
        THROW 59950, 'TEST FAILED E2EP2_06: un reclamo sobre una sesion cancelada debe responder REV_031.', 1;
    TRUNCATE TABLE #p2_r;
    INSERT #p2_r EXEC dbo.usp_radicar_solicitud_revision_asistencia_v2 @idEstudiante = @eA, @idSesion = @sRFut, @categoria = N'CAL', @justificacion = N'P2 sesion futura', @idArchivoSoporte = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uEA;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=REV[_]032|%')
        THROW 59951, 'TEST FAILED E2EP2_06: un reclamo sobre una sesion que no ha iniciado debe responder REV_032.', 1;
    TRUNCATE TABLE #p2_r;
    INSERT #p2_r EXEC dbo.usp_radicar_solicitud_revision_asistencia_v2 @idEstudiante = @eA, @idSesion = @sRTom, @categoria = N'CAL', @justificacion = N'P2 sesion con tomas', @idArchivoSoporte = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uEA;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=REV[_]030|%')
        THROW 59952, 'TEST FAILED E2EP2_06: con tomas, el reclamo sin la toma debe responder REV_030.', 1;
    IF (SELECT COUNT(*) FROM dbo.Asistencia a WHERE a.sesion IN (@sRCan, @sRFut, @sRTom)) <> @asistAntes
        THROW 59953, 'TEST FAILED E2EP2_06: un reclamo rechazado no debe crear filas en dbo.Asistencia.', 1;
    PRINT 'TEST_PASS:E2EP2_06_RECLAMO_CANCELADA_FUTURA_CON_TOMAS';

    -- ------------------------------------------------------------------ E2EP2_07: sesionesProgramadas no cuenta las canceladas por festivo
    CREATE TABLE #p2_res (idSesion UNIQUEIDENTIFIER, numero INT, nombre NVARCHAR(200), fechaHoraInicio DATETIME2, fechaHoraFin DATETIME2, procedenciaTemporal NVARCHAR(24),
        estadoSesion NVARCHAR(20), estadoSolicitud NVARCHAR(50), pendienteAprobacion BIT, totalEstudiantes INT, presentes INT, parciales INT, justificadas INT, ausentes INT, sinRegistro INT,
        sesionesProgramadas INT, sesionesEjecutadas INT, sesionesCanceladas INT, sesionesEnCurso INT, idSesionEnCurso UNIQUEIDENTIFIER, idSesionProxima UNIQUEIDENTIFIER,
        estudiantesActivos INT, estudiantesEnRiesgo INT, promedioAsistencia DECIMAL(5,2), umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2));
    INSERT #p2_res EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    DECLARE @prog0 INT = (SELECT TOP 1 sesionesProgramadas FROM #p2_res), @canc0 INT = (SELECT TOP 1 sesionesCanceladas FROM #p2_res);
    DECLARE @sFes UNIQUEIDENTIFIER = NEWID(), @idFes UNIQUEIDENTIFIER = NEWID();
    DECLARE @i12 DATETIME2 = CAST(DATEADD(HOUR, 8, DATEADD(DAY, 12, CAST(@hoyLocal AS DATETIME2))) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sFes, N'P2 festivo cancelada', 8806, N'P2-FES', 1, @grupoG, @i12, DATEADD(HOUR, 2, @i12), N'UTC_GENERADOR');
    INSERT dbo.DiaFestivo (id, fecha, nombre, fuente, estaActivo, fechaCargaUtc, idCorrelacionCarga) VALUES (@idFes, DATEADD(DAY, 12, @hoyLocal), N'Festivo P2 resumen', N'PRUEBA', 1, SYSUTCDATETIME(), @c);
    TRUNCATE TABLE #p2_res;
    INSERT #p2_res EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    DECLARE @prog1 INT = (SELECT TOP 1 sesionesProgramadas FROM #p2_res);
    IF @prog1 <> @prog0 + 1
        THROW 59960, 'TEST FAILED E2EP2_07: fixture, una sesion aprobada nueva suma una programada.', 1;
    INSERT dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, idCorrelacion) VALUES (@sFes, @tipoFestivo, N'Dia festivo', @idFes, NULL, @c);
    TRUNCATE TABLE #p2_res;
    INSERT #p2_res EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF (SELECT TOP 1 sesionesProgramadas FROM #p2_res) <> @prog0 OR (SELECT TOP 1 sesionesCanceladas FROM #p2_res) <> @canc0 + 1
        THROW 59961, 'TEST FAILED E2EP2_07: una sesion cancelada por festivo no cuenta como programada (sigue contando como cancelada).', 1;
    PRINT 'TEST_PASS:E2EP2_07_PROGRAMADAS_SIN_FESTIVOS';

    -- ------------------------------------------------------------------ E2EP2_08 (N12): periodo cerrado, el reclamo responde PER_008 (no un rechazo de acceso)
    DECLARE @sPer UNIQUEIDENTIFIER = NEWID();
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sPer, N'P2 periodo cerrado', 8807, N'P2-PC', 1, @grupoG, DATEADD(HOUR, -26, SYSUTCDATETIME()), DATEADD(HOUR, -24, SYSUTCDATETIME()), N'UTC_V2');
    UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = SYSUTCDATETIME() WHERE id = @periodo;
    TRUNCATE TABLE #p2_r;
    INSERT #p2_r EXEC dbo.usp_radicar_solicitud_revision_asistencia_v2 @idEstudiante = @eA, @idSesion = @sPer, @categoria = N'CAL', @justificacion = N'P2 periodo cerrado', @idArchivoSoporte = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uEA;
    IF NOT EXISTS (SELECT 1 FROM #p2_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PER[_]008|%')
        THROW 59970, 'TEST FAILED E2EP2_08: un reclamo de un periodo cerrado debe responder PER_008.', 1;
    PRINT 'TEST_PASS:E2EP2_08_RECLAMO_PERIODO_CERRADO';

    DROP TABLE #p2_r; DROP TABLE #p2_a; DROP TABLE #p2_res;
    ROLLBACK TRANSACTION;
    IF @@TRANCOUNT <> 0 THROW 59999, 'TEST FAILED E2EP2: transaccion abierta.', 1;
    PRINT 'TEST_PASS:E2EP2_TRANCOUNT_ZERO';
    PRINT 'TEST END: test_e2e_p2_sesiones_reclamos';
END TRY
BEGIN CATCH
    DECLARE @err NVARCHAR(4000) = ERROR_MESSAGE();
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW 59998, @err, 1;
END CATCH
GO
