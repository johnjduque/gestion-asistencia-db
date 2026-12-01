USE [gestionasistenciadb];
GO
-- E2E 2026-11-30, paquete G (datos que el Frontend no tenia). Migracion 85.
--   E2EG_01  H-50: las consultas de solo lectura del docente titular sobre un grupo de periodo cerrado (matriz, resumen de sesiones y
--            revisiones de cancelacion) responden, sin ERR_GRUPO_NO_HABILITADO; siguen rechazando al docente ajeno (SEC_002) y al grupo
--            inexistente (ERR_GRUPO_NO_EXISTE); el validador de grupo de la matricula conserva su contrato (ERR_GRUPO_NO_HABILITADO)
--   E2EG_02  H-46: uv_sesion_estado.tieneAsistencia = 1 con asistencia o con toma (aunque sin lecturas) y 0 sin ellas; es la misma regla
--            que usp_cancelar_sesion (docente) y usp_cancelar_sesion_coordinador: con la bandera en 1 la cancelacion se rechaza
--            (SES_012 / SES_016), con 0 se acepta
--   E2EG_03  H-53: mensajes CTA_001..CTA_003 (etiqueta institucional del estado de la cuenta) en el catalogo de usuario y tecnico
-- Todo dentro de una transaccion revertida; @@TRANCOUNT = 0 al terminar.
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_g_datos';
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_b2nm_asignatura_compartida.sql
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    UPDATE dbo.Grupo SET programaResponsable = @progA WHERE id = @grupoG;
    DECLARE @msg NVARCHAR(4000);
    DECLARE @mu NVARCHAR(4000), @mt NVARCHAR(4000), @ok BIT;
    CREATE TABLE #e2eg_m (idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, nombreCompletoEstudiante NVARCHAR(400), documento NVARCHAR(20),
        codigoEstadoEstudiante NVARCHAR(10), totalRegistros INT, idSesion UNIQUEIDENTIFIER, codigoEstado NVARCHAR(20), minutosAsistidos INT, minutosSesion INT);
    CREATE TABLE #e2eg_s (idSesion UNIQUEIDENTIFIER, numero INT, nombre NVARCHAR(200), fechaHoraInicio DATETIME2(7), fechaHoraFin DATETIME2(7),
        procedenciaTemporal NVARCHAR(24), estadoSesion NVARCHAR(20), estadoSolicitud NVARCHAR(50), pendienteAprobacion BIT, totalEstudiantes INT,
        presentes INT, parciales INT, justificadas INT, ausentes INT, sinRegistro INT, sesionesProgramadas INT, sesionesEjecutadas INT,
        sesionesCanceladas INT, sesionesEnCurso INT, idSesionEnCurso UNIQUEIDENTIFIER, idSesionProxima UNIQUEIDENTIFIER, estudiantesActivos INT,
        estudiantesEnRiesgo INT, promedioAsistencia DECIMAL(5,2), umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2));
    CREATE TABLE #e2eg_can (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL,
        estadoResultado BIT NOT NULL, idSesion UNIQUEIDENTIFIER NULL, idGrupo UNIQUEIDENTIFIER NULL, fechaCancelacionUtc DATETIME2(0) NULL, totalEstudiantesActivos INT NULL);

    IF OBJECT_ID(N'dbo.ufn_sesion_tiene_asistencia', N'FN') IS NULL
       OR NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.uv_sesion_estado') AND name = N'tieneAsistencia')
       OR NOT EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_validar_grupo_exista_por_id_interno') AND name = N'@exigirHabilitado')
        THROW 59900, 'TEST FAILED E2EG_00: faltan objetos del paquete G (migracion 85): ufn_sesion_tiene_asistencia, uv_sesion_estado.tieneAsistencia o @exigirHabilitado.', 1;

    -- ------------------------------------------------------------------------------------------------
    -- E2EG_02 (H-46): tieneAsistencia = la regla de la cancelacion
    -- ------------------------------------------------------------------------------------------------
    DECLARE @modoManual UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.ModoTomaAsistencia WHERE usaCodigoQr = 0);
    DECLARE @estAbierta UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.EstadoTomaAsistencia WHERE estaAbierta = 1);
    DECLARE @sLibre UNIQUEIDENTIFIER = NEWID(), @sLibre2 UNIQUEIDENTIFIER = NEWID(), @sAsis UNIQUEIDENTIFIER = NEWID(), @sAsisVigente UNIQUEIDENTIFIER = NEWID();
    DECLARE @sToma UNIQUEIDENTIFIER = NEWID(), @sCoord UNIQUEIDENTIFIER = NEWID(), @sCoordAsis UNIQUEIDENTIFIER = NEWID();
    DECLARE @egA UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstudianteGrupo WHERE grupo = @grupoG AND estudiante = @eA);
    IF @modoManual IS NULL OR @estAbierta IS NULL OR @egA IS NULL
        THROW 59901, 'TEST FAILED E2EG_02: faltan modo/estado de toma o la matricula del fixture.', 1;
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@sLibre,       N'E2EG libre',          9901, N'E2EG01', 1, @grupoG, DATEADD(DAY, 2, SYSUTCDATETIME()),  DATEADD(MINUTE, 2 * 1440 + 120, SYSUTCDATETIME()), N'UTC_V2'),
           (@sLibre2,      N'E2EG libre pasada',   9902, N'E2EG02', 1, @grupoG, DATEADD(DAY, -3, SYSUTCDATETIME()), DATEADD(MINUTE, -3 * 1440 + 120, SYSUTCDATETIME()), N'UTC_V2'),
           (@sAsis,        N'E2EG con asistencia', 9903, N'E2EG03', 1, @grupoG, DATEADD(DAY, -4, SYSUTCDATETIME()), DATEADD(MINUTE, -4 * 1440 + 120, SYSUTCDATETIME()), N'UTC_V2'),
           (@sAsisVigente, N'E2EG en curso',       9904, N'E2EG04', 1, @grupoG, DATEADD(HOUR, -1, SYSUTCDATETIME()), DATEADD(HOUR, 1, SYSUTCDATETIME()), N'UTC_V2'),
           (@sToma,        N'E2EG solo toma',      9905, N'E2EG05', 1, @grupoG, DATEADD(DAY, -5, SYSUTCDATETIME()), DATEADD(MINUTE, -5 * 1440 + 120, SYSUTCDATETIME()), N'UTC_V2'),
           (@sCoord,       N'E2EG coord libre',    9906, N'E2EG06', 1, @grupoG, DATEADD(DAY, 4, SYSUTCDATETIME()),  DATEADD(MINUTE, 4 * 1440 + 120, SYSUTCDATETIME()), NULL),
           (@sCoordAsis,   N'E2EG coord asistencia', 9907, N'E2EG07', 1, @grupoG, DATEADD(DAY, -6, SYSUTCDATETIME()), DATEADD(MINUTE, -6 * 1440 + 120, SYSUTCDATETIME()), NULL);
    INSERT dbo.Asistencia (id, estudianteGrupo, sesion) VALUES (NEWID(), @egA, @sAsis), (NEWID(), @egA, @sAsisVigente), (NEWID(), @egA, @sCoordAsis);
    INSERT dbo.TomaAsistencia (id, sesion, numero, modo, estado, esImplicita, docenteApertura, fechaAperturaUtc, fechaCierreUtc, idCorrelacionApertura)
    VALUES (NEWID(), @sToma, 1, @modoManual, @estAbierta, 0, @docT, CAST(DATEADD(DAY, -5, SYSUTCDATETIME()) AS DATETIME2(0)), NULL, NEWID());

    -- la funcion y la vista
    IF dbo.ufn_sesion_tiene_asistencia(@sLibre) <> 0 OR dbo.ufn_sesion_tiene_asistencia(@sLibre2) <> 0
       OR dbo.ufn_sesion_tiene_asistencia(@sAsis) <> 1 OR dbo.ufn_sesion_tiene_asistencia(@sToma) <> 1
       OR dbo.ufn_sesion_tiene_asistencia(NEWID()) <> 0 OR dbo.ufn_sesion_tiene_asistencia(NULL) <> 0
        THROW 59910, 'TEST FAILED E2EG_02: ufn_sesion_tiene_asistencia debe ser 1 con asistencia o toma y 0 sin ellas (o sesion inexistente / NULL).', 1;
    IF EXISTS (SELECT 1 FROM dbo.uv_sesion_estado WHERE idSesion IN (@sLibre, @sLibre2, @sCoord) AND tieneAsistencia <> 0)
       OR EXISTS (SELECT 1 FROM dbo.uv_sesion_estado WHERE idSesion IN (@sAsis, @sAsisVigente, @sToma, @sCoordAsis) AND tieneAsistencia <> 1)
       OR (SELECT COUNT(*) FROM dbo.uv_sesion_estado WHERE idSesion IN (@sLibre, @sLibre2, @sAsis, @sAsisVigente, @sToma, @sCoord, @sCoordAsis)) <> 7
        THROW 59911, 'TEST FAILED E2EG_02: uv_sesion_estado.tieneAsistencia no coincide con la asistencia/toma registrada.', 1;

    -- la cancelacion del docente usa la misma regla: con bandera 1 se rechaza, con 0 se acepta
    SET @c = NEWID();
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion @idSesion = @sAsis, @motivo = N'Motivo valido de prueba', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]016|%')
        THROW 59912, 'TEST FAILED E2EG_02: cancelar una sesion terminada con asistencia debe responder SES_016.', 1;
    TRUNCATE TABLE #e2eg_can;
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion @idSesion = @sAsisVigente, @motivo = N'Motivo valido de prueba', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]012|%')
        THROW 59913, 'TEST FAILED E2EG_02: cancelar una sesion en curso con asistencia debe responder SES_012.', 1;
    TRUNCATE TABLE #e2eg_can;
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion @idSesion = @sToma, @motivo = N'Motivo valido de prueba', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]016|%')
        THROW 59914, 'TEST FAILED E2EG_02: una toma (sin lecturas) tambien impide cancelar (SES_016).', 1;
    TRUNCATE TABLE #e2eg_can;
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion @idSesion = @sLibre2, @motivo = N'Motivo valido de prueba', @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 1 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]014|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.SesionCancelacion WHERE sesion = @sLibre2)
        THROW 59915, 'TEST FAILED E2EG_02: una sesion pasada sin asistencia ni toma debe poder cancelarse (SES_014).', 1;

    -- la cancelacion del coordinador usa la misma regla (sesiones manuales: procedencia NULL)
    DECLARE @motivoCoord NVARCHAR(50) = (SELECT TOP 1 codigo FROM dbo.uv_motivo_cancelacion_sesion ORDER BY codigo);
    TRUNCATE TABLE #e2eg_can;
    SET @c = NEWID();
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion_coordinador @idSesion = @sCoordAsis, @codigoMotivo = @motivoCoord, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=SES[_]016|%')
       OR EXISTS (SELECT 1 FROM dbo.SesionCancelacion WHERE sesion = @sCoordAsis)
        THROW 59916, 'TEST FAILED E2EG_02: el coordinador no puede cancelar una sesion con asistencia (SES_016).', 1;
    TRUNCATE TABLE #e2eg_can;
    INSERT #e2eg_can EXEC dbo.usp_cancelar_sesion_coordinador @idSesion = @sCoord, @codigoMotivo = @motivoCoord, @observacion = NULL, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_can WHERE estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.SesionCancelacion WHERE sesion = @sCoord)
        THROW 59917, 'TEST FAILED E2EG_02: el coordinador debe poder cancelar una sesion manual sin asistencia.', 1;
    PRINT 'TEST_PASS:E2EG_02_TIENE_ASISTENCIA_REGLA_CANCELACION';

    -- ------------------------------------------------------------------------------------------------
    -- E2EG_01 (H-50): grupo de un periodo cerrado
    -- ------------------------------------------------------------------------------------------------
    DECLARE @uOtro UNIQUEIDENTIFIER = (SELECT TOP 1 d.usuario FROM dbo.Docente d WHERE d.id <> @docT ORDER BY d.id);
    DECLARE @msgNoHab NVARCHAR(4000);
    IF @uOtro IS NULL THROW 59920, 'TEST FAILED E2EG_01: se necesita otro docente en el seed.', 1;
    IF (SELECT grupoEstaHablitado FROM dbo.uv_grupo WHERE id = @grupoG) <> 1
        THROW 59921, 'TEST FAILED E2EG_01: el grupo del fixture debe empezar habilitado.', 1;
    UPDATE dbo.PeriodoAcademico SET fechaInicio = '2020-01-15', fechaFin = '2020-06-15' WHERE id = @periodo;
    IF (SELECT grupoEstaHablitado FROM dbo.uv_grupo WHERE id = @grupoG) <> 0
        THROW 59922, 'TEST FAILED E2EG_01: con el periodo cerrado el grupo debe quedar no habilitado.', 1;

    -- el validador de grupo de la matricula conserva su contrato
    EXEC dbo.usp_validar_grupo_exista_por_id_interno @idGrupo = @grupoG, @idCorrelacion = @c,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR @mt NOT LIKE N'%ERR[_]GRUPO[_]NO[_]HABILITADO%'
        THROW 59923, 'TEST FAILED E2EG_01: el validador por defecto debe seguir exigiendo la ventana de matricula (ERR_GRUPO_NO_HABILITADO).', 1;
    SET @msgNoHab = @mu;
    EXEC dbo.usp_validar_grupo_exista_por_id_interno @idGrupo = @grupoG, @idCorrelacion = @c, @exigirHabilitado = 0,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 1
        THROW 59924, 'TEST FAILED E2EG_01: con @exigirHabilitado = 0 un grupo cerrado existente es valido.', 1;
    EXEC dbo.usp_validar_grupo_exista_por_id_interno @idGrupo = @c, @idCorrelacion = @c, @exigirHabilitado = 0,
        @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
    IF @ok <> 0 OR @mt NOT LIKE N'%ERR[_]GRUPO[_]NO[_]EXISTE%'
        THROW 59925, 'TEST FAILED E2EG_01: un grupo inexistente se rechaza con ERR_GRUPO_NO_EXISTE aunque no se exija la ventana.', 1;

    -- consultas del docente titular sobre el grupo cerrado: responden
    SET @msg = NULL;
    BEGIN TRY
        INSERT #e2eg_m EXEC dbo.usp_consultar_matriz_asistencia_grupo_docente_paginado @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG, @numeroPagina = 1, @tamanoPagina = 10;
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NOT NULL THROW 59926, 'TEST FAILED E2EG_01: la matriz de un grupo cerrado debe responder para el docente titular.', 1;
    IF NOT EXISTS (SELECT 1 FROM #e2eg_m WHERE idEstudianteGrupo = @egA)
        THROW 59927, 'TEST FAILED E2EG_01: la matriz de un grupo cerrado debe listar a sus estudiantes.', 1;
    BEGIN TRY
        INSERT #e2eg_s EXEC dbo.usp_consultar_resumen_sesiones_grupo_docente @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @grupoG;
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NOT NULL THROW 59928, 'TEST FAILED E2EG_01: el resumen de sesiones de un grupo cerrado debe responder para el docente titular.', 1;
    BEGIN TRY
        EXEC dbo.usp_consultar_revisiones_cancelacion_docente_paginado @idUsuario = @uT, @idCorrelacion = @c, @soloPendientes = 1, @idGrupo = @grupoG, @numeroPagina = 1, @tamanoPagina = 50;
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NOT NULL THROW 59929, 'TEST FAILED E2EG_01: las revisiones del docente sobre un grupo cerrado deben responder (lista posiblemente vacia).', 1;

    DROP TABLE #e2eg_m; DROP TABLE #e2eg_s; DROP TABLE #e2eg_can;
    -- los rechazos de ambito se conservan (un rechazo con XACT_ABORT ON deja la transaccion de prueba sin posibilidad de escribir: solo se lee y se revierte)
    SET @msg = NULL;
    BEGIN TRY
        EXEC dbo.usp_consultar_matriz_asistencia_grupo_docente_paginado @idUsuarioEjecutor = @uOtro, @idCorrelacion = @c, @idGrupo = @grupoG, @numeroPagina = 1, @tamanoPagina = 10;
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NULL OR CHARINDEX(N'SEC_002', @msg) = 0
        THROW 59930, 'TEST FAILED E2EG_01: otro docente sobre el grupo cerrado sigue recibiendo SEC_002.', 1;
    SET @msg = NULL;
    BEGIN TRY
        EXEC dbo.usp_consultar_matriz_asistencia_grupo_docente_paginado @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idGrupo = @c, @numeroPagina = 1, @tamanoPagina = 10;
    END TRY
    BEGIN CATCH
        SET @msg = ERROR_MESSAGE();
    END CATCH;
    IF @msg IS NULL OR CHARINDEX(N'ERR_GRUPO_NO_EXISTE', @msg) = 0
        THROW 59931, 'TEST FAILED E2EG_01: un grupo inexistente sigue recibiendo ERR_GRUPO_NO_EXISTE.', 1;
    PRINT 'TEST_PASS:E2EG_01_LECTURAS_DOCENTE_GRUPO_CERRADO';

    -- ------------------------------------------------------------------------------------------------
    -- E2EG_03 (H-53): etiquetas institucionales del estado de la cuenta
    -- ------------------------------------------------------------------------------------------------
    IF (SELECT COUNT(*) FROM dbo.uv_mensaje_usuario WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003')) <> 3
       OR (SELECT COUNT(*) FROM dbo.uv_mensaje_tecnico WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003')) <> 3
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo = 'CTA_001' AND contenido = N'Activa')
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo = 'CTA_002' AND contenido = N'Pendiente de verificación')
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo = 'CTA_003' AND contenido = N'Pendiente de sincronización')
       OR EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003') AND contenido LIKE N'%[_]%')
        THROW 59940, 'TEST FAILED E2EG_03: faltan o difieren los mensajes CTA_001..CTA_003 (etiquetas del estado de la cuenta, sin codigos crudos).', 1;
    PRINT 'TEST_PASS:E2EG_03_ETIQUETAS_ESTADO_CUENTA';

    ROLLBACK TRANSACTION;
    IF @@TRANCOUNT <> 0 THROW 59999, 'TEST FAILED E2EG: transaccion abierta.', 1;
    PRINT 'TEST_PASS:E2EG_TRANCOUNT_ZERO';
    PRINT 'TEST END: test_e2e_g_datos';
END TRY
BEGIN CATCH
    DECLARE @err NVARCHAR(4000) = ERROR_MESSAGE();
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW 59998, @err, 1;
END CATCH
GO
