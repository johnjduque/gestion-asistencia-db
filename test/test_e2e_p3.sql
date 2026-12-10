USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
-- E2E P3 (paquete alcance del coordinador y tiempo real). Una transaccion revertida por grupo de pruebas.
PRINT 'TEST START: test_e2e_p3';
GO
-- V2B-106 / Ola 3 F-07: el coordinador de un programa que comparte la asignatura pero NO es el responsable del grupo no tiene ambito
-- (ni de sesiones ni del canal realtime); el responsable y el decano de la facultad si.
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    IF OBJECT_ID(N'tempdb..#p3a') IS NOT NULL DROP TABLE #p3a;
    CREATE TABLE #p3a (esDocenteTitular BIT, esEstudianteActivo BIT, esAmbitoLectura BIT);
    UPDATE dbo.Grupo SET programaResponsable = @progA WHERE id = @grupoG;

    DELETE FROM #p3a; INSERT INTO #p3a EXEC dbo.usp_consultar_audiencias_realtime_grupo @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF NOT EXISTS (SELECT 1 FROM #p3a WHERE esAmbitoLectura = 1) THROW 58501, 'TEST FAILED: P3-01 el coordinador responsable tiene ambito.', 1;
    DELETE FROM #p3a; INSERT INTO #p3a EXEC dbo.usp_consultar_audiencias_realtime_grupo @idUsuarioEjecutor = @uCB, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF NOT EXISTS (SELECT 1 FROM #p3a WHERE esAmbitoLectura = 0) THROW 58502, 'TEST FAILED: P3-01 el coordinador de otro programa de la asignatura compartida NO tiene ambito.', 1;
    DELETE FROM #p3a; INSERT INTO #p3a EXEC dbo.usp_consultar_audiencias_realtime_grupo @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF NOT EXISTS (SELECT 1 FROM #p3a WHERE esAmbitoLectura = 1) THROW 58503, 'TEST FAILED: P3-01 el decano conserva el ambito.', 1;
    -- el responsable pasa a B: ahora el coordinador B entra y el A no
    UPDATE dbo.Grupo SET programaResponsable = @progB WHERE id = @grupoG;
    DELETE FROM #p3a; INSERT INTO #p3a EXEC dbo.usp_consultar_audiencias_realtime_grupo @idUsuarioEjecutor = @uCB, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF NOT EXISTS (SELECT 1 FROM #p3a WHERE esAmbitoLectura = 1) THROW 58504, 'TEST FAILED: P3-01 cambia el responsable: B entra.', 1;
    DELETE FROM #p3a; INSERT INTO #p3a EXEC dbo.usp_consultar_audiencias_realtime_grupo @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idGrupo = @grupoG;
    IF NOT EXISTS (SELECT 1 FROM #p3a WHERE esAmbitoLectura = 0) THROW 58505, 'TEST FAILED: P3-01 cambia el responsable: A sale.', 1;
    PRINT 'TEST_PASS:E2EP3_01_AMBITO_COORDINADOR_RESPONSABLE';

    -- Ola 3 F-08: retiro de un estudiante que no pertenece a ningun programa del grupo: el estudiante y el docente se avisan igual
    IF OBJECT_ID(N'tempdb..#p3d') IS NOT NULL DROP TABLE #p3d;
    CREATE TABLE #p3d (rolDestinatario VARCHAR(20), idUsuario UNIQUEIDENTIFIER, nombreCompleto NVARCHAR(400), correo NVARCHAR(320), idGrupo UNIQUEIDENTIFIER,
                       codigoGrupo NVARCHAR(50), nombreGrupo NVARCHAR(200), nombreAsignatura NVARCHAR(200));
    INSERT INTO #p3d EXEC dbo.usp_consultar_destinatarios_retiro_estudiante_grupo @idGrupo = @grupoG, @idEstudiante = @e0, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p3d WHERE rolDestinatario = 'ESTUDIANTE' AND idUsuario = @uE0) THROW 58506, 'TEST FAILED: P3-02 el estudiante sin programa comun recibe el aviso de retiro.', 1;
    IF NOT EXISTS (SELECT 1 FROM #p3d WHERE rolDestinatario = 'DOCENTE' AND idUsuario = @uT) THROW 58507, 'TEST FAILED: P3-02 el docente titular recibe el aviso de retiro.', 1;
    IF EXISTS (SELECT 1 FROM #p3d WHERE rolDestinatario = 'COORDINADOR') THROW 58508, 'TEST FAILED: P3-02 sin programa comun no hay coordinador destinatario.', 1;
    DELETE FROM #p3d;
    INSERT INTO #p3d EXEC dbo.usp_consultar_destinatarios_retiro_estudiante_grupo @idGrupo = @grupoG, @idEstudiante = @eA, @idCorrelacion = @c, @idUsuarioEjecutor = @uT;
    IF NOT EXISTS (SELECT 1 FROM #p3d WHERE rolDestinatario = 'COORDINADOR' AND idUsuario = @uCA) THROW 58509, 'TEST FAILED: P3-02 con programa comun el coordinador de ese programa sigue siendo destinatario.', 1;
    PRINT 'TEST_PASS:E2EP3_02_RETIRO_DESTINATARIOS_SIN_PROGRAMA';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 58519, @msg, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58518, 'TEST FAILED: P3 ambito dejo una transaccion abierta.', 1;
GO

-- N8 (Ola 5): los indicadores de un periodo cerrado (matriculas en F) salen de sus datos y no quedan en 0.
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    IF OBJECT_ID(N'tempdb..#p3k') IS NOT NULL DROP TABLE #p3k;
    CREATE TABLE #p3k (idPrograma UNIQUEIDENTIFIER, nombrePrograma NVARCHAR(50), idPeriodoAcademico UNIQUEIDENTIFIER, nombrePeriodoAcademico NVARCHAR(50),
        totalEstudiantes INT, estudiantesRegulares INT, estudiantesRiesgo INT, estudiantesPerdida INT, tasaPermanencia DECIMAL(5,2),
        sesionesProgramadas INT, sesionesVencidas INT, sesionesEjecutadas INT, sesionesVencidasSinRegistro INT, sesionesSinProcedenciaTemporal INT,
        porcentajeCumplimiento DECIMAL(5,2), porcentajeProgresoCalendario DECIMAL(5,2), umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2), totalDocentes INT, gruposActivos INT, cupoTotal INT, matriculadosActivos INT, tasaAforo DECIMAL(7,2), estudiantesRegistrados INT);
    DECLARE @perP3 UNIQUEIDENTIFIER = (SELECT periodoAcademico FROM dbo.Grupo WHERE id = @grupoG);
    DECLARE @estFP3 UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstadoEstudianteGrupo WHERE codigo = N'F');
    DELETE FROM #p3k; INSERT INTO #p3k EXEC dbo.usp_consultar_kpis_coordinador @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idPeriodoAcademico = @perP3;
    DECLARE @totAntes INT = (SELECT totalEstudiantes FROM #p3k);
    IF @totAntes IS NULL OR @totAntes = 0 THROW 58510, 'TEST FAILED: P3-03 el fixture debe tener estudiantes activos antes del cierre.', 1;
    UPDATE dbo.EstudianteGrupo SET estado = @estFP3 WHERE grupo = @grupoG;
    DELETE FROM #p3k; INSERT INTO #p3k EXEC dbo.usp_consultar_kpis_coordinador @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idPeriodoAcademico = @perP3;
    IF NOT EXISTS (SELECT 1 FROM #p3k WHERE totalEstudiantes = @totAntes) THROW 58511, 'TEST FAILED: P3-03 con las matriculas finalizadas los estudiantes del periodo siguen contando.', 1;
    PRINT 'TEST_PASS:E2EP3_03_INDICADORES_PERIODO_CERRADO';

    -- Ola 2 F-08 / V2B-073: guion y apostrofo en nombres; sin separadores colgados
    IF dbo.ufn_validar_texto(N'Mar' + NCHAR(237) + N'a-Jos' + NCHAR(233)) <> 1 OR dbo.ufn_validar_texto(N'O''Neil') <> 1 OR dbo.ufn_validar_texto(N'O' + NCHAR(8217) + N'Neil') <> 1
        THROW 58512, 'TEST FAILED: P3-04 nombres con guion o apostrofo validos.', 1;
    IF dbo.ufn_validar_texto(N'-Ana') <> 0 OR dbo.ufn_validar_texto(N'Ana-') <> 0 OR dbo.ufn_validar_texto(N'Ana--Luz') <> 0 OR dbo.ufn_validar_texto(N'Ana - Luz') <> 0
       OR dbo.ufn_validar_texto(N'Ana$') <> 0 OR dbo.ufn_validar_texto(N'  ') <> 0
        THROW 58513, 'TEST FAILED: P3-04 separadores colgados o caracteres invalidos rechazados.', 1;
    PRINT 'TEST_PASS:E2EP3_04_NOMBRES_GUION_APOSTROFO';

    -- Decision 3A: parametro propio del aviso de cierre y dias con tilde
    IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA' AND clave = 'AVISO_CIERRE_MINUTOS' AND valorDefecto = N'0')
        THROW 58514, 'TEST FAILED: P3-05 falta ASISTENCIA/AVISO_CIERRE_MINUTOS.', 1;
    IF EXISTS (SELECT 1 FROM sys.sql_modules m WHERE m.object_id IN (OBJECT_ID(N'dbo.usp_consultar_sesiones_pendientes_aviso_falta'), OBJECT_ID(N'dbo.usp_consultar_sesiones_pendientes_aviso_sin_toma'))
               AND (m.definition NOT LIKE N'%AVISO_CIERRE_MINUTOS%' OR m.definition LIKE N'%''MARGEN_RETARDO_MINUTOS''%'))
        THROW 58515, 'TEST FAILED: P3-05 los avisos leen AVISO_CIERRE_MINUTOS y no MARGEN_RETARDO_MINUTOS.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.Dia WHERE codigo = 'MI' AND nombre = N'Mi' + NCHAR(233) + N'rcoles' COLLATE Latin1_General_100_CS_AS)
        THROW 58516, 'TEST FAILED: P3-05 el dia MI se llama Miercoles con tilde.', 1;
    PRINT 'TEST_PASS:E2EP3_05_AVISO_CIERRE_Y_DIAS_CON_TILDE';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg2 NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 58529, @msg2, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58528, 'TEST FAILED: P3 indicadores dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EP3_TRANCOUNT_ZERO';
GO

-- Ola 2 F-23, V2B-229, Ola 1 F5 y Ola 5 N9: cierreEjecutado en periodos, busqueda por documento y correo, indicadores de facultades y metricas del decano.
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    DECLARE @perP3b UNIQUEIDENTIFIER = (SELECT periodoAcademico FROM dbo.Grupo WHERE id = @grupoG);

    -- F-23: cierreEjecutado sigue a PeriodoAcademico.fechaCierreUtc (el estado por fechas no cambia)
    UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = NULL WHERE id = @perP3b;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_periodo_academico WHERE id = @perP3b AND cierreEjecutado = 0) THROW 58530, 'TEST FAILED: P3-06 sin cierre masivo, cierreEjecutado = 0.', 1;
    DECLARE @estadoAntes NVARCHAR(20) = (SELECT estado FROM dbo.uv_periodo_academico WHERE id = @perP3b);
    UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = SYSUTCDATETIME() WHERE id = @perP3b;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_periodo_academico WHERE id = @perP3b AND cierreEjecutado = 1 AND estado = @estadoAntes) THROW 58531, 'TEST FAILED: P3-06 con el cierre masivo ejecutado, cierreEjecutado = 1 y el estado no cambia.', 1;
    UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = NULL WHERE id = @perP3b;
    PRINT 'TEST_PASS:E2EP3_06_PERIODO_CIERRE_EJECUTADO';

    -- V2B-229: el censo del coordinador busca por nombre, correo y documento, siempre dentro de su ambito
    IF OBJECT_ID(N'tempdb..#p3e') IS NOT NULL DROP TABLE #p3e;
    CREATE TABLE #p3e (id UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, tipoIdentificacionId UNIQUEIDENTIFIER, numeroIdentificacion INT, primerApellido NVARCHAR(100),
        segundoApellido NVARCHAR(100), primerNombre NVARCHAR(100), segundoNombre NVARCHAR(100), nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
        estaActivoUsuario BIT, totalRegistros INT, idPrograma UNIQUEIDENTIFIER, nombrePrograma NVARCHAR(200), semestreActual INT);
    INSERT INTO #p3e EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @busqueda = N'1950000003';
    IF NOT EXISTS (SELECT 1 FROM #p3e WHERE id = @eA) OR EXISTS (SELECT 1 FROM #p3e WHERE id <> @eA) THROW 58532, 'TEST FAILED: P3-07 busqueda por documento.', 1;
    DELETE FROM #p3e; INSERT INTO #p3e EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @busqueda = N'b2nm.esta@FIXTURE';
    IF NOT EXISTS (SELECT 1 FROM #p3e WHERE id = @eA) OR EXISTS (SELECT 1 FROM #p3e WHERE id <> @eA) THROW 58533, 'TEST FAILED: P3-07 busqueda por correo.', 1;
    DELETE FROM #p3e; INSERT INTO #p3e EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @busqueda = N'  esta ';
    IF NOT EXISTS (SELECT 1 FROM #p3e WHERE id = @eA) THROW 58534, 'TEST FAILED: P3-07 busqueda por nombre.', 1;
    DELETE FROM #p3e; INSERT INTO #p3e EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @busqueda = N'1950000004';
    IF EXISTS (SELECT 1 FROM #p3e) THROW 58535, 'TEST FAILED: P3-07 un estudiante de otro programa no aparece aunque coincida el documento.', 1;
    DELETE FROM #p3e; INSERT INTO #p3e EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @busqueda = N'%';
    IF EXISTS (SELECT 1 FROM #p3e) THROW 58536, 'TEST FAILED: P3-07 el comodin % se trata como texto literal.', 1;
    PRINT 'TEST_PASS:E2EP3_07_CENSO_BUSQUEDA_DOCUMENTO_CORREO';

    -- F5: indicadores de facultades (una fila, solo administrador)
    IF OBJECT_ID(N'tempdb..#p3f') IS NOT NULL DROP TABLE #p3f;
    CREATE TABLE #p3f (total INT, activas INT, inactivas INT, conDecano INT);
    INSERT INTO #p3f EXEC dbo.usp_consultar_indicadores_facultades @idUsuario = @uAdm, @idCorrelacion = @c;
    IF (SELECT COUNT(*) FROM #p3f) <> 1
       OR NOT EXISTS (SELECT 1 FROM #p3f WHERE total = (SELECT COUNT(*) FROM dbo.uv_facultad)
                                          AND activas = (SELECT COUNT(*) FROM dbo.uv_facultad WHERE estaActivaFacultad = 1)
                                          AND inactivas = (SELECT COUNT(*) FROM dbo.uv_facultad WHERE estaActivaFacultad = 0)
                                          AND conDecano = (SELECT COUNT(*) FROM dbo.uv_facultad WHERE idDecano IS NOT NULL)
                                          AND activas + inactivas = total)
        THROW 58537, 'TEST FAILED: P3-08 indicadores de facultades iguales a las cuentas de uv_facultad.', 1;
    DECLARE @rechazoF BIT = 0;
    BEGIN TRY
        DELETE FROM #p3f; INSERT INTO #p3f EXEC dbo.usp_consultar_indicadores_facultades @idUsuario = @uCA, @idCorrelacion = @c;
    END TRY
    BEGIN CATCH
        SET @rechazoF = 1;
    END CATCH
    IF @rechazoF = 0 OR EXISTS (SELECT 1 FROM #p3f) THROW 58538, 'TEST FAILED: P3-08 un coordinador no puede consultar los indicadores de facultades.', 1;
    PRINT 'TEST_PASS:E2EP3_08_INDICADORES_FACULTADES';

    -- N9: el decano cuenta a quien tiene matricula activa aunque no tenga vinculo al programa (igual que el aforo)
    IF OBJECT_ID(N'tempdb..#p3n') IS NOT NULL DROP TABLE #p3n;
    CREATE TABLE #p3n (idFacultad UNIQUEIDENTIFIER, nombreFacultad NVARCHAR(400), idPeriodoAcademico UNIQUEIDENTIFIER, nombrePeriodoAcademico NVARCHAR(50), totalProgramas INT,
        totalEstudiantes INT, estudiantesRegulares INT, estudiantesRiesgo INT, estudiantesPerdida INT, tasaRetencion DECIMAL(5,2), sesionesEjecutadas INT, faltasSinJustaCausa INT,
        porcentajeAusentismo DECIMAL(5,2), porcentajeAsistencia DECIMAL(5,2), gruposActivos INT, cupoTotal INT, matriculadosActivos INT, tasaAforo DECIMAL(7,2),
        umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2), tomasDictadas INT, horasDictadas DECIMAL(18,2), horasFalta DECIMAL(18,2), totalCoordinadores INT,
        totalDocentes INT, horasPeriodo DECIMAL(18,2), estudiantesCanceladosInasistencia INT);
    INSERT INTO #p3n EXEC dbo.usp_consultar_kpis_decano @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idPeriodoAcademico = @perP3b;
    DECLARE @esperadosN9 INT = (SELECT COUNT(DISTINCT eg.idEstudiante) FROM dbo.uv_estudiante_grupo eg INNER JOIN dbo.uv_grupo g ON g.id = eg.idGrupo
        WHERE g.idPeriodoAcademico = @perP3b AND eg.codigoEstadoEstudiante = N'A'
          AND EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = g.id AND p.idFacultad = @fac));
    IF @esperadosN9 < 3 OR NOT EXISTS (SELECT 1 FROM #p3n WHERE totalEstudiantes = @esperadosN9)
        THROW 58539, 'TEST FAILED: P3-09 totalEstudiantes del decano cuenta tambien al estudiante sin vinculo al programa (EA, EB y E0).', 1;
    PRINT 'TEST_PASS:E2EP3_09_DECANO_ESTUDIANTES_COHERENTES';

    -- Ola 4 F-09: destinatarios del aviso de las sesiones que cancelo la recarga de festivos (misma correlacion que la recarga)
    DECLARE @sesionFest UNIQUEIDENTIFIER = (SELECT TOP 1 idSesion FROM #c1s ORDER BY n);
    DECLARE @idFest UNIQUEIDENTIFIER = NEWID();
    DECLARE @tipoFest UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoCancelacionSesion WHERE esAutomatica = 1 ORDER BY id);
    DECLARE @corrFest UNIQUEIDENTIFIER = NEWID();
    IF @sesionFest IS NULL OR @tipoFest IS NULL THROW 58541, 'TEST FAILED: P3-10 fixture sin sesion o sin tipo de cancelacion automatica.', 1;
    INSERT INTO dbo.DiaFestivo (id, fecha, nombre, fuente, estaActivo, fechaCargaUtc, idCorrelacionCarga) VALUES (@idFest, '2099-01-01', N'Festivo de prueba E2EP3', N'PRUEBA', 1, SYSUTCDATETIME(), @corrFest);
    INSERT INTO dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, idCorrelacion) VALUES (@sesionFest, @tipoFest, N'Festivo de prueba E2EP3', @idFest, @uAdm, @corrFest);
    IF OBJECT_ID(N'tempdb..#p3g') IS NOT NULL DROP TABLE #p3g;
    CREATE TABLE #p3g (rolDestinatario VARCHAR(12), idUsuario UNIQUEIDENTIFIER, nombreCompleto NVARCHAR(400), correo NVARCHAR(320), idSesion UNIQUEIDENTIFIER, idGrupo UNIQUEIDENTIFIER,
        nombreAsignatura NVARCHAR(200), nombreGrupo NVARCHAR(300), nombreDocente NVARCHAR(400), fechaHoraInicio DATETIME2(0), fechaHoraFin DATETIME2(0), motivoCancelacion NVARCHAR(500));
    INSERT INTO #p3g EXEC dbo.usp_consultar_destinatarios_festivos_aplicados @idUsuarioEjecutor = @uAdm, @idCorrelacion = @corrFest;
    IF (SELECT COUNT(*) FROM #p3g WHERE rolDestinatario = 'ESTUDIANTE' AND idSesion = @sesionFest) <> 3
       OR (SELECT COUNT(*) FROM #p3g WHERE rolDestinatario = 'DOCENTE' AND idSesion = @sesionFest AND idUsuario = @uT) <> 1
       OR EXISTS (SELECT 1 FROM #p3g WHERE idSesion <> @sesionFest)
        THROW 58542, 'TEST FAILED: P3-10 destinatarios de la sesion cancelada por festivo (3 estudiantes activos y el docente titular).', 1;
    DELETE FROM #p3g; INSERT INTO #p3g EXEC dbo.usp_consultar_destinatarios_festivos_aplicados @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c;
    IF EXISTS (SELECT 1 FROM #p3g) THROW 58543, 'TEST FAILED: P3-10 otra correlacion no devuelve destinatarios.', 1;
    DECLARE @rechazoG BIT = 0;
    BEGIN TRY
        INSERT INTO #p3g EXEC dbo.usp_consultar_destinatarios_festivos_aplicados @idUsuarioEjecutor = @uCA, @idCorrelacion = @corrFest;
    END TRY
    BEGIN CATCH
        SET @rechazoG = 1;
    END CATCH
    IF @rechazoG = 0 OR EXISTS (SELECT 1 FROM #p3g) THROW 58544, 'TEST FAILED: P3-10 solo el administrador consulta los destinatarios de festivos.', 1;
    PRINT 'TEST_PASS:E2EP3_10_DESTINATARIOS_FESTIVOS';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg3 NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 58549, @msg3, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58548, 'TEST FAILED: P3 periodos, censo y facultades dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EP3_TRANCOUNT_ZERO_2';
GO
