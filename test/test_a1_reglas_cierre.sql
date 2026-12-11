USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
-- Paquete A1 «Reglas y cierre» (2026-12-10; migraciones 130 a 134). Todo dentro de una transaccion revertida; deja @@TRANCOUNT = 0.
--   A1_01_CATALOGO_Y_PARAMETROS       tipo COORDINADOR (manual), parametros del tipo de cancelacion, MAX_REPROPUESTAS = 0, TOLERANCIA_MINUTOS = 15 (V2B-097) y
--                                     SEGUNDOS_MINIMOS_ENTRE_TOMAS = 5 salen de parametros
--   A1_5B_01_LIMITE_REPROPUESTAS      con MAX_REPROPUESTAS = 1 el docente vuelve a proponer una vez; la segunda repropuesta responde RCN_017 sin cambiar la revision
--   A1_5B_02_SIN_LIMITE_CON_CERO      con MAX_REPROPUESTAS = 0 la repropuesta sigue permitida (respeta la decision 5B)
--   A1_DECANO_01_DESTINATARIO_DECANO  los destinatarios de la revision incluyen al decano activo de la facultad del grupo (aviso informativo)
--   A1_CUPO_01_CUPO_NO_POSITIVO       un cupo menor o igual que cero se rechaza en la BD (ERR_CUPO_GRUPO_INVALIDO) sin cambiar el grupo; un cupo valido se aplica
--   A1_SIN_ISNULL_COALESCE_IIF        los siete objetos que toca el paquete no contienen ISNULL, COALESCE ni IIF con parentesis
--   A1_TRANCOUNT_ZERO
PRINT 'TEST START: test_a1_reglas_cierre';
IF OBJECT_ID(N'tempdb..#a1_faltas') IS NOT NULL DROP PROCEDURE #a1_faltas;
GO
CREATE PROCEDURE #a1_faltas @eg UNIQUEIDENTIFIER, @k INT
AS
BEGIN
    UPDATE da SET asistio = CASE WHEN s.n <= @k THEN 0 ELSE 1 END,
                  razonCausa = (SELECT id FROM dbo.RazonCausa WHERE codigo = CASE WHEN s.n <= @k THEN N'SJC' ELSE N'AN' END)
    FROM dbo.DetalleAsistencia da
    INNER JOIN dbo.Asistencia a ON a.id = da.asistencia
    INNER JOIN #c1s s ON s.idSesion = a.sesion
    WHERE a.estudianteGrupo = @eg;
END;
GO
IF OBJECT_ID(N'tempdb..#a1_eval') IS NOT NULL DROP PROCEDURE #a1_eval;
GO
CREATE PROCEDURE #a1_eval @grupo UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER, @eg UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #a1ev;
    INSERT INTO #a1ev EXEC dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = @grupo, @idCorrelacion = @corr, @idEstudianteGrupo = @eg;
END;
GO
IF OBJECT_ID(N'tempdb..#a1_decidir') IS NOT NULL DROP PROCEDURE #a1_decidir;
GO
CREATE PROCEDURE #a1_decidir @rev UNIQUEIDENTIFIER, @dec NVARCHAR(20), @user UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #a1d;
    INSERT INTO #a1d EXEC dbo.usp_decidir_revision_cancelacion @idRevision = @rev, @codigoDecision = @dec, @motivo = N'Motivo de prueba suficiente', @idCorrelacion = @corr, @idUsuarioEjecutor = @user;
END;
GO
IF OBJECT_ID(N'tempdb..#a1_resolver') IS NOT NULL DROP PROCEDURE #a1_resolver;
GO
CREATE PROCEDURE #a1_resolver @rev UNIQUEIDENTIFIER, @dec NVARCHAR(20), @user UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER
AS
BEGIN
    DELETE FROM #a1r;
    INSERT INTO #a1r EXEC dbo.usp_resolver_revision_cancelacion @idRevision = @rev, @codigoDecision = @dec, @motivo = N'Motivo de prueba suficiente', @idCorrelacion = @corr, @idUsuarioEjecutor = @user;
