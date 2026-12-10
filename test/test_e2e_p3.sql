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
