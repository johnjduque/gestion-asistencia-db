USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
-- E2E decisiones de negocio 2026-12-03 (migracion 94): H-17, H-18 y H-19. Todo dentro de una transaccion revertida; deja @@TRANCOUNT = 0.
--   E2EDEC_H17_01_DECANO_CANCELADOS_APARTE        una matricula cancelada por inasistencia no cuenta como 'En perdida' (KPI del decano) y suma una
--                                                 persona en estudiantesCanceladosInasistencia (columna al final).
--   E2EDEC_H17_02_COMPARATIVA_CANCELADOS          lo mismo por programa en la comparativa; el otro programa no cambia.
--   E2EDEC_H18_01_MATERIAS_CON_ESTADO             Mis Materias: la inscrita (activa) y la cancelada por inasistencia y la retirada del periodo vigente, con
--                                                 su estado y esMatriculaActiva; no la retirada de otro periodo; activas primero.
--   E2EDEC_H19_01_MISMO_PORCENTAJE_NO_REABRE      (decision 5B del 2026-12-10: se retira H-19) ningun porcentaje reabre la revision rechazada.
--   E2EDEC_H19_02_RECHAZADA_SE_PROPONE_DE_NUEVO   el job no reabre aunque el porcentaje suba; el docente la propone de nuevo sin condicion; sin REABRIR ni la funcion;
--   E2EDEC_H19_03_MANTENER_NO_REABRE              la decision MANTENER del docente es definitiva (V2B-179): no se reabre y volver a decidir da RCN_004.
--   E2EDEC_TRANCOUNT_ZERO
PRINT 'TEST START: test_e2e_decisiones_negocio';
IF OBJECT_ID(N'tempdb..#dc_faltas') IS NOT NULL DROP PROCEDURE #dc_faltas;
GO
CREATE PROCEDURE #dc_faltas @eg UNIQUEIDENTIFIER, @k INT
AS
BEGIN
    UPDATE da SET asistio = IIF(s.n <= @k, 0, 1),
                  razonCausa = (SELECT id FROM dbo.RazonCausa WHERE codigo = IIF(s.n <= @k, N'SJC', N'AN'))
    FROM dbo.DetalleAsistencia da
    INNER JOIN dbo.Asistencia a ON a.id = da.asistencia
    INNER JOIN #c1s s ON s.idSesion = a.sesion
    WHERE a.estudianteGrupo = @eg;
END;
GO
IF OBJECT_ID(N'tempdb..#dc_eval') IS NOT NULL DROP PROCEDURE #dc_eval;
GO
CREATE PROCEDURE #dc_eval @grupo UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER, @eg UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #dcev;
    INSERT INTO #dcev EXEC dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = @grupo, @idCorrelacion = @corr, @idEstudianteGrupo = @eg;
END;
GO
IF OBJECT_ID(N'tempdb..#dc_decidir') IS NOT NULL DROP PROCEDURE #dc_decidir;
GO
CREATE PROCEDURE #dc_decidir @rev UNIQUEIDENTIFIER, @dec NVARCHAR(20), @user UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #dcd;
    INSERT INTO #dcd EXEC dbo.usp_decidir_revision_cancelacion @idRevision = @rev, @codigoDecision = @dec, @motivo = N'Motivo de prueba suficiente', @idCorrelacion = @corr, @idUsuarioEjecutor = @user;
END;
GO
IF OBJECT_ID(N'tempdb..#dc_resolver') IS NOT NULL DROP PROCEDURE #dc_resolver;
GO
CREATE PROCEDURE #dc_resolver @rev UNIQUEIDENTIFIER, @dec NVARCHAR(20), @user UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #dcr;
    INSERT INTO #dcr EXEC dbo.usp_resolver_revision_cancelacion @idRevision = @rev, @codigoDecision = @dec, @motivo = N'Motivo de prueba suficiente', @idCorrelacion = @corr, @idUsuarioEjecutor = @user;
