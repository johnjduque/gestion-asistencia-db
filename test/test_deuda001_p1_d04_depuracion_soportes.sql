USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P1 / TD-CULM001-D-04 (PLAN.md 2.2): depuracion de soportes en borrador.
--   dbo.usp_consultar_soportes_borrador_vencidos(@idCorrelacion, @fechaReferenciaUtc = NULL, @maximoRegistros = 100)
--       READ_QUERY_RESULTSET de sistema: idArchivoSoporte, usuarioPropietario, fechaRegistroUtc. Vencido = estado borrador, sin
--       solicitud y fechaRegistroUtc <= referencia - ARCHIVO/DIAS_DEPURACION_BORRADOR dias. Orden fechaRegistroUtc, id.
--       @maximoRegistros fuera de 1..1000 => THROW 51000 con DBCODE=GEN_002.
--   dbo.usp_marcar_soporte_huerfano(@idArchivoSoporte, @idCorrelacion, @fechaReferenciaUtc = NULL)
--       comando canonico de 4 columnas; revalida y pasa a ORPHAN; idempotente; inexistente => 0 con ARC_001/ARC_006;
--       adjuntado o no vencido => 0 con ARC_007 sin cambios.
--   Parametros: ARCHIVO/ESTADO_HUERFANO = ORPHAN (STRING) y ARCHIVO/DIAS_DEPURACION_BORRADOR = 7 (INT).
-- Todo dentro de UNA transaccion que se revierte. Referencia fija 2026-12-01T12:00:00 (las pruebas no dependen del reloj, salvo
-- los casos NULL, que usan filas relativas al instante real). Nota de contrato: el rechazo de ambos SP se lee con INSERT ... EXEC,
-- que prohibe ROLLBACK dentro del SP; el rechazo debe decidirse antes de escribir (patron de los demas SP de la suite).
-- ============================================================================
PRINT 'TEST START: test_deuda001_p1_d04_depuracion_soportes';
GO

DECLARE @ref DATETIME2(7) = '2026-12-01T12:00:00';
DECLARE @owner UNIQUEIDENTIFIER, @eg UNIQUEIDENTIFIER, @grupo UNIQUEIDENTIFIER, @estadoSolicitud UNIQUEIDENTIFIER;
SELECT TOP 1 @owner = e.usuario, @eg = x.id, @grupo = x.idGrupo
FROM dbo.uv_estudiante_grupo x INNER JOIN dbo.Estudiante e ON e.id = x.idEstudiante
WHERE x.codigoEstadoEstudiante = 'A' ORDER BY x.id;
SELECT TOP 1 @estadoSolicitud = id FROM dbo.Estado ORDER BY id;
IF @owner IS NULL OR @eg IS NULL OR @estadoSolicitud IS NULL THROW 57900, 'TEST FAILED: DEUDA001_P1_D04 fixture missing (seed data).', 1;

-- Parametros del contrato (existen y tienen su tipo y valor)
IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'ARCHIVO' AND clave = 'ESTADO_HUERFANO' AND valor = N'ORPHAN' AND tipoDato = 'STRING')
    THROW 57901, 'TEST FAILED: DEUDA001_P1_D04_01 falta el parametro ARCHIVO/ESTADO_HUERFANO = ORPHAN (STRING).', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'ARCHIVO' AND clave = 'DIAS_DEPURACION_BORRADOR' AND valor = N'7' AND tipoDato = 'INT')
    THROW 57902, 'TEST FAILED: DEUDA001_P1_D04_01 falta el parametro ARCHIVO/DIAS_DEPURACION_BORRADOR = 7 (INT).', 1;
PRINT 'TEST_PASS:DEUDA001_P1_D04_01_PARAMETROS';

IF OBJECT_ID(N'dbo.usp_consultar_soportes_borrador_vencidos', N'P') IS NULL OR OBJECT_ID(N'dbo.usp_marcar_soporte_huerfano', N'P') IS NULL
    THROW 57903, 'TEST FAILED: DEUDA001_P1_D04_02 deben existir usp_consultar_soportes_borrador_vencidos y usp_marcar_soporte_huerfano.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_soportes_borrador_vencidos')) LIKE N'%''DRAFT''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_soportes_borrador_vencidos')) LIKE N'%''ORPHAN''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_soporte_huerfano')) LIKE N'%''DRAFT''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_soporte_huerfano')) LIKE N'%''ORPHAN''%'
    THROW 57904, 'TEST FAILED: DEUDA001_P1_D04_02 los SP no deben llevar los literales DRAFT ni ORPHAN (se leen de ARCHIVO/ESTADO_BORRADOR y ARCHIVO/ESTADO_HUERFANO).', 1;
