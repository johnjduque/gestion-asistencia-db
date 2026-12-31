USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-002 C / TD-130: reintento por BD del borrado del objeto de un soporte huerfano.
--   dbo.ArchivoSoporte.fechaBorradoObjetoUtc DATETIME2(7) NULL: instante en que el servidor confirmo el borrado del objeto en el almacenamiento.
--     Solo puede tener valor un soporte huerfano (CK_ArchivoSoporte_BorradoObjeto).
--   dbo.usp_consultar_soportes_huerfanos_pendientes_borrado(@idCorrelacion, @maximoRegistros = 100)
--       READ_QUERY_RESULTSET de sistema: idArchivoSoporte, usuarioPropietario, fechaCambioEstadoUtc. Huerfanos sin marca de borrado,
--       del mas antiguo al mas reciente (fechaCambioEstadoUtc, id). @maximoRegistros fuera de 1..1000 => THROW 51000 con DBCODE=GEN_002.
--   dbo.usp_marcar_objeto_soporte_borrado(@idArchivoSoporte, @idCorrelacion)
--       comando canonico de 4 columnas; idempotente; inexistente => 0 con ARC_001; no huerfano => 0 con ARC_008 (mensaje nuevo).
-- Todo dentro de UNA transaccion que se revierte.
-- ============================================================================
PRINT 'TEST START: test_deuda002_c_td130_objeto_borrado';
GO

DECLARE @owner UNIQUEIDENTIFIER;
SELECT TOP 1 @owner = e.usuario
FROM dbo.uv_estudiante_grupo x INNER JOIN dbo.Estudiante e ON e.id = x.idEstudiante
WHERE x.codigoEstadoEstudiante = 'A' ORDER BY x.id;
IF @owner IS NULL THROW 58000, 'TEST FAILED: DEUDA002_C_TD130 fixture missing (seed data).', 1;

-- 01: estructura
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.ArchivoSoporte') AND name = N'fechaBorradoObjetoUtc'
               AND system_type_id = TYPE_ID(N'datetime2') AND scale = 7 AND is_nullable = 1)
    THROW 58001, 'TEST FAILED: DEUDA002_C_TD130_01 falta dbo.ArchivoSoporte.fechaBorradoObjetoUtc DATETIME2(7) NULL.', 1;
IF OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado', N'P') IS NULL OR OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado', N'P') IS NULL
    THROW 58002, 'TEST FAILED: DEUDA002_C_TD130_01 deben existir usp_consultar_soportes_huerfanos_pendientes_borrado y usp_marcar_objeto_soporte_borrado.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado')) LIKE N'%''DRAFT''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado')) LIKE N'%''ORPHAN''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado')) LIKE N'%''DRAFT''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado')) LIKE N'%''ORPHAN''%'
    THROW 58003, 'TEST FAILED: DEUDA002_C_TD130_01 los SP no deben llevar los literales DRAFT ni ORPHAN (se leen de ARCHIVO/ESTADO_BORRADOR y ARCHIVO/ESTADO_HUERFANO).', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado')) NOT LIKE N'%UPDLOCK%HOLDLOCK%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado')) NOT LIKE N'%SET XACT_ABORT ON%'
    THROW 58004, 'TEST FAILED: DEUDA002_C_TD130_01 usp_marcar_objeto_soporte_borrado debe usar UPDLOCK, HOLDLOCK y SET XACT_ABORT ON.', 1;
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.ArchivoSoporte') AND name = N'CK_ArchivoSoporte_BorradoObjeto')
    THROW 58005, 'TEST FAILED: DEUDA002_C_TD130_01 falta CK_ArchivoSoporte_BorradoObjeto.', 1;
PRINT 'TEST_PASS:DEUDA002_C_TD130_01_ESTRUCTURA';

-- 02: resultset describible por sp_describe_first_result_set (consumo JPA)
IF (SELECT COUNT(*) FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado'), 0)
    WHERE error_number IS NULL) <> 3
   OR NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado'), 0)
                  WHERE column_ordinal = 1 AND name = N'idArchivoSoporte')
   OR NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado'), 0)
                  WHERE column_ordinal = 2 AND name = N'usuarioPropietario')
   OR NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado'), 0)
                  WHERE column_ordinal = 3 AND name = N'fechaCambioEstadoUtc')
    THROW 58006, 'TEST FAILED: DEUDA002_C_TD130_02 el resultset debe ser describible: idArchivoSoporte, usuarioPropietario, fechaCambioEstadoUtc.', 1;