END;
GO
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    IF OBJECT_ID(N'tempdb..#a1ev') IS NOT NULL DROP TABLE #a1ev;
    CREATE TABLE #a1ev (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        alertasCreadas INT, alertasSuperadas INT, alertasReactivadas INT, revisionesCreadas INT, novedadesJSON NVARCHAR(MAX));
    IF OBJECT_ID(N'tempdb..#a1d') IS NOT NULL DROP TABLE #a1d;
    CREATE TABLE #a1d (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), sinCambios BIT,
        idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, porcentajeActual DECIMAL(5,2),
        tipoPlantillaNotificacion VARCHAR(60), codigoPerfilResolutor NVARCHAR(20), esEscalamiento BIT);
    IF OBJECT_ID(N'tempdb..#a1r') IS NOT NULL DROP TABLE #a1r;
    CREATE TABLE #a1r (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        idRevision UNIQUEIDENTIFIER, codigoEstadoAnterior NVARCHAR(20), codigoEstadoNuevo NVARCHAR(20), codigoDecision NVARCHAR(20), sinCambios BIT, cambioMatricula BIT,
        idGrupo UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, idPrograma UNIQUEIDENTIFIER,
        codigoPerfilResolucion NVARCHAR(20), porcentajeActual DECIMAL(5,2), tipoPlantillaNotificacion VARCHAR(60));

    UPDATE dbo.CatalogoParametro SET valor = N'15', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_ADVERTENCIA';
    UPDATE dbo.CatalogoParametro SET valor = N'20', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_PERDIDA';
    UPDATE dbo.CatalogoParametro SET valor = N'true', estaActivo = 1 WHERE grupo = 'ALERTA_INASISTENCIA' AND clave = 'HABILITADA';

    -- ---------------------------------------------------------------- A1_01: catalogo y parametros
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_tipo_cancelacion_sesion WHERE id = '7C1E0B10-5E51-4C0A-9A01-000000000004' AND codigo = N'COORDINADOR' AND esAutomatica = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_tipo_cancelacion_sesion WHERE id = '7C1E0B10-5E51-4C0A-9A01-000000000001' AND codigo = N'DOCENTE' AND esAutomatica = 0)
        THROW 58601, 'TEST FAILED: A1_01 el catalogo debe tener los tipos manuales DOCENTE y COORDINADOR.', 1;
    IF CAST(dbo.ufn_obtener_parametro('SESION', 'CODIGO_TIPO_CANCELACION_DOCENTE') AS NVARCHAR(20)) <> N'DOCENTE'
       OR CAST(dbo.ufn_obtener_parametro('SESION', 'CODIGO_TIPO_CANCELACION_COORDINADOR') AS NVARCHAR(20)) <> N'COORDINADOR'
       OR dbo.ufn_obtener_parametro_int(NULL, 'REVISION_CANCELACION', 'MAX_REPROPUESTAS') <> 0
        THROW 58602, 'TEST FAILED: A1_01 parametros del tipo de cancelacion y MAX_REPROPUESTAS = 0 (sin limite) por defecto.', 1;
    IF dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS') <> 15
       OR dbo.ufn_obtener_parametro_int(NULL, 'TOMA_ASISTENCIA', 'SEGUNDOS_MINIMOS_ENTRE_TOMAS') <> 5
        THROW 58603, 'TEST FAILED: A1_01 el margen antes del inicio (15 min) y los segundos minimos entre tomas (5) deben salir de parametros.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = N'RCN_017') OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo = N'RCN_017')
       OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = N'ERR_CUPO_GRUPO_INVALIDO') OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo = N'ERR_CUPO_GRUPO_INVALIDO')
        THROW 58604, 'TEST FAILED: A1_01 faltan los mensajes RCN_017 y ERR_CUPO_GRUPO_INVALIDO.', 1;
    PRINT 'TEST_PASS:A1_01_CATALOGO_Y_PARAMETROS';

    -- ---------------------------------------------------------------- A1_5B: limite de repropuestas
    DECLARE @idRechazada UNIQUEIDENTIFIER = (SELECT id FROM dbo.EstadoRevisionCancelacion WHERE codigo = N'RECHAZADA');
    DECLARE @revEA UNIQUEIDENTIFIER;
    EXEC #a1_faltas @egEA, 5;
    EXEC #a1_eval @grupoG, @c, @egEA;
    SELECT @revEA = id FROM dbo.RevisionCancelacion WHERE estudianteGrupo = @egEA;
    IF @revEA IS NULL OR (SELECT revisionesCreadas FROM #a1ev) <> 1
        THROW 58605, 'TEST FAILED: A1_5B fixture: la perdida de EA debe crear su revision.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'1' WHERE grupo = 'REVISION_CANCELACION' AND clave = 'MAX_REPROPUESTAS';
    EXEC #a1_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #a1d) <> 1 OR (SELECT codigoEstadoNuevo FROM #a1d) <> N'PROPUESTA'
        THROW 58606, 'TEST FAILED: A1_5B la primera propuesta no cuenta como repropuesta.', 1;
    EXEC #a1_resolver @revEA, N'RECHAZAR', @uCA, @c;
    IF (SELECT codigoEstadoNuevo FROM #a1r) <> N'RECHAZADA' THROW 58607, 'TEST FAILED: A1_5B fixture: CA debe rechazar la propuesta.', 1;
    -- primera repropuesta: dentro del limite (1)
    EXEC #a1_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #a1d) <> 1 OR (SELECT codigoEstadoNuevo FROM #a1d) <> N'PROPUESTA'
        THROW 58608, 'TEST FAILED: A1_5B_01 la primera repropuesta (limite 1) debe permitirse.', 1;
    EXEC #a1_resolver @revEA, N'RECHAZAR', @uCA, @c;
    IF (SELECT codigoEstadoNuevo FROM #a1r) <> N'RECHAZADA' THROW 58609, 'TEST FAILED: A1_5B fixture: CA debe rechazar la repropuesta.', 1;
    -- segunda repropuesta: supera el limite
    EXEC #a1_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #a1d) <> 0 OR (SELECT mensajeTecnicoResultado FROM #a1d) NOT LIKE N'%RCN_017%'
       OR (SELECT mensajeUsuarioResultado FROM #a1d) NOT LIKE N'%1 veces%'
       OR NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion WHERE id = @revEA AND estado = @idRechazada)
        THROW 58610, 'TEST FAILED: A1_5B_01 la segunda repropuesta (limite 1) debe responder RCN_017 y dejar la revision rechazada.', 1;
    PRINT 'TEST_PASS:A1_5B_01_LIMITE_REPROPUESTAS';
    UPDATE dbo.CatalogoParametro SET valor = N'0' WHERE grupo = 'REVISION_CANCELACION' AND clave = 'MAX_REPROPUESTAS';
    EXEC #a1_decidir @revEA, N'PROPONER', @uT, @c;
    IF (SELECT estadoResultado FROM #a1d) <> 1 OR (SELECT codigoEstadoNuevo FROM #a1d) <> N'PROPUESTA'
        THROW 58611, 'TEST FAILED: A1_5B_02 con MAX_REPROPUESTAS = 0 no hay limite.', 1;
    PRINT 'TEST_PASS:A1_5B_02_SIN_LIMITE_CON_CERO';

    -- ---------------------------------------------------------------- A1_DECANO: destinatarios de la revision
    IF OBJECT_ID(N'tempdb..#a1dest') IS NOT NULL DROP TABLE #a1dest;
    CREATE TABLE #a1dest (rolDestinatario NVARCHAR(20), codigoPerfil NVARCHAR(20), idUsuario UNIQUEIDENTIFIER, nombreCompleto NVARCHAR(400), correo NVARCHAR(256),
        idPrograma UNIQUEIDENTIFIER, esEscalamiento BIT, idGrupo UNIQUEIDENTIFIER, codigoGrupo INT, nombreGrupo NVARCHAR(50), nombreAsignatura NVARCHAR(100),
        nombreCompletoEstudiante NVARCHAR(400), nombreCompletoDocente NVARCHAR(400), codigoEstado NVARCHAR(20), porcentajeActual DECIMAL(5,2), umbralPerdida DECIMAL(5,2),
        motivoDocente NVARCHAR(1000), motivoResolucion NVARCHAR(1000), nombreCompletoResolucion NVARCHAR(400));
    INSERT INTO #a1dest EXEC dbo.usp_consultar_destinatarios_revision_cancelacion @idUsuarioEjecutor = @uT, @idCorrelacion = @c, @idRevision = @revEA;
    IF (SELECT COUNT(*) FROM #a1dest WHERE rolDestinatario = N'DECANO' AND idUsuario = @uDec) <> 1
       OR (SELECT COUNT(*) FROM #a1dest WHERE rolDestinatario = N'DECANO') <> 1
       OR NOT EXISTS (SELECT 1 FROM #a1dest WHERE rolDestinatario = N'RESOLUTOR' AND idUsuario = @uCA)
       OR (SELECT COUNT(*) FROM #a1dest WHERE rolDestinatario = N'ESTUDIANTE') <> 1 OR (SELECT COUNT(*) FROM #a1dest WHERE rolDestinatario = N'DOCENTE') <> 1
        THROW 58612, 'TEST FAILED: A1_DECANO_01 los destinatarios deben incluir exactamente al decano de la facultad del grupo (y conservar estudiante, docente y resolutor).', 1;
    PRINT 'TEST_PASS:A1_DECANO_01_DESTINATARIO_DECANO';

    -- ---------------------------------------------------------------- A1_CUPO: el cupo no positivo se rechaza en la BD
    DECLARE @codG INT = (SELECT codigo FROM dbo.Grupo WHERE id = @grupoG);
    DECLARE @cupoAntes INT = (SELECT cantidadEstudiantes FROM dbo.Grupo WHERE id = @grupoG);
    UPDATE dbo.Grupo SET programaResponsable = @progA WHERE id = @grupoG;
    IF OBJECT_ID(N'tempdb..#a1g') IS NOT NULL DROP TABLE #a1g;
    CREATE TABLE #a1g (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL, estadoResultado BIT NOT NULL);
    INSERT #a1g EXEC dbo.usp_actualizar_grupo @idGrupo = @grupoG, @codigo = @codG, @nombre = N'A1-G', @idDocente = @docT, @cupoMaximo = 0, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #a1g WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ERR[_]CUPO[_]GRUPO[_]INVALIDO%')
       OR (SELECT cantidadEstudiantes FROM dbo.Grupo WHERE id = @grupoG) <> @cupoAntes OR (SELECT nombre FROM dbo.Grupo WHERE id = @grupoG) = N'A1-G'
        THROW 58613, 'TEST FAILED: A1_CUPO_01 un cupo 0 debe rechazarse (ERR_CUPO_GRUPO_INVALIDO) sin cambiar el grupo.', 1;
    TRUNCATE TABLE #a1g;
    INSERT #a1g EXEC dbo.usp_actualizar_grupo @idGrupo = @grupoG, @codigo = @codG, @nombre = N'A1-G', @idDocente = @docT, @cupoMaximo = -4, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #a1g WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ERR[_]CUPO[_]GRUPO[_]INVALIDO%')
        THROW 58614, 'TEST FAILED: A1_CUPO_01 un cupo negativo debe rechazarse.', 1;
    TRUNCATE TABLE #a1g;
    INSERT #a1g EXEC dbo.usp_actualizar_grupo @idGrupo = @grupoG, @codigo = @codG, @nombre = N'A1-G', @idDocente = @docT, @cupoMaximo = 5, @idCorrelacion = @c, @idUsuarioEjecutor = @uCA;
    IF NOT EXISTS (SELECT 1 FROM #a1g WHERE estadoResultado = 1) OR (SELECT cantidadEstudiantes FROM dbo.Grupo WHERE id = @grupoG) <> 5
        THROW 58615, 'TEST FAILED: A1_CUPO_01 un cupo valido (5) debe aplicarse.', 1;
    PRINT 'TEST_PASS:A1_CUPO_01_CUPO_NO_POSITIVO';

    -- ---------------------------------------------------------------- 10B: los objetos que toca el paquete quedan sin ISNULL, COALESCE ni IIF
    IF (SELECT COUNT(*) FROM sys.sql_modules m INNER JOIN sys.objects o ON o.object_id = m.object_id
        WHERE o.name IN (N'usp_cancelar_sesion', N'usp_cancelar_sesion_coordinador', N'usp_rechazar_solicitud_sesion', N'usp_decidir_revision_cancelacion',
                         N'usp_consultar_destinatarios_revision_cancelacion', N'usp_actualizar_grupo', N'usp_ejecutar_cierre_masivo_periodo')) <> 7
        THROW 58616, 'TEST FAILED: A1_SIN_ISNULL_COALESCE_IIF la lista de objetos del paquete debe existir completa.', 1;
    IF EXISTS (SELECT 1 FROM sys.sql_modules m INNER JOIN sys.objects o ON o.object_id = m.object_id
               WHERE o.name IN (N'usp_cancelar_sesion', N'usp_cancelar_sesion_coordinador', N'usp_rechazar_solicitud_sesion', N'usp_decidir_revision_cancelacion',
                                N'usp_consultar_destinatarios_revision_cancelacion', N'usp_actualizar_grupo', N'usp_ejecutar_cierre_masivo_periodo')
                 AND (m.definition LIKE N'%ISNULL(%' OR m.definition LIKE N'%COALESCE(%' OR m.definition LIKE N'%IIF(%'))
        THROW 58617, 'TEST FAILED: A1_SIN_ISNULL_COALESCE_IIF un objeto del paquete contiene ISNULL, COALESCE o IIF.', 1;
    PRINT 'TEST_PASS:A1_SIN_ISNULL_COALESCE_IIF';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msgA1 NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ERROR_PROCEDURE(), N':', ERROR_LINE(), N']');
    THROW 58699, @msgA1, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58698, 'TEST FAILED: A1 dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:A1_TRANCOUNT_ZERO';
GO