PRINT 'TEST_PASS:DEUDA001_P1_D04_02_OBJETOS_SIN_LITERALES';

DECLARE @sha CHAR(64) = LOWER(CONVERT(CHAR(64), HASHBYTES('SHA2_256', 'deuda001-p1-d04'), 2));
DECLARE @f6 UNIQUEIDENTIFIER = NEWID(), @f7 UNIQUEIDENTIFIER = NEWID(), @f8 UNIQUEIDENTIFIER = NEWID(), @fAdj UNIQUEIDENTIFIER = NEWID(), @fOrf UNIQUEIDENTIFIER = NEWID();
DECLARE @fN8 UNIQUEIDENTIFIER = NEWID(), @fN6 UNIQUEIDENTIFIER = NEWID();
DECLARE @sesion UNIQUEIDENTIFIER = NEWID(), @asis UNIQUEIDENTIFIER = NEWID(), @sol UNIQUEIDENTIFIER = NEWID();
DECLARE @numero INT = 1 + (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @grupo);
DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @err INT, @msg NVARCHAR(2048), @cambioAntes DATETIME2(7), @n INT;
CREATE TABLE #v (idArchivoSoporte UNIQUEIDENTIFIER, usuarioPropietario UNIQUEIDENTIFIER, fechaRegistroUtc DATETIME2(7));
CREATE TABLE #m (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);

