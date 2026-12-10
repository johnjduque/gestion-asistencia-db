USE [gestionasistenciadb];
GO
-- E2E 2026-11-30, paquete B (sesiones extraordinarias). Migracion 78.
--   E2EB_01  ufn_sesion_inicio_ya_paso: v2 compara con UTC, v1 con la hora local de la zona institucional, NULL si no se puede decidir
--   E2EB_02  H-02: crear una sesion (v1 y v2) con inicio pasado responde SES_029 sin escribir; una futura sigue creando la solicitud (SES_022)
--   E2EB_03  H-21: crear una sesion de mas de SESION/DURACION_MAXIMA_HORAS responde SES_030 (6 h pasa, 6 h y 1 s no); parametro invalido = GEN_001
--   E2EB_04  H-21: reprogramar a mas de la duracion maxima responde SES_030 sin escribir; renombrar una sesion antigua larga sigue valido
--   E2EB_05  H-02: aprobar una solicitud vencida (v1 y v2) responde SES_031 sin escribir ni resolver; una vigente se aprueba; una vencida se puede rechazar
--   E2EB_06  H-22: sesionesProgramadas/Ejecutadas/EnCurso del resumen del docente no cuentan las solicitudes pendientes
--   E2EB_08  reprogramar a un inicio pasado responde SES_029 (v1 y v2); una sesion pasada se puede renombrar, ajustar su fin o mover al futuro
--   E2EB_07  H-23: destinatarios del aviso de reprogramacion (@estaCancelada = 0): estudiantes activos de una sesion aprobada no cancelada; 0 filas si
--            esta pendiente; el valor por defecto conserva el contrato de la cancelacion
-- Todo dentro de una transaccion revertida; @@TRANCOUNT = 0 al terminar.
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_b_sesiones';
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_b2nm_asignatura_compartida.sql
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    UPDATE dbo.Grupo SET programaResponsable = @progA WHERE id = @grupoG;
    -- E2E P2 (V2B-133): las sesiones nuevas deben caer dentro del periodo del grupo; la prueba, duena de la tabla, lo amplia dentro de la transaccion.
    UPDATE dbo.PeriodoAcademico SET fechaFin = DATEADD(DAY, 90, CAST(SYSUTCDATETIME() AS DATE)) WHERE id = @periodo AND fechaFin < DATEADD(DAY, 90, CAST(SYSUTCDATETIME() AS DATE));
    DECLARE @tz SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @ahoraUtc DATETIME2 = SYSUTCDATETIME();
    DECLARE @ahoraLocal DATETIME2 = CAST(@ahoraUtc AT TIME ZONE 'UTC' AT TIME ZONE @tz AS DATETIME2);
    -- 12:00 locales de un dia futuro, en UTC (v2); DEC-072: la sesion empieza y termina el mismo dia local; E2E P2 V2B-133: dentro de la ventana 06:00-22:00 (antes 05:00)
    DECLARE @ancla DATETIME2 = CAST(DATEADD(HOUR, 12, CAST(CAST(DATEADD(DAY, 3, @ahoraUtc) AS DATE) AS DATETIME2)) AT TIME ZONE @tz AT TIME ZONE 'UTC' AS DATETIME2);
    DECLARE @fin DATETIME2;   -- los argumentos de EXEC no admiten expresiones: el fin se calcula antes de cada llamada
    DECLARE @msg029 NVARCHAR(4000) = (SELECT contenido FROM dbo.uv_mensaje_usuario WHERE codigo = 'SES_029');
    CREATE TABLE #e2eb_r (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL, estadoResultado BIT NOT NULL);
    CREATE TABLE #e2eb_apr (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL,
        estadoResultado BIT NOT NULL, idSesion UNIQUEIDENTIFIER NULL, idGrupo UNIQUEIDENTIFIER NULL, fechaHoraInicio DATETIME2 NULL, totalEstudiantesActivos INT NULL);
    CREATE TABLE #e2eb_can (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL,
        estadoResultado BIT NOT NULL, idSesion UNIQUEIDENTIFIER NULL, idGrupo UNIQUEIDENTIFIER NULL, fechaCancelacionUtc DATETIME2(0) NULL, totalEstudiantesActivos INT NULL);

    IF OBJECT_ID(N'dbo.usp_validar_sesion_extraordinaria_interno', N'P') IS NULL OR OBJECT_ID(N'dbo.ufn_sesion_inicio_ya_paso', N'FN') IS NULL
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_parametro WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS' AND valorDefecto = N'6')
       OR EXISTS (SELECT 1 FROM (VALUES ('SES_029'), ('SES_030'), ('SES_031')) m(codigo)
                  WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario u WHERE u.codigo = m.codigo) OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_tecnico t WHERE t.codigo = m.codigo))
        THROW 59801, 'TEST FAILED E2EB_00: faltan objetos, parametro o mensajes del paquete B (migracion 78).', 1;

    -- E2EB_01: la funcion
    IF ISNULL(dbo.ufn_sesion_inicio_ya_paso(DATEADD(MINUTE, -1, @ahoraUtc), N'UTC_V2'), -1) <> 1
       OR ISNULL(dbo.ufn_sesion_inicio_ya_paso(DATEADD(MINUTE, 60, @ahoraUtc), N'UTC_V2'), -1) <> 0
       OR ISNULL(dbo.ufn_sesion_inicio_ya_paso(DATEADD(MINUTE, -60, @ahoraLocal), NULL), -1) <> 1
       OR ISNULL(dbo.ufn_sesion_inicio_ya_paso(DATEADD(MINUTE, 60, @ahoraLocal), NULL), -1) <> 0
       OR dbo.ufn_sesion_inicio_ya_paso(NULL, N'UTC_V2') IS NOT NULL
        THROW 59810, 'TEST FAILED E2EB_01: ufn_sesion_inicio_ya_paso debe comparar v2 con UTC y v1 (procedencia NULL) con la hora local institucional.', 1;
    PRINT 'TEST_PASS:E2EB_01_INICIO_YA_PASO';

    -- E2EB_02: crear en el pasado
    DECLARE @pasado DATETIME2 = DATEADD(DAY, -10, @ancla);
    DECLARE @pasadoLocal DATETIME2 = DATEADD(HOUR, 13, CAST(CAST(DATEADD(DAY, -7, @ahoraLocal) AS DATE) AS DATETIME2));
    DECLARE @sesionesAntes INT = (SELECT COUNT(*) FROM dbo.Sesion WHERE grupo = @grupoG);
    DECLARE @solicitudesAntes INT = (SELECT COUNT(*) FROM dbo.SesionSolicitud);
    SET @fin = DATEADD(HOUR, 2, @pasado);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB pasada v2', @fechaHoraInicio = @pasado, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]029|%' AND mensajeUsuarioResultado = @msg029 AND idCorrelacion = @c)
        THROW 59820, 'TEST FAILED E2EB_02: crear (v2) con inicio pasado debe responder SES_029.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 2, @pasadoLocal);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion @idGrupo = @grupoG, @nombre = N'E2EB pasada v1', @fechaHoraInicio = @pasadoLocal, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]029|%')
        THROW 59821, 'TEST FAILED E2EB_02: crear (v1) con inicio local pasado debe responder SES_029.', 1;
    IF (SELECT COUNT(*) FROM dbo.Sesion WHERE grupo = @grupoG) <> @sesionesAntes OR (SELECT COUNT(*) FROM dbo.SesionSolicitud) <> @solicitudesAntes
        THROW 59822, 'TEST FAILED E2EB_02: el rechazo por fecha pasada no debe dejar sesion ni solicitud.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 2, @ancla);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB futura', @fechaHoraInicio = @ancla, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]022|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.SesionSolicitud ss JOIN dbo.Sesion s ON s.id = ss.sesion WHERE s.nombre = N'E2EB futura')
        THROW 59823, 'TEST FAILED E2EB_02: una sesion futura debe seguir creando la solicitud pendiente (SES_022).', 1;
    PRINT 'TEST_PASS:E2EB_02_CREAR_PASADA_RECHAZADA';

    -- E2EB_03: duracion maxima al crear (6 h por defecto)
    DECLARE @d1 DATETIME2 = DATEADD(DAY, 1, @ancla), @d2 DATETIME2 = DATEADD(DAY, 2, @ancla);
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 7, @d1);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB 7h', @fechaHoraInicio = @d1, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]030|%' AND mensajeUsuarioResultado LIKE N'%6 horas%')
       OR EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'E2EB 7h')
        THROW 59830, 'TEST FAILED E2EB_03: 7 h debe responder SES_030 con el maximo (6 horas) y no escribir.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 6, @d1);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB 6h', @fechaHoraInicio = @d1, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE nombre = N'E2EB 6h')
        THROW 59831, 'TEST FAILED E2EB_03: exactamente 6 h debe aceptarse.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(SECOND, 1, DATEADD(HOUR, 6, @d2));
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB 6h1s', @fechaHoraInicio = @d2, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]030|%')
        THROW 59832, 'TEST FAILED E2EB_03: 6 h y 1 s debe responder SES_030.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'3' WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS';
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 4, @d2);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB 4h', @fechaHoraInicio = @d2, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]030|%' AND mensajeUsuarioResultado LIKE N'%3 horas%')
        THROW 59833, 'TEST FAILED E2EB_03: el maximo debe leerse del parametro SESION/DURACION_MAXIMA_HORAS (3 horas).', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'0' WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS';
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 1, @d2);
    INSERT #e2eb_r EXEC dbo.usp_crear_sesion_v2 @idGrupo = @grupoG, @nombre = N'E2EB sin parametro', @fechaHoraInicio = @d2, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=GEN[_]001|%')
        THROW 59834, 'TEST FAILED E2EB_03: un parametro de duracion invalido debe fallar cerrado (GEN_001).', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'6' WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS';
    PRINT 'TEST_PASS:E2EB_03_CREAR_DURACION_MAXIMA';

    -- E2EB_04: reprogramar
    DECLARE @s6 UNIQUEIDENTIFIER = (SELECT id FROM dbo.Sesion WHERE grupo = @grupoG AND nombre = N'E2EB 6h');
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 8, @d1);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @s6, @nombre = N'E2EB 6h', @fechaHoraInicio = @d1, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]030|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s6 AND fechaHoraFin = DATEADD(HOUR, 6, @d1))
        THROW 59840, 'TEST FAILED E2EB_04: reprogramar a 8 h debe responder SES_030 sin modificar la sesion.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 5, @d1);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @s6, @nombre = N'E2EB 6h', @fechaHoraInicio = @d1, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s6 AND fechaHoraFin = DATEADD(HOUR, 5, @d1))
        THROW 59841, 'TEST FAILED E2EB_04: reprogramar a 5 h debe aceptarse.', 1;
    -- una sesion antigua de 17 h (anterior a la regla) se puede renombrar sin cambiar su horario
    DECLARE @sLarga UNIQUEIDENTIFIER = NEWID();
    DECLARE @iLarga DATETIME2 = DATEADD(DAY, -40, DATEADD(HOUR, 1, CAST(CAST(@ahoraUtc AS DATE) AS DATETIME2)));
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sLarga, N'E2EB larga antigua', 9801, N'E2EB17', 1, @grupoG, @iLarga, DATEADD(HOUR, 17, @iLarga), N'UTC_V2');
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 17, @iLarga);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sLarga, @nombre = N'E2EB larga renombrada', @fechaHoraInicio = @iLarga, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sLarga AND nombre = N'E2EB larga renombrada')
        THROW 59842, 'TEST FAILED E2EB_04: renombrar una sesion antigua larga sin cambiar el horario debe seguir siendo valido.', 1;
    PRINT 'TEST_PASS:E2EB_04_ACTUALIZAR_DURACION_MAXIMA';

    -- E2EB_08 (2026-12-01): reprogramar a un inicio pasado responde SES_029 sin escribir (v2 y v1); una sesion pasada se puede mover a una
    -- fecha futura, renombrar o ajustar solo su fin, pero no llevar a otro inicio pasado
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(HOUR, 2, @pasado);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @s6, @nombre = N'E2EB 6h', @fechaHoraInicio = @pasado, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    SET @fin = DATEADD(HOUR, 2, @pasadoLocal);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion @idSesion = @s6, @nombre = N'E2EB 6h', @fechaHoraInicio = @pasadoLocal, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF (SELECT COUNT(*) FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]029|%' AND mensajeUsuarioResultado = @msg029) <> 2
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s6 AND fechaHoraInicio = @d1 AND fechaHoraFin = DATEADD(HOUR, 5, @d1) AND procedenciaTemporal = N'UTC_V2')
        THROW 59880, 'TEST FAILED E2EB_08: reprogramar (v2 y v1) a un inicio pasado debe responder SES_029 sin modificar la sesion.', 1;
    DECLARE @sPas UNIQUEIDENTIFIER = NEWID();
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sPas, N'E2EB pasada existente', 9808, N'E2EB08', 1, @grupoG, @pasado, DATEADD(HOUR, 2, @pasado), N'UTC_V2');
    TRUNCATE TABLE #e2eb_r;
    DECLARE @otroPasado DATETIME2 = DATEADD(DAY, 1, @pasado);
    SET @fin = DATEADD(HOUR, 2, @otroPasado);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sPas, @nombre = N'E2EB pasada existente', @fechaHoraInicio = @otroPasado, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]029|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sPas AND fechaHoraInicio = @pasado)
        THROW 59881, 'TEST FAILED E2EB_08: mover una sesion pasada a otro inicio pasado debe responder SES_029.', 1;
    TRUNCATE TABLE #e2eb_r;
    SET @fin = DATEADD(MINUTE, 90, @pasado);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sPas, @nombre = N'E2EB pasada ajustada', @fechaHoraInicio = @pasado, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1)
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sPas AND nombre = N'E2EB pasada ajustada' AND fechaHoraFin = DATEADD(MINUTE, 90, @pasado))
        THROW 59882, 'TEST FAILED E2EB_08: renombrar o ajustar solo el fin de una sesion pasada (sin mover su inicio) debe seguir siendo valido.', 1;
    TRUNCATE TABLE #e2eb_r;
    DECLARE @futuro DATETIME2 = DATEADD(DAY, 5, @ancla);
    SET @fin = DATEADD(HOUR, 2, @futuro);
    INSERT #e2eb_r EXEC dbo.usp_actualizar_sesion_v2 @idSesion = @sPas, @nombre = N'E2EB pasada ajustada', @fechaHoraInicio = @futuro, @fechaHoraFin = @fin,
        @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_r WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @sPas AND fechaHoraInicio = @futuro)
        THROW 59883, 'TEST FAILED E2EB_08: mover una sesion pasada a una fecha futura debe aceptarse.', 1;
    PRINT 'TEST_PASS:E2EB_08_REPROGRAMAR_AL_PASADO';

    -- E2EB_05: aprobar solicitudes vencidas
    DECLARE @sVenc2 UNIQUEIDENTIFIER = NEWID(), @sVenc1 UNIQUEIDENTIFIER = NEWID(), @sVige UNIQUEIDENTIFIER = NEWID();
    DECLARE @iVenc2 DATETIME2 = DATEADD(MINUTE, -30, @ahoraUtc), @iVenc1 DATETIME2 = DATEADD(MINUTE, -30, @ahoraLocal), @iVige DATETIME2 = DATEADD(MINUTE, 90, @ahoraUtc);
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sVenc2, N'E2EB vencida v2', 9802, N'E2EB-V2', 1, @grupoG, @iVenc2, DATEADD(HOUR, 2, @iVenc2), N'UTC_V2'),
           (@sVenc1, N'E2EB vencida v1', 9803, N'E2EB-V1', 1, @grupoG, @iVenc1, DATEADD(HOUR, 2, @iVenc1), NULL),
           (@sVige,  N'E2EB vigente',    9804, N'E2EB-VG', 1, @grupoG, @iVige,  DATEADD(HOUR, 2, @iVige),  N'UTC_V2');
    INSERT dbo.SesionSolicitud (sesion, idEstado, usuarioSolicitante, idCorrelacion)
    SELECT s.id, e.id, @uT, @c FROM dbo.EstadoSolicitudSesion e CROSS JOIN (VALUES (@sVenc2), (@sVenc1), (@sVige)) s (id) WHERE e.esFinal = 0;
    DECLARE @msg031 NVARCHAR(4000) = (SELECT contenido FROM dbo.uv_mensaje_usuario WHERE codigo = 'SES_031');
    INSERT #e2eb_apr EXEC dbo.usp_aprobar_solicitud_sesion @idSesion = @sVenc2, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    INSERT #e2eb_apr EXEC dbo.usp_aprobar_solicitud_sesion @idSesion = @sVenc1, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF (SELECT COUNT(*) FROM #e2eb_apr WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]031|%' AND mensajeUsuarioResultado = @msg031
            AND idSesion IS NULL AND fechaHoraInicio IS NULL) <> 2
        THROW 59850, 'TEST FAILED E2EB_05: aprobar una solicitud vencida (v1 o v2) debe responder SES_031 sin sesion ni fecha.', 1;
    IF EXISTS (SELECT 1 FROM dbo.SesionSolicitud ss JOIN dbo.EstadoSolicitudSesion e ON e.id = ss.idEstado WHERE ss.sesion IN (@sVenc2, @sVenc1) AND e.esFinal = 1)
        THROW 59851, 'TEST FAILED E2EB_05: el rechazo por vencida no debe resolver la solicitud.', 1;
    TRUNCATE TABLE #e2eb_apr;

    -- E2EB_06 (antes de aprobar la vigente): los contadores no cuentan las pendientes
    CREATE TABLE #e2eb_res (idSesion UNIQUEIDENTIFIER, numero INT, nombre NVARCHAR(200), fechaHoraInicio DATETIME2, fechaHoraFin DATETIME2, procedenciaTemporal NVARCHAR(24),
        estadoSesion NVARCHAR(20), estadoSolicitud NVARCHAR(50), pendienteAprobacion BIT, totalEstudiantes INT, presentes INT, parciales INT, justificadas INT, ausentes INT, sinRegistro INT,
        sesionesProgramadas INT, sesionesEjecutadas INT, sesionesCanceladas INT, sesionesEnCurso INT, idSesionEnCurso UNIQUEIDENTIFIER, idSesionProxima UNIQUEIDENTIFIER,
        estudiantesActivos INT, estudiantesEnRiesgo INT, promedioAsistencia DECIMAL(5,2), umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2));
    INSERT #e2eb_res EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    DECLARE @filas INT = (SELECT COUNT(*) FROM #e2eb_res WHERE idSesion IS NOT NULL);
    DECLARE @aprobadas INT = (SELECT COUNT(*) FROM #e2eb_res WHERE idSesion IS NOT NULL AND ISNULL(pendienteAprobacion, 0) = 0);
    DECLARE @pendientes INT = @filas - @aprobadas;
    IF @pendientes < 5 OR EXISTS (SELECT 1 FROM #e2eb_res WHERE sesionesProgramadas <> @aprobadas)
        THROW 59860, 'TEST FAILED E2EB_06: sesionesProgramadas debe contar solo las sesiones aprobadas (las pendientes siguen listadas).', 1;
    IF EXISTS (SELECT 1 FROM #e2eb_res WHERE sesionesEjecutadas <> (SELECT COUNT(*) FROM #e2eb_res x WHERE x.estadoSesion = N'EJECUTADA' AND ISNULL(x.pendienteAprobacion, 0) = 0)
               OR sesionesEnCurso <> (SELECT COUNT(*) FROM #e2eb_res x WHERE x.estadoSesion = N'EN_CURSO' AND ISNULL(x.pendienteAprobacion, 0) = 0)
               OR idSesionEnCurso IN (@sVenc2, @sVenc1, @sVige) OR idSesionProxima IN (@s6, @sVige))
        THROW 59861, 'TEST FAILED E2EB_06: ejecutadas, en curso y la sesion en curso/proxima no deben incluir pendientes.', 1;
    PRINT 'TEST_PASS:E2EB_06_CONTADORES_SIN_PENDIENTES';

    -- E2EB_07 (pendiente): sin destinatarios del aviso de reprogramacion
    CREATE TABLE #e2eb_dest (idEstudiante UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, nombreCompleto NVARCHAR(400), correo NVARCHAR(400), nombreAsignatura NVARCHAR(400),
        nombreGrupo NVARCHAR(400), nombreDocente NVARCHAR(400), fechaHoraInicio DATETIME2, fechaHoraFin DATETIME2, motivoCancelacion NVARCHAR(1000));
    INSERT #e2eb_dest EXEC dbo.usp_consultar_destinatarios_sesion_cancelada @idSesion = @sVige, @idCorrelacion = @c, @idUsuarioEjecutor = @uT, @estaCancelada = 0;
    IF EXISTS (SELECT 1 FROM #e2eb_dest)
        THROW 59870, 'TEST FAILED E2EB_07: una solicitud pendiente no recibe aviso de reprogramacion.', 1;

    -- E2EB_05 (cont.): una vigente se aprueba y una vencida se puede rechazar
    INSERT #e2eb_apr EXEC dbo.usp_aprobar_solicitud_sesion @idSesion = @sVige, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_apr WHERE estadoResultado = 1 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]026|%' AND idSesion = @sVige)
        THROW 59852, 'TEST FAILED E2EB_05: una solicitud vigente debe aprobarse (SES_026).', 1;
    DECLARE @motivo NVARCHAR(50) = (SELECT TOP 1 codigo FROM dbo.uv_motivo_cancelacion_sesion WHERE estaActivo = 1 ORDER BY orden);
    INSERT #e2eb_can EXEC dbo.usp_rechazar_solicitud_sesion @idSesion = @sVenc2, @codigoMotivo = @motivo, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #e2eb_can WHERE estadoResultado = 1 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]027|%')
        THROW 59853, 'TEST FAILED E2EB_05: una solicitud vencida debe poder rechazarse (SES_027).', 1;
    PRINT 'TEST_PASS:E2EB_05_APROBAR_VENCIDA';

    -- E2EB_06 (cont.): al aprobar la vigente suma una programada
    TRUNCATE TABLE #e2eb_res;
    INSERT #e2eb_res EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF EXISTS (SELECT 1 FROM #e2eb_res WHERE sesionesProgramadas <> @aprobadas + 1)
        THROW 59862, 'TEST FAILED E2EB_06: al aprobar la solicitud vigente sesionesProgramadas debe subir en uno.', 1;

    -- E2EB_07: aprobada y no cancelada => los 3 estudiantes activos; el valor por defecto (cancelacion) no devuelve filas
    INSERT #e2eb_dest EXEC dbo.usp_consultar_destinatarios_sesion_cancelada @idSesion = @sVige, @idCorrelacion = @c, @idUsuarioEjecutor = @uT, @estaCancelada = 0;
    IF (SELECT COUNT(*) FROM #e2eb_dest WHERE correo IS NOT NULL AND fechaHoraInicio = @iVige AND motivoCancelacion IS NULL AND nombreDocente IS NOT NULL) <> 3
        THROW 59871, 'TEST FAILED E2EB_07: una sesion aprobada no cancelada debe devolver los 3 estudiantes activos con su horario.', 1;
    TRUNCATE TABLE #e2eb_dest;
    INSERT #e2eb_dest EXEC dbo.usp_consultar_destinatarios_sesion_cancelada @idSesion = @sVige, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF EXISTS (SELECT 1 FROM #e2eb_dest)
        THROW 59872, 'TEST FAILED E2EB_07: sin @estaCancelada, una sesion no cancelada no devuelve destinatarios (contrato de la cancelacion).', 1;
    PRINT 'TEST_PASS:E2EB_07_DESTINATARIOS_REPROGRAMACION';

    DROP TABLE #e2eb_r; DROP TABLE #e2eb_apr; DROP TABLE #e2eb_can; DROP TABLE #e2eb_res; DROP TABLE #e2eb_dest;
    ROLLBACK TRANSACTION;
    IF @@TRANCOUNT <> 0 THROW 59899, 'TEST FAILED E2EB: transaccion abierta.', 1;
    PRINT 'TEST_PASS:E2EB_TRANCOUNT_ZERO';
    PRINT 'TEST END: test_e2e_b_sesiones';
END TRY
BEGIN CATCH
    DECLARE @err NVARCHAR(4000) = ERROR_MESSAGE();
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW 59898, @err, 1;
END CATCH
GO