PRINT 'TEST_PASS:DEUDA002_C_TD130_02_RESULTSET_DESCRIBIBLE';
GO

DECLARE @owner UNIQUEIDENTIFIER, @eg UNIQUEIDENTIFIER, @grupo UNIQUEIDENTIFIER, @estadoSolicitud UNIQUEIDENTIFIER;
SELECT TOP 1 @owner = e.usuario, @eg = x.id, @grupo = x.idGrupo
FROM dbo.uv_estudiante_grupo x INNER JOIN dbo.Estudiante e ON e.id = x.idEstudiante
WHERE x.codigoEstadoEstudiante = 'A' ORDER BY x.id;
SELECT TOP 1 @estadoSolicitud = id FROM dbo.Estado ORDER BY id;
DECLARE @sha CHAR(64) = LOWER(CONVERT(CHAR(64), HASHBYTES('SHA2_256', 'deuda002-c-td130'), 2));
DECLARE @ref DATETIME2(7) = '2026-12-01T12:00:00';
DECLARE @oA UNIQUEIDENTIFIER = NEWID(), @oB UNIQUEIDENTIFIER = NEWID(), @oC UNIQUEIDENTIFIER = NEWID(), @oMarcado UNIQUEIDENTIFIER = NEWID();
DECLARE @dr UNIQUEIDENTIFIER = NEWID(), @adj UNIQUEIDENTIFIER = NEWID(), @dv UNIQUEIDENTIFIER = NEWID();
DECLARE @sesion UNIQUEIDENTIFIER = NEWID(), @asis UNIQUEIDENTIFIER = NEWID(), @sol UNIQUEIDENTIFIER = NEWID();
DECLARE @numero INT = 1 + (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @grupo);
DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @err INT, @msg NVARCHAR(2048), @n INT, @marcaAntes DATETIME2(7), @cambioAntes DATETIME2(7);
CREATE TABLE #v (idArchivoSoporte UNIQUEIDENTIFIER, usuarioPropietario UNIQUEIDENTIFIER, fechaCambioEstadoUtc DATETIME2(7));
CREATE TABLE #m (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);