END;
GO
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    IF OBJECT_ID(N'tempdb..#dcev') IS NOT NULL DROP TABLE #dcev;
    CREATE TABLE #dcev (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        alertasCreadas INT, alertasSuperadas INT, alertasReactivadas INT, revisionesCreadas INT, novedadesJSON NVARCHAR(MAX));
    IF OBJECT_ID(N'tempdb..#dcd') IS NOT NULL DROP TABLE #dcd;
    CREATE TABLE #dcd (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), sinCambios BIT,
        idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, porcentajeActual DECIMAL(5,2),
        tipoPlantillaNotificacion VARCHAR(60), codigoPerfilResolutor NVARCHAR(20), esEscalamiento BIT);
    IF OBJECT_ID(N'tempdb..#dcr') IS NOT NULL DROP TABLE #dcr;
    CREATE TABLE #dcr (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), sinCambios BIT, cambioMatricula BIT,
        idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, idPrograma UNIQUEIDENTIFIER,
        codigoPerfilResolucion NVARCHAR(20), porcentajeActual DECIMAL(5,2), tipoPlantillaNotificacion VARCHAR(60));

    UPDATE dbo.CatalogoParametro SET valor = N'15', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_ADVERTENCIA';
    UPDATE dbo.CatalogoParametro SET valor = N'20', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_PERDIDA';
    UPDATE dbo.CatalogoParametro SET valor = N'true', estaActivo = 1 WHERE grupo = 'ALERTA_INASISTENCIA' AND clave = 'HABILITADA';

    DECLARE @idInicial UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstadoRevisionCancelacion WHERE esInicial = 1);
    DECLARE @revEA UNIQUEIDENTIFIER, @revEB UNIQUEIDENTIFIER;

    -- ---------------------------------------------------------------- H-19: reapertura tras el rechazo del coordinador
    -- EA a 20 % (5 de 25 h): perdida; el motor crea la revision, el docente propone y CA rechaza con 20 %
    EXEC #dc_faltas @egEA, 5;
    EXEC #dc_eval @grupoG, @c, @egEA;
    SELECT @revEA = id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @egEA;
    IF @revEA IS NULL OR (SELECT estadoResultado FROM #dcev) <> 1 OR (SELECT revisionesCreadas FROM #dcev) <> 1
        THROW 58501, 'TEST FAILED: E2EDEC_H19 fixture: la perdida de EA debe crear su revision.', 1;
    EXEC #dc_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT codigoEstadoNuevo FROM #dcd) <> N'PROPUESTA' THROW 58502, 'TEST FAILED: E2EDEC_H19 fixture: el docente debe poder proponer.', 1;
    EXEC #dc_resolver @revEA, N'RECHAZAR', @uCA, @c;
    IF (SELECT codigoEstadoNuevo FROM #dcr) <> N'RECHAZADA' OR NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEA AND porcentajeResolucion = 20.00)
        THROW 58503, 'TEST FAILED: E2EDEC_H19 fixture: CA debe rechazar con el 20 % guardado en porcentajeResolucion.', 1;

    -- H19_01: sin la regla H-19 (decision 5B del 2026-12-10, migracion 118) ningun porcentaje reabre la revision rechazada: ni el mismo, ni uno menor, ni uno mayor
    EXEC #dc_eval @grupoG, @c, @egEA;
    IF (SELECT revisionesCreadas FROM #dcev) <> 0 OR NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEA AND estado <> @idInicial AND codigoDecisionResolucion = N'RECHAZAR')
        THROW 58504, 'TEST FAILED: E2EDEC_H19_01 con el mismo 20 % la revision rechazada no debe reabrirse.', 1;
    EXEC #dc_faltas @egEA, 4;
    EXEC #dc_eval @grupoG, @c, @egEA;
    IF (SELECT revisionesCreadas FROM #dcev) <> 0 OR EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEA AND estado = @idInicial)
        THROW 58505, 'TEST FAILED: E2EDEC_H19_01 con un porcentaje menor la revision rechazada no debe reabrirse.', 1;
    PRINT 'TEST_PASS:E2EDEC_H19_01_MISMO_PORCENTAJE_NO_REABRE';

    -- H19_02: 24 % (> 20 %) tampoco la reabre (el job ya no reabre) y no hay evento REABRIR; el docente la propone de nuevo (RECHAZADA + PROPONER) sin condicion de porcentaje
    EXEC #dc_faltas @egEA, 6;
    EXEC #dc_eval @grupoG, @c, @egEA;
    IF (SELECT revisionesCreadas FROM #dcev) <> 0 OR (SELECT COUNT(*) FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @egEA) <> 1
       OR EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEA AND estado = @idInicial)
        THROW 58506, 'TEST FAILED: E2EDEC_H19_02 con 24 % > 20 % el job no debe reabrir la revision rechazada.', 1;
    IF EXISTS (SELECT 1 FROM dbo.RevisionCancelacionHistorial WHERE revision = @revEA AND codigoEvento = N'REABRIR')
        THROW 58508, 'TEST FAILED: E2EDEC_H19_02 el historial no debe registrar eventos REABRIR.', 1;
    IF OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NOT NULL
        THROW 58509, 'TEST FAILED: E2EDEC_H19_02 la funcion ufn_revision_cancelacion_reabrible debe estar eliminada.', 1;
    EXEC #dc_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #dcd) <> 1 OR (SELECT codigoEstadoNuevo FROM #dcd) <> N'PROPUESTA'
        THROW 58510, 'TEST FAILED: E2EDEC_H19_02 el docente debe poder proponer de nuevo la revision rechazada.', 1;
    EXEC #dc_resolver @revEA, N'RECHAZAR', @uCA, @c;
    EXEC #dc_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #dcd) <> 1 OR (SELECT codigoEstadoNuevo FROM #dcd) <> N'PROPUESTA'
        THROW 58511, 'TEST FAILED: E2EDEC_H19_02 tras un segundo rechazo el docente puede proponer otra vez, sin condicion.', 1;
    PRINT 'TEST_PASS:E2EDEC_H19_02_RECHAZADA_SE_PROPONE_DE_NUEVO';

    -- H19_03: MANTENER del docente (EB) es definitiva (V2B-179): no se reabre por porcentaje y volver a decidir da RCN_004
    EXEC #dc_faltas @egEB, 5;
    EXEC #dc_eval @grupoG, @c, @egEB;
    SELECT @revEB = id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @egEB;
    EXEC #dc_decidir @revEB, N'MANTENER', @uT, @c;
    IF @revEB IS NULL OR (SELECT codigoEstadoNuevo FROM #dcd) <> N'MANTENIDA' THROW 58513, 'TEST FAILED: E2EDEC_H19_03 fixture: el docente debe poder mantener a EB.', 1;
    EXEC #dc_faltas @egEB, 9;
    EXEC #dc_eval @grupoG, @c, @egEB;
    IF (SELECT revisionesCreadas FROM #dcev) <> 0 OR NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEB AND estado <> @idInicial AND codigoDecisionDocente = N'MANTENER')
        THROW 58514, 'TEST FAILED: E2EDEC_H19_03 la revision mantenida por el docente no debe reabrirse.', 1;
    EXEC #dc_decidir @revEB, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #dcd) <> 0 OR (SELECT mensajeTecnicoResultado FROM #dcd) NOT LIKE N'%RCN_004%'
       OR NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEB AND codigoDecisionDocente = N'MANTENER')
        THROW 58515, 'TEST FAILED: E2EDEC_H19_03 (V2B-179) volver a decidir una revision mantenida debe dar RCN_004 sin cambiar nada.', 1;
    IF EXISTS (SELECT 1 FROM dbo.uv_transicion_revision_cancelacion WHERE codigoDecision = N'PROPONER' AND codigoEstadoOrigen = N'MANTENIDA')
        THROW 58516, 'TEST FAILED: E2EDEC_H19_03 el catalogo no debe tener la transicion MANTENIDA + PROPONER.', 1;
    PRINT 'TEST_PASS:E2EDEC_H19_03_MANTENER_NO_REABRE';

    -- ---------------------------------------------------------------- H-17: cancelados por inasistencia, aparte de 'En perdida'
    IF OBJECT_ID(N'tempdb..#dck') IS NOT NULL DROP TABLE #dck;
    CREATE TABLE #dck (idFacultad UNIQUEIDENTIFIER, nombreFacultad NVARCHAR(50), idPeriodoAcademico UNIQUEIDENTIFIER, nombrePeriodoAcademico NVARCHAR(50),
        totalProgramas INT, totalEstudiantes INT, estudiantesRegulares INT, estudiantesRiesgo INT, estudiantesPerdida INT, tasaRetencion DECIMAL(5,2),
        sesionesEjecutadas INT, faltasSinJustaCausa INT, porcentajeAusentismo DECIMAL(5,2), porcentajeAsistencia DECIMAL(5,2),
        gruposActivos INT, cupoTotal INT, matriculadosActivos INT, tasaAforo DECIMAL(7,2), umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2),
        tomasDictadas INT, horasDictadas DECIMAL(12,6), horasFalta DECIMAL(12,6), totalCoordinadores INT, totalDocentes INT, horasPeriodo DECIMAL(12,6),
        estudiantesCanceladosInasistencia INT);
    IF OBJECT_ID(N'tempdb..#dcp') IS NOT NULL DROP TABLE #dcp;
    CREATE TABLE #dcp (idPrograma UNIQUEIDENTIFIER, nombrePrograma NVARCHAR(50), estaActivoPrograma BIT, totalEstudiantes INT, estudiantesRiesgo INT, estudiantesPerdida INT,
        tasaRetencion DECIMAL(5,2), sesionesEjecutadas INT, faltasSinJustaCausa INT, porcentajeAusentismo DECIMAL(5,2), horasDictadas DECIMAL(12,2), horasFalta DECIMAL(12,2),
        horasPeriodo DECIMAL(12,2), estudiantesCanceladosInasistencia INT);
    -- EA queda en perdida (36 %) y EB regular; baseline con EA activa
    EXEC #dc_faltas @egEA, 9;
    EXEC #dc_faltas @egEB, 0;
    DELETE FROM #dck;
    INSERT INTO #dck EXEC dbo.usp_consultar_kpis_decano @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idPeriodoAcademico = @periodo;
    DECLARE @perdidaAntes INT = (SELECT estudiantesPerdida FROM #dck), @canceladosAntes INT = (SELECT estudiantesCanceladosInasistencia FROM #dck);
    DELETE FROM #dcp;
    INSERT INTO #dcp EXEC dbo.usp_consultar_comparativa_programas_facultad @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idPeriodoAcademico = @periodo;
    DECLARE @perdidaA INT = (SELECT estudiantesPerdida FROM #dcp WHERE idPrograma = @progA), @canceladosA INT = (SELECT estudiantesCanceladosInasistencia FROM #dcp WHERE idPrograma = @progA);
    DECLARE @canceladosB INT = (SELECT estudiantesCanceladosInasistencia FROM #dcp WHERE idPrograma = @progB), @perdidaB INT = (SELECT estudiantesPerdida FROM #dcp WHERE idPrograma = @progB);
    IF @perdidaAntes < 1 OR @perdidaA < 1 OR @canceladosAntes IS NULL OR @canceladosA IS NULL OR @canceladosB IS NULL
        THROW 58515, 'TEST FAILED: E2EDEC_H17 fixture: EA debe contar en perdida y las columnas nuevas deben existir (0 si no hay).', 1;
    -- la matricula de EA se cancela por inasistencia
    UPDATE dbo.EstudianteGrupo SET estado = @estCI WHERE id = @egEA;
    DELETE FROM #dck;
    INSERT INTO #dck EXEC dbo.usp_consultar_kpis_decano @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idPeriodoAcademico = @periodo;
    IF (SELECT estudiantesPerdida FROM #dck) <> @perdidaAntes - 1 OR (SELECT estudiantesCanceladosInasistencia FROM #dck) <> @canceladosAntes + 1
        THROW 58516, 'TEST FAILED: E2EDEC_H17_01 EA cancelada por inasistencia deja de contar en perdida y suma 1 en estudiantesCanceladosInasistencia.', 1;
    PRINT 'TEST_PASS:E2EDEC_H17_01_DECANO_CANCELADOS_APARTE';
    DELETE FROM #dcp;
    INSERT INTO #dcp EXEC dbo.usp_consultar_comparativa_programas_facultad @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @idPeriodoAcademico = @periodo;
    IF (SELECT estudiantesPerdida FROM #dcp WHERE idPrograma = @progA) <> @perdidaA - 1 OR (SELECT estudiantesCanceladosInasistencia FROM #dcp WHERE idPrograma = @progA) <> @canceladosA + 1
       OR (SELECT estudiantesCanceladosInasistencia FROM #dcp WHERE idPrograma = @progB) <> @canceladosB OR (SELECT estudiantesPerdida FROM #dcp WHERE idPrograma = @progB) <> @perdidaB
        THROW 58517, 'TEST FAILED: E2EDEC_H17_02 el programa de EA suma 1 cancelado y resta 1 en perdida; el otro programa no cambia.', 1;
    PRINT 'TEST_PASS:E2EDEC_H17_02_COMPARATIVA_CANCELADOS';

    -- ---------------------------------------------------------------- H-18: Mis Materias con estado de matricula
    IF OBJECT_ID(N'tempdb..#dcm') IS NOT NULL DROP TABLE #dcm;
    CREATE TABLE #dcm (n INT IDENTITY(1,1), idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(100), idGrupo UNIQUEIDENTIFIER, nombreGrupo NVARCHAR(100), creditos INT,
        codigoEstadoMatricula VARCHAR(5), nombreEstadoMatricula NVARCHAR(100), esMatriculaActiva BIT);
    DECLARE @uEstudiante UNIQUEIDENTIFIER = (SELECT e.usuario FROM dbo.Estudiante e WHERE e.id = @eA);
    DECLARE @estI UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstadoEstudianteGrupo WHERE codigo = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50)));
    DECLARE @periodoPasado UNIQUEIDENTIFIER = NEWID();
    DECLARE @gCI UNIQUEIDENTIFIER = NEWID(), @gRet UNIQUEIDENTIFIER = NEWID(), @gViejo UNIQUEIDENTIFIER = NEWID();
    DECLARE @cod0 INT = (SELECT ISNULL(MAX(codigo), 0) + 1 FROM dbo.Grupo);
    DECLARE @codPer INT = (SELECT ISNULL(MAX(codigo), 0) + 1 FROM dbo.PeriodoAcademico);
    DECLARE @asigG UNIQUEIDENTIFIER = (SELECT asignatura FROM dbo.Grupo WHERE id = @grupoG);
    DECLARE @instG UNIQUEIDENTIFIER = (SELECT institucion FROM dbo.PeriodoAcademico WHERE id = @periodo);
    INSERT INTO dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio) VALUES (@periodoPasado, @instG, N'E2EDEC pasado', @codPer, '2019-01-15', '2019-06-15', 2019);
    INSERT INTO dbo.Grupo (id, asignatura, periodoAcademico, codigo, nombre, cantidadEstudiantes, cantidadEstudiantesFinalizaron, cantidadEstudiantesCancelaronVoluntadPropia,
        cantidadEstudiantesCancelaronAutomaticamente, docente)
    VALUES (@gCI, @asigG, @periodo, @cod0, N'E2EDEC-CI', 30, 0, 0, 0, @docT), (@gRet, @asigG, @periodo, @cod0 + 1, N'E2EDEC-RET', 30, 0, 0, 0, @docT),
           (@gViejo, @asigG, @periodoPasado, @cod0 + 2, N'E2EDEC-VIEJO', 30, 0, 0, 0, @docT);
    INSERT INTO dbo.EstudianteGrupo (id, estado, estudiante, grupo) VALUES (NEWID(), @estCI, @eA, @gCI), (NEWID(), @estI, @eA, @gRet), (NEWID(), @estI, @eA, @gViejo);
    -- EA conserva la matricula de G cancelada (UPDATE de H-17): se vuelve a inscribir para tener una activa
    UPDATE dbo.EstudianteGrupo SET estado = @estA WHERE id = @egEA;
    INSERT INTO #dcm (idAsignatura, nombreAsignatura, idGrupo, nombreGrupo, creditos, codigoEstadoMatricula, nombreEstadoMatricula, esMatriculaActiva)
    EXEC dbo.usp_consultar_materias_estudiante @idUsuarioEjecutor = @uEstudiante, @idCorrelacion = @c;
    IF (SELECT COUNT(*) FROM #dcm) <> 3 OR EXISTS (SELECT 1 FROM #dcm WHERE idGrupo = @gViejo)
        THROW 58518, 'TEST FAILED: E2EDEC_H18_01 se esperaban 3 materias (activa, cancelada por inasistencia y retirada del periodo vigente) y no la del periodo pasado.', 1;
    IF NOT EXISTS (SELECT 1 FROM #dcm WHERE idGrupo = @grupoG AND codigoEstadoMatricula = N'A' AND esMatriculaActiva = 1 AND nombreEstadoMatricula = N'Activo')
       OR NOT EXISTS (SELECT 1 FROM #dcm WHERE idGrupo = @gCI AND codigoEstadoMatricula = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS VARCHAR(5)) AND esMatriculaActiva = 0
                      AND nombreEstadoMatricula = (SELECT nombre FROM dbo.EstadoEstudianteGrupo WHERE id = @estCI))
       OR NOT EXISTS (SELECT 1 FROM #dcm WHERE idGrupo = @gRet AND codigoEstadoMatricula = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS VARCHAR(5)) AND esMatriculaActiva = 0
                      AND nombreEstadoMatricula = N'Retirado')
        THROW 58519, 'TEST FAILED: E2EDEC_H18_01 codigo, nombre y esMatriculaActiva de cada matricula.', 1;
    IF (SELECT TOP 1 idGrupo FROM #dcm ORDER BY n) <> @grupoG
        THROW 58520, 'TEST FAILED: E2EDEC_H18_01 la matricula activa debe ir primero.', 1;
    PRINT 'TEST_PASS:E2EDEC_H18_01_MATERIAS_CON_ESTADO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msgC NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 58599, @msgC, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58598, 'TEST FAILED: E2EDEC dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EDEC_TRANCOUNT_ZERO';
GO
