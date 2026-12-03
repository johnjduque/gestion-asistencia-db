USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
-- E2E Medias 2 (migracion 93), H-16 y H-25. Todo dentro de una transaccion revertida; deja @@TRANCOUNT = 0.
--   E2EM2_H16_01_ADVERTENCIA_EN_PERDIDA_DICE_PERDIDA   con la matricula ya en perdida (5 faltas de 25 = 20 %), la alerta ADVERTENCIA que
--                                                       lista usp_consultar_alertas_estudiante lleva el codigo de mensaje del tipo que crea
--                                                       la revision (el texto ya no dice "si llegas al 20 %"); la alerta PERDIDA no cambia.
--   E2EM2_H16_02_ADVERTENCIA_BAJO_UMBRAL_CONSERVA       con 4 faltas (16 %, bajo el 20 %) la alerta ADVERTENCIA conserva su propio codigo.
--   E2EM2_H25_01_RETIRADA_SE_LLAMA_RETIRADO             el estado de matricula de la retirada (parametro MATRICULA/ESTADO_RETIRADA) se llama
--                                                       "Retirado" y lo entrega asi el padron (uv_estudiante_grupo); ya no es "Inactivo".
--   E2EM2_TRANCOUNT_ZERO
PRINT 'TEST START: test_e2e_medias2_alertas_padron';
IF OBJECT_ID(N'tempdb..#m2_faltas') IS NOT NULL DROP PROCEDURE #m2_faltas;
GO
CREATE PROCEDURE #m2_faltas @eg UNIQUEIDENTIFIER, @k INT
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
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_c_fixture.sql
    IF OBJECT_ID(N'tempdb..#m2ev') IS NOT NULL DROP TABLE #m2ev;
    CREATE TABLE #m2ev (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT,
        alertasCreadas INT, alertasSuperadas INT, alertasReactivadas INT, revisionesCreadas INT, novedadesJSON NVARCHAR(MAX));
    IF OBJECT_ID(N'tempdb..#m2al') IS NOT NULL DROP TABLE #m2al;
    CREATE TABLE #m2al (id UNIQUEIDENTIFIER, idEstudianteGrupo UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, nombreCompletoEstudiante NVARCHAR(400),
        idGrupo UNIQUEIDENTIFIER, codigoGrupo INT, nombreGrupo NVARCHAR(50), idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(100),
        idPeriodoAcademico UNIQUEIDENTIFIER, codigoEstadoMatricula NVARCHAR(50), idTipo UNIQUEIDENTIFIER, codigoTipo NVARCHAR(20), nombreTipo NVARCHAR(50), nivel TINYINT,
        codigoMensajeUsuario VARCHAR(100), idEstado UNIQUEIDENTIFIER, codigoEstado NVARCHAR(20), estaVigente BIT, porcentajeCruce DECIMAL(5,2), umbralCruce DECIMAL(5,2),
        horasFaltaCruce DECIMAL(12,6), horasDictadasCruce DECIMAL(12,6), fechaCruceUtc DATETIME2(3), porcentajeUltimaEvaluacion DECIMAL(5,2),
        fechaUltimaEvaluacionUtc DATETIME2(3), fechaLecturaUtc DATETIME2(3), estaLeida BIT, porcentajeActual DECIMAL(5,2), umbralPerdidaActual DECIMAL(5,2), totalRegistros INT, codigoPermanenciaActual NVARCHAR(10));

    UPDATE dbo.CatalogoParametro SET valor = N'15', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_ADVERTENCIA';
    UPDATE dbo.CatalogoParametro SET valor = N'20', estaActivo = 1 WHERE grupo = 'ASISTENCIA' AND clave = 'UMBRAL_ALERTA_PERDIDA';
    UPDATE dbo.CatalogoParametro SET valor = N'true', estaActivo = 1 WHERE grupo = 'ALERTA_INASISTENCIA' AND clave = 'HABILITADA';

    DECLARE @uEstudiante UNIQUEIDENTIFIER = (SELECT e.usuario FROM dbo.Estudiante e WHERE e.id = @eA);
    DECLARE @codAdvertencia VARCHAR(100) = (SELECT t.codigoMensajeUsuario FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 0 AND t.codigo = N'ADVERTENCIA');
    DECLARE @codPerdida VARCHAR(100) = (SELECT TOP 1 t.codigoMensajeUsuario FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1);
    IF @uEstudiante IS NULL OR @codAdvertencia IS NULL OR @codPerdida IS NULL OR @codAdvertencia = @codPerdida
        THROW 58400, 'TEST FAILED: E2EM2 fixture: faltan el estudiante o los codigos de mensaje de los tipos de alerta.', 1;

    -- ---------------------------------------------------------------- H-16 01: en perdida, la ADVERTENCIA dice "perdida"
    EXEC #m2_faltas @egEA, 5;
    DELETE FROM #m2ev;
    INSERT INTO #m2ev EXEC dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = @grupoG, @idCorrelacion = @c, @idEstudianteGrupo = @egEA;
    IF (SELECT estadoResultado FROM #m2ev) <> 1 THROW 58401, 'TEST FAILED: E2EM2_H16_01 el motor de alertas fallo.', 1;
    -- la fotografia del cruce de la ADVERTENCIA queda atras (otra base de horas en el momento del cruce): el texto debe usar la cifra vigente
    UPDATE a SET porcentajeCruce = 15.00
    FROM dbo.AlertaInasistencia a INNER JOIN dbo.uv_tipo_alerta_inasistencia t ON t.id = a.tipo
    WHERE a.estudianteGrupo = @egEA AND t.codigo = N'ADVERTENCIA';
    DELETE FROM #m2al;
    INSERT INTO #m2al EXEC dbo.usp_consultar_alertas_estudiante @idUsuarioEjecutor = @uEstudiante, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 20, @soloNoLeidas = 0, @soloVigentes = 0, @idGrupo = NULL;
    IF (SELECT COUNT(*) FROM #m2al) <> 2
        THROW 58402, 'TEST FAILED: E2EM2_H16_01 se esperaban las alertas ADVERTENCIA y PERDIDA del estudiante.', 1;
    IF NOT EXISTS (SELECT 1 FROM #m2al WHERE codigoTipo = N'ADVERTENCIA' AND porcentajeActual = 20.00 AND codigoMensajeUsuario = @codPerdida)
        THROW 58403, 'TEST FAILED: E2EM2_H16_01 la ADVERTENCIA de una matricula en perdida debe llevar el codigo de mensaje de perdida.', 1;
    IF NOT EXISTS (SELECT 1 FROM #m2al WHERE codigoTipo = N'PERDIDA' AND codigoMensajeUsuario = @codPerdida)
        THROW 58404, 'TEST FAILED: E2EM2_H16_01 la alerta PERDIDA conserva su codigo de mensaje.', 1;
    PRINT 'TEST_PASS:E2EM2_H16_01_ADVERTENCIA_EN_PERDIDA_DICE_PERDIDA';

    -- ---------------------------------------------------------------- H-16 02: bajo el umbral, la ADVERTENCIA conserva su codigo
    EXEC #m2_faltas @egEA, 4;
    DELETE FROM #m2ev;
    INSERT INTO #m2ev EXEC dbo.usp_evaluar_alertas_inasistencia_grupo @idGrupo = @grupoG, @idCorrelacion = @c, @idEstudianteGrupo = @egEA;
    DELETE FROM #m2al;
    INSERT INTO #m2al EXEC dbo.usp_consultar_alertas_estudiante @idUsuarioEjecutor = @uEstudiante, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 20, @soloNoLeidas = 0, @soloVigentes = 0, @idGrupo = NULL;
    IF NOT EXISTS (SELECT 1 FROM #m2al WHERE codigoTipo = N'ADVERTENCIA' AND porcentajeActual = 16.00 AND codigoMensajeUsuario = @codAdvertencia)
        THROW 58405, 'TEST FAILED: E2EM2_H16_02 con 16 % la ADVERTENCIA debe conservar su codigo de mensaje.', 1;
    PRINT 'TEST_PASS:E2EM2_H16_02_ADVERTENCIA_BAJO_UMBRAL_CONSERVA';

    -- ---------------------------------------------------------------- H-25 01: la matricula retirada se llama "Retirado"
    DECLARE @codRetirada NVARCHAR(50) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50));
    IF @codRetirada IS NULL THROW 58406, 'TEST FAILED: E2EM2_H25_01 falta el parametro MATRICULA/ESTADO_RETIRADA.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.EstadoEstudianteGrupo WHERE codigo = @codRetirada AND nombre = N'Retirado')
        THROW 58407, 'TEST FAILED: E2EM2_H25_01 el estado de la matricula retirada debe llamarse Retirado.', 1;
    UPDATE dbo.EstudianteGrupo SET estado = (SELECT id FROM dbo.EstadoEstudianteGrupo WHERE codigo = @codRetirada) WHERE id = @egEA;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo WHERE idGrupo = @grupoG AND idEstudiante = @eA AND codigoEstadoEstudiante = @codRetirada AND nombreEstadoEstudiante = N'Retirado')
        THROW 58408, 'TEST FAILED: E2EM2_H25_01 el padron debe entregar la matricula retirada con el nombre Retirado.', 1;
    PRINT 'TEST_PASS:E2EM2_H25_01_RETIRADA_SE_LLAMA_RETIRADO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msgC NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 58499, @msgC, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 58498, 'TEST FAILED: E2EM2 dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EM2_TRANCOUNT_ZERO';
GO