BEGIN TRANSACTION;
BEGIN TRY
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin)
    VALUES (@sesion, N'QA TD130', @numero, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @grupo, '2026-11-20T15:00:00', '2026-11-20T16:00:00');
    INSERT dbo.Asistencia (id, estudianteGrupo, sesion) VALUES (@asis, @eg, @sesion);
    INSERT dbo.SolicitudRevisionAsistencia (id, nombre, asistencia, fecha, estado, justificacionSolicitud, justificacionRespuesta)
    VALUES (@sol, N'QA TD130', @asis, '2026-11-20', @estadoSolicitud, 'QA TD130', '');

    -- Tres huerfanos pendientes (A el mas antiguo, B y C), uno ya marcado, un borrador y un adjuntado
    INSERT dbo.ArchivoSoporte (id, usuarioPropietario, solicitudRevisionAsistencia, nombreOriginal, tipoContenido, tamanioBytes, checksumSha256, estado,
        fechaRegistroUtc, fechaAdjuncionUtc, fechaCambioEstadoUtc, idCorrelacionRegistro, idCorrelacionAdjuncion, fechaBorradoObjetoUtc)
    VALUES
      (@oA,       @owner, NULL, N'oa.pdf', 'application/pdf', 10, @sha, 'ORPHAN',   DATEADD(DAY, -12, @ref), NULL, DATEADD(DAY, -5, @ref), NEWID(), NULL, NULL),
      (@oB,       @owner, NULL, N'ob.pdf', 'application/pdf', 10, @sha, 'ORPHAN',   DATEADD(DAY, -12, @ref), NULL, DATEADD(DAY, -4, @ref), NEWID(), NULL, NULL),
      (@oC,       @owner, NULL, N'oc.pdf', 'application/pdf', 10, @sha, 'ORPHAN',   DATEADD(DAY, -12, @ref), NULL, DATEADD(DAY, -3, @ref), NEWID(), NULL, NULL),
      (@oMarcado, @owner, NULL, N'om.pdf', 'application/pdf', 10, @sha, 'ORPHAN',   DATEADD(DAY, -12, @ref), NULL, DATEADD(DAY, -6, @ref), NEWID(), NULL, DATEADD(DAY, -5, @ref)),
      (@dr,       @owner, NULL, N'dr.pdf', 'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -12, @ref), NULL, DATEADD(DAY, -12, @ref), NEWID(), NULL, NULL),
      (@adj,      @owner, @sol,  N'ad.pdf', 'application/pdf', 10, @sha, 'ATTACHED', DATEADD(DAY, -12, @ref), DATEADD(DAY, -7, @ref), DATEADD(DAY, -7, @ref), NEWID(), NEWID(), NULL),
      (@dv,       @owner, NULL, N'dv.pdf', 'application/pdf', 10, @sha, 'DRAFT',    DATEADD(DAY, -20, @ref), NULL, DATEADD(DAY, -20, @ref), NEWID(), NULL, NULL);

    -- ---- 03: la consulta devuelve solo huerfanos sin marca, del cambio de estado mas antiguo al mas reciente
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = 1000;
    IF EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte IN (@oMarcado, @dr, @adj, @dv))
        THROW 58010, 'TEST FAILED: DEUDA002_C_TD130_03 no deben salir huerfanos ya marcados, borradores ni adjuntados.', 1;
    IF (SELECT COUNT(*) FROM #v WHERE idArchivoSoporte IN (@oA, @oB, @oC)) <> 3
       OR NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @oA AND usuarioPropietario = @owner AND fechaCambioEstadoUtc = DATEADD(DAY, -5, @ref))
        THROW 58011, 'TEST FAILED: DEUDA002_C_TD130_03 los tres huerfanos pendientes deben salir con propietario y fechaCambioEstadoUtc.', 1;
    IF (SELECT TOP 1 idArchivoSoporte FROM (SELECT idArchivoSoporte, ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) rn FROM #v WHERE idArchivoSoporte IN (@oA, @oB, @oC)) z ORDER BY rn) <> @oA
        THROW 58012, 'TEST FAILED: DEUDA002_C_TD130_03 el orden debe ser fechaCambioEstadoUtc, id (A primero).', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_03_CONSULTA_PENDIENTES';

    -- ---- 04: tope y rechazo de @maximoRegistros (THROW 51000 con DBCODE=GEN_002)
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = 1;
    IF (SELECT COUNT(*) FROM #v) <> 1 THROW 58013, 'TEST FAILED: DEUDA002_C_TD130_04 @maximoRegistros = 1 debe devolver una sola fila.', 1;
    DECLARE @lim INT;
    DECLARE limites CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (0), (1001), (-1)) x(v);
    OPEN limites; FETCH NEXT FROM limites INTO @lim;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @err = NULL; SET @msg = NULL;
        BEGIN TRY
            TRUNCATE TABLE #v;
            INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = @lim;
        END TRY
        BEGIN CATCH
            SET @err = ERROR_NUMBER(); SET @msg = ERROR_MESSAGE();
        END CATCH;
        IF @@TRANCOUNT = 0 THROW 58014, 'TEST FAILED: DEUDA002_C_TD130_04 el rechazo de @maximoRegistros dejo la transaccion cerrada.', 1;
        IF @err IS NULL OR @err <> 51000 OR @msg NOT LIKE N'%DBCODE=GEN[_]002|%'
            THROW 58015, 'TEST FAILED: DEUDA002_C_TD130_04 @maximoRegistros fuera de 1..1000 debe lanzar THROW 51000 con DBCODE=GEN_002.', 1;
        FETCH NEXT FROM limites INTO @lim;
    END
    CLOSE limites; DEALLOCATE limites;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_04_TOPE_Y_RECHAZO';

    -- ---- 05: marcar un huerfano pendiente: pone la marca, no cambia estado ni fechaCambioEstadoUtc y sale de la consulta
    SELECT @cambioAntes = fechaCambioEstadoUtc FROM dbo.ArchivoSoporte WHERE id = @oA;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @oA, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1 AND LEN(mensajeUsuarioResultado) > 0)
        THROW 58016, 'TEST FAILED: DEUDA002_C_TD130_05 marcar un huerfano pendiente debe tener exito (tupla canonica con la correlacion).', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @oA AND estado = 'ORPHAN' AND fechaCambioEstadoUtc = @cambioAntes
                   AND fechaBorradoObjetoUtc IS NOT NULL AND fechaBorradoObjetoUtc <= SYSUTCDATETIME() AND fechaBorradoObjetoUtc > DATEADD(MINUTE, -5, SYSUTCDATETIME()))
        THROW 58017, 'TEST FAILED: DEUDA002_C_TD130_05 el soporte debe quedar con fechaBorradoObjetoUtc (UTC actual) y sin otros cambios.', 1;
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = 1000;
    IF EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @oA) OR NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @oB)
        THROW 58018, 'TEST FAILED: DEUDA002_C_TD130_05 el marcado sale de la consulta y los demas siguen pendientes.', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_05_MARCAR';

    -- ---- 06: idempotente: repetir es exito sin cambiar la marca
    SELECT @marcaAntes = fechaBorradoObjetoUtc FROM dbo.ArchivoSoporte WHERE id = @oA;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @oA, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1)
       OR NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @oA AND fechaBorradoObjetoUtc = @marcaAntes)
        THROW 58019, 'TEST FAILED: DEUDA002_C_TD130_06 marcar de nuevo es idempotente: exito y la marca original no cambia.', 1;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @oMarcado, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 1)
       OR NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @oMarcado AND fechaBorradoObjetoUtc = DATEADD(DAY, -5, @ref))
        THROW 58020, 'TEST FAILED: DEUDA002_C_TD130_06 un soporte ya marcado antes conserva su marca.', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_06_IDEMPOTENTE';

    -- ---- 07: no huerfano (borrador o adjuntado) => 0 con ARC_008 y sin cambios; inexistente => 0 con ARC_001
    DECLARE @id UNIQUEIDENTIFIER;
    DECLARE noelegibles CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (@dr), (@adj)) x(v);
    OPEN noelegibles; FETCH NEXT FROM noelegibles INTO @id;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SELECT @cambioAntes = fechaCambioEstadoUtc FROM dbo.ArchivoSoporte WHERE id = @id;
        SET @corr = NEWID(); TRUNCATE TABLE #m;
        INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @id, @idCorrelacion = @corr;
        IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ARC[_]008|%' AND LEN(mensajeUsuarioResultado) > 0)
            THROW 58021, 'TEST FAILED: DEUDA002_C_TD130_07 un soporte no huerfano debe rechazarse con ARC_008.', 1;
        IF NOT EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id = @id AND fechaCambioEstadoUtc = @cambioAntes AND fechaBorradoObjetoUtc IS NULL)
            THROW 58022, 'TEST FAILED: DEUDA002_C_TD130_07 el rechazo no debe cambiar el soporte.', 1;
        FETCH NEXT FROM noelegibles INTO @id;
    END
    CLOSE noelegibles; DEALLOCATE noelegibles;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @corr, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE idCorrelacion = @corr AND estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=ARC[_]001|%')
        THROW 58023, 'TEST FAILED: DEUDA002_C_TD130_07 un soporte inexistente devuelve estadoResultado = 0 con ARC_001.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_usuario WHERE codigo = 'ARC_008') OR NOT EXISTS (SELECT 1 FROM dbo.uv_mensaje_tecnico WHERE codigo = 'ARC_008')
        THROW 58024, 'TEST FAILED: DEUDA002_C_TD130_07 falta el mensaje ARC_008 (usuario y tecnico) en los catalogos.', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_07_RECHAZOS_ARC_008_ARC_001';

    -- ---- 08: la marca solo es valida en un huerfano (CK_ArchivoSoporte_BorradoObjeto)
    SET @err = NULL;
    BEGIN TRY
        UPDATE dbo.ArchivoSoporte SET fechaBorradoObjetoUtc = SYSUTCDATETIME() WHERE id = @dr;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_NUMBER();
    END CATCH;
    IF @@TRANCOUNT = 0 THROW 58025, 'TEST FAILED: DEUDA002_C_TD130_08 la violacion del CK dejo la transaccion cerrada.', 1;
    IF @err IS NULL OR @err <> 547 THROW 58026, 'TEST FAILED: DEUDA002_C_TD130_08 un borrador con fechaBorradoObjetoUtc debe violar CK_ArchivoSoporte_BorradoObjeto (547).', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_08_CK_SOLO_HUERFANO';

    -- ---- 09: flujo completo: borrador vencido => huerfano (P1) => pendiente de borrado => marcado
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @dv, @idCorrelacion = @corr, @fechaReferenciaUtc = @ref;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE estadoResultado = 1) THROW 58027, 'TEST FAILED: DEUDA002_C_TD130_09 el borrador vencido debe pasar a huerfano.', 1;
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = 1000;
    IF NOT EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @dv) THROW 58028, 'TEST FAILED: DEUDA002_C_TD130_09 el recien huerfano debe quedar pendiente de borrado.', 1;
    SET @corr = NEWID(); TRUNCATE TABLE #m;
    INSERT INTO #m EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @dv, @idCorrelacion = @corr;
    TRUNCATE TABLE #v;
    INSERT INTO #v EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @corr, @maximoRegistros = 1000;
    IF NOT EXISTS (SELECT 1 FROM #m WHERE estadoResultado = 1) OR EXISTS (SELECT 1 FROM #v WHERE idArchivoSoporte = @dv)
        THROW 58029, 'TEST FAILED: DEUDA002_C_TD130_09 tras marcar el borrado el soporte deja de estar pendiente.', 1;
    PRINT 'TEST_PASS:DEUDA002_C_TD130_09_FLUJO_COMPLETO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @mt NVARCHAR(2048) = ERROR_MESSAGE(); THROW 58099, @mt, 1;
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF EXISTS (SELECT 1 FROM dbo.ArchivoSoporte WHERE id IN (@oA, @oB, @oC, @oMarcado, @dr, @adj, @dv))
    THROW 58098, 'TEST FAILED: DEUDA002_C_TD130 la prueba debe revertir sus filas.', 1;
DROP TABLE #v; DROP TABLE #m;
GO

-- ---- 10 (migracion 152): el rol de la aplicacion ejecuta los cuatro SP de la depuracion. Permiso directo del rol y ejecucion real como
--      miembro suyo; usuario temporal dentro de una transaccion revertida.
DECLARE @sinPermiso NVARCHAR(1000) = (
    SELECT STRING_AGG(s.nombre, N', ')
    FROM (VALUES (N'usp_consultar_soportes_borrador_vencidos'), (N'usp_marcar_soporte_huerfano'),
                 (N'usp_consultar_soportes_huerfanos_pendientes_borrado'), (N'usp_marcar_objeto_soporte_borrado')) s(nombre)
    WHERE NOT EXISTS (SELECT 1 FROM sys.database_permissions p
                      WHERE p.class = 1 AND p.major_id = OBJECT_ID(N'dbo.' + s.nombre) AND p.type = 'EX' AND p.state = 'G'
                        AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')));
IF @sinPermiso IS NOT NULL
BEGIN
    DECLARE @mp NVARCHAR(2048) = N'TEST FAILED: DEUDA002_C_TD130_10 rol_asistencias_runtime no tiene EXECUTE en ' + @sinPermiso
        + N' (schema/security/rol_asistencias_runtime_depuracion_soportes.sql, migracion 152).';
    THROW 58030, @mp, 1;
END

DECLARE @c10 UNIQUEIDENTIFIER = NEWID(), @inexistente UNIQUEIDENTIFIER = NEWID(), @e10 NVARCHAR(2048);
CREATE TABLE #r10 (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);
CREATE TABLE #v10 (idArchivoSoporte UNIQUEIDENTIFIER, usuarioPropietario UNIQUEIDENTIFIER, fecha DATETIME2(7));
BEGIN TRANSACTION;
CREATE USER [td130_runtime_tmp] WITHOUT LOGIN;
ALTER ROLE [rol_asistencias_runtime] ADD MEMBER [td130_runtime_tmp];
EXECUTE AS USER = 'td130_runtime_tmp';
BEGIN TRY
    INSERT INTO #v10 EXEC dbo.usp_consultar_soportes_borrador_vencidos @idCorrelacion = @c10, @maximoRegistros = 1;
    INSERT INTO #v10 EXEC dbo.usp_consultar_soportes_huerfanos_pendientes_borrado @idCorrelacion = @c10, @maximoRegistros = 1;
    INSERT INTO #r10 EXEC dbo.usp_marcar_soporte_huerfano @idArchivoSoporte = @inexistente, @idCorrelacion = @c10;
    INSERT INTO #r10 EXEC dbo.usp_marcar_objeto_soporte_borrado @idArchivoSoporte = @inexistente, @idCorrelacion = @c10;
END TRY
BEGIN CATCH
    SET @e10 = CONCAT(ERROR_NUMBER(), N' ', ERROR_MESSAGE());
END CATCH;
REVERT;
DECLARE @n10 INT = (SELECT COUNT(*) FROM #r10 WHERE estadoResultado = 0);
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @e10 IS NOT NULL OR @n10 <> 2
BEGIN
    DECLARE @me NVARCHAR(2048) = CONCAT(N'TEST FAILED: DEUDA002_C_TD130_10 el rol de la aplicacion no pudo ejecutar la depuracion: ', @e10, N' (respuestas ', @n10, N' de 2).');
    THROW 58031, @me, 1;
END
IF DATABASE_PRINCIPAL_ID(N'td130_runtime_tmp') IS NOT NULL THROW 58032, 'TEST FAILED: DEUDA002_C_TD130_10 la prueba debe revertir su usuario temporal.', 1;
DROP TABLE #r10; DROP TABLE #v10;
PRINT 'TEST_PASS:DEUDA002_C_TD130_10_PERMISOS_ROL_RUNTIME';
PRINT 'TEST END: test_deuda002_c_td130_objeto_borrado';
GO