BEGIN TRANSACTION;
BEGIN TRY
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin)
    VALUES (@sesion, N'QA D04', @numero, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @grupo, '2026-11-20T15:00:00', '2026-11-20T16:00:00');
    INSERT dbo.Asistencia (id, estudianteGrupo, sesion) VALUES (@asis, @eg, @sesion);
    INSERT dbo.SolicitudRevisionAsistencia (id, nombre, asistencia, fecha, estado, justificacionSolicitud, justificacionRespuesta)
    VALUES (@sol, N'QA D04', @asis, '2026-11-20', @estadoSolicitud, 'QA D04', '');

    -- Filas: 6, 7 y 8 dias respecto a la referencia fija; adjuntado de 8 dias; huerfano de 10 dias
    INSERT dbo.ArchivoSoporte (id, usuarioPropietario, solicitudRevisionAsistencia, nombreOriginal, tipoContenido, tamanioBytes, checksumSha256, estado,
        fechaRegistroUtc, fechaAdjuncionUtc, fechaCambioEstadoUtc, idCorrelacionRegistro, idCorrelacionAdjuncion)
    VALUES
      (@f6,   @owner, NULL, N'f6.pdf',   'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -6, @ref), NULL, DATEADD(DAY, -6, @ref), NEWID(), NULL),
      (@f7,   @owner, NULL, N'f7.pdf',   'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -7, @ref), NULL, DATEADD(DAY, -7, @ref), NEWID(), NULL),
      (@f8,   @owner, NULL, N'f8.pdf',   'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -8, @ref), NULL, DATEADD(DAY, -8, @ref), NEWID(), NULL),
      (@fAdj, @owner, @sol,  N'fa.pdf',   'application/pdf', 10, @sha, 'ATTACHED', DATEADD(DAY, -8, @ref), DATEADD(DAY, -7, @ref), DATEADD(DAY, -7, @ref), NEWID(), NEWID()),
      (@fOrf, @owner, NULL, N'fo.pdf',   'application/pdf', 10, @sha, 'ORPHAN',   DATEADD(DAY, -10, @ref), NULL, DATEADD(DAY, -9, @ref), NEWID(), NULL),
      (@fN8,  @owner, NULL, N'fn8.pdf',  'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -8, SYSUTCDATETIME()), NULL, DATEADD(DAY, -8, SYSUTCDATETIME()), NEWID(), NULL),
      (@fN6,  @owner, NULL, N'fn6.pdf',  'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -6, SYSUTCDATETIME()), NULL, DATEADD(DAY, -6, SYSUTCDATETIME()), NEWID(), NULL);

    -- ---- D04_03: 6 dias no sale, 7 y 8 salen (limite inclusivo), adjuntado y huerfano no salen; orden fechaRegistroUtc, id
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = 1000;
    IF EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte IN (@f6, @fAdj, @fOrf, @fN8, @fN6))
       OR NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f7 AND usuarioPropietario = @owner AND fechaRegistroUtc = DATEADD(DAY, -7, @ref))
       OR NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f8 AND usuarioPropietario = @owner AND fechaRegistroUtc = DATEADD(DAY, -8, @ref))
        THROW 57910, 'TEST FAILED: DEUDA001_P1_D04_03 con referencia fija deben salir solo los borradores de 7 y 8 dias (6 dias, adjuntado y huerfano no).', 1;
    IF (SELECT TOP 1 idArchivoSoporte FROM (SELECT idArchivoSoporte, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) rn FROM #v WHERE idArchivoSoporte IN (@f7, @f8)) z ORDER BY rn) <> @f8
        THROW 57911, 'TEST FAILED: DEUDA001_P1_D04_03 el orden debe ser fechaRegistroUtc, id (el de 8 dias primero).', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_03_VENCIDOS_6_7_8_DIAS';

    -- ---- D04_04: sin fecha de referencia usa el instante actual (SYSUTCDATETIME)
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @maximoRegistros = 1000;
    IF NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @fN8) OR EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @fN6)
        THROW 57912, 'TEST FAILED: DEUDA001_P1_D04_04 con @fechaReferenciaUtc NULL se usa SYSUTCDATETIME(): 8 dias sale y 6 dias no.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_04_REFERENCIA_NULL';

    -- ---- D04_05: @maximoRegistros limita; 0 y 1001 y NULL-no aplica: THROW 51000 DBCODE=GEN_002
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = 1;
    IF (SELECT COUNT(*) FROM #v) <> 1 THROW 57913, 'TEST FAILED: DEUDA001_P1_D04_05 @maximoRegistros = 1 debe devolver una sola fila.', 1;
    DECLARE @lim INT;
    DECLARE limites CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (0), (1001), (-1)) x(v);
    OPEN limites; FETCH NEXT FROM limites INTO @lim;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @err = NULL; SET @msg = NULL;
        BEGIN TRY
            TRUNCATE TABLE #v;
            INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = @lim;
        END TRY
        BEGIN CATCH
            SET @err = ERROR_NUMBER(); SET @msg = ERROR_MESSAGE();
        END CATCH;
        IF @@TRANCOUNT = 0 THROW 57914, 'TEST FAILED: DEUDA001_P1_D04_05 el rechazo de @maximoRegistros dejo la transaccion cerrada.', 1;
        IF @err IS NULL OR @err <> 51000 OR @msg NOT LIKE N'%DBCODE=GEN[_]002|%'
            THROW 57915, 'TEST FAILED: DEUDA001_P1_D04_05 @maximoRegistros fuera de 1..1000 debe lanzar THROW 51000 con DBCODE=GEN_002.', 1;
        FETCH NEXT FROM limites INTO @lim;
    END
    CLOSE limites; DEALLOCATE limites;
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = 1000;
    IF NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f7) THROW 57916, 'TEST FAILED: DEUDA001_P1_D04_05 el limite 1000 es valido.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_05_MAXIMO_REGISTROS';

    -- ---- D04_06: el plazo lo gobierna el parametro ARCHIVO/DIAS_DEPURACION_BORRADOR (8 dias => el de 7 ya no sale)
    UPDATE dbo.CatalogoParametro SET valor = N'8' WHERE grupo = 'ARCHIVO' AND clave = 'DIAS_DEPURACION_BORRADOR';
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = 1000;
    IF EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f7) OR NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f8)
        THROW 57917, 'TEST FAILED: DEUDA001_P1_D04_06 con DIAS_DEPURACION_BORRADOR = 8 el de 7 dias no sale y el de 8 si.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'7' WHERE grupo = 'ARCHIVO' AND clave = 'DIAS_DEPURACION_BORRADOR';
    PRINT 'TEST_PASS:DEUDA001_P1_D04_06_PLAZO_POR_PARAMETRO';

    -- ---- D04_07: marcar no elegible (6 dias y adjuntado): estadoResultado = 0 con ARC_007 y sin cambios
    DECLARE @id UNIQUEIDENTIFIER;
    DECLARE noelegibles CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (@f6), (@fAdj)) x(v);
    OPEN noelegibles; FETCH NEXT FROM noelegibles INTO @id;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SELECT @cambioAntes = fechaCambioEstadoUtc FROM dbo.ArchivoSoporte WHERE id = @id;
        SET @corr = NEWID(); TRUNCATE TABLE #m;
        INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @id, @idCorrelacion = @corr, @fechaReferenciaUtc = @ref;
        IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ARC[_]007|%' AND LEN(mensajeUsuarioResultado) > 0)
            THROW 57920, 'TEST FAILED: DEUDA001_P1_D04_07 un soporte no vencido o adjuntado debe rechazarse con ARC_007 (tupla canonica con la correlacion).', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @id AND fechaCambioEstadoUtc = @cambioAntes AND estado IN ('DRAFT', 'ATTACHED'))
            THROW 57921, 'TEST FAILED: DEUDA001_P1_D04_07 el rechazo no debe cambiar el soporte.', 1;
        FETCH NEXT FROM noelegibles INTO @id;
    END
    CLOSE noelegibles; DEALLOCATE noelegibles;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo = 'ARC_007') OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_tecnico WHERE codigo = 'ARC_007')
        THROW 57922, 'TEST FAILED: DEUDA001_P1_D04_07 falta el mensaje ARC_007 (usuario y tecnico) en los catalogos.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_07_NO_ELEGIBLE_ARC_007';

    -- ---- D04_08: inexistente => 0 con el codigo de soporte inexistente (ARC_001 ya existente o ARC_006 nuevo)
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @corr, @idCorrelacion = @corr, @fechaReferenciaUtc = @ref;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 0
                   AND (mensajeTecnicoResultado LIKE N'DBCODE=ARC[_]001|%' OR mensajeTecnicoResultado LIKE N'DBCODE=ARC[_]006|%'))
        THROW 57923, 'TEST FAILED: DEUDA001_P1_D04_08 un soporte inexistente devuelve estadoResultado = 0 con ARC_001 o ARC_006.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_08_INEXISTENTE';

    -- ---- D04_09: marcar vencido => ORPHAN con fechaCambioEstadoUtc nueva; repetir es idempotente (exito sin cambios)
    SELECT @cambioAntes = fechaCambioEstadoUtc FROM dbo.ArchivoSoporte WHERE id = @f8;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @f8, @idCorrelacion = @corr, @fechaReferenciaUtc = @ref;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1)
        THROW 57924, 'TEST FAILED: DEUDA001_P1_D04_09 marcar un borrador vencido debe tener exito.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @f8 AND estado = 'ORPHAN' AND solicitudRevisionAsistencia IS NULL AND fechaCambioEstadoUtc > @cambioAntes)
        THROW 57925, 'TEST FAILED: DEUDA001_P1_D04_09 el soporte debe quedar ORPHAN con fechaCambioEstadoUtc actualizada.', 1;
    SELECT @cambioAntes = fechaCambioEstadoUtc FROM dbo.ArchivoSoporte WHERE id = @f8;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @f8, @idCorrelacion = @corr, @fechaReferenciaUtc = @ref;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1)
       OR NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @f8 AND estado = 'ORPHAN' AND fechaCambioEstadoUtc = @cambioAntes)
        THROW 57926, 'TEST FAILED: DEUDA001_P1_D04_09 marcar un huerfano de nuevo es idempotente: exito y sin cambios.', 1;
    -- el huerfano ya no vuelve a salir en la consulta
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @corr, @fechaReferenciaUtc = @ref, @maximoRegistros = 1000;
    IF EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @f8) THROW 57927, 'TEST FAILED: DEUDA001_P1_D04_09 un soporte ya huerfano no debe volver a salir como vencido.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_09_MARCAR_IDEMPOTENTE';

    -- ---- D04_10: sin fecha de referencia marca con el instante actual (8 dias relativos a ahora)
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @fN8, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1) OR NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @fN8 AND estado = 'ORPHAN')
        THROW 57928, 'TEST FAILED: DEUDA001_P1_D04_10 sin referencia debe marcar el borrador de 8 dias relativo a ahora.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_D04_10_MARCAR_REFERENCIA_NULL';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @m NVARCHAR(2048) = ERROR_MESSAGE(); THROW 57999, @m, 1;
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id IN (@f6, @f7, @f8, @fAdj, @fOrf, @fN8, @fN6))
    THROW 57998, 'TEST FAILED: DEUDA001_P1_D04 la prueba debe revertir sus filas.', 1;
DROP TABLE #v; DROP TABLE #m;
PRINT 'TEST END: test_deuda001_p1_d04_depuracion_soportes';
GO
