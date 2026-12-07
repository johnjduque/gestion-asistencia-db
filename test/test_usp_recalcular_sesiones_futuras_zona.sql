-- ============================================================================
-- Pruebas de dbo.usp_recalcular_sesiones_futuras_zona y dbo.SesionHorarioLocal (UTC-ZONA-001, 2026-12-06)
--   UTCZ_S01_CAPTURA_HORA_LOCAL         una sesion futura en UTC confirmado guarda su hora local y la zona IANA/SQL Server
--   UTCZ_S02_SIN_CAMBIO_NO_RECALCULA     una segunda pasada sin cambio de reglas no toca dbo.Sesion ni devuelve filas
--   UTCZ_S03_CAMBIO_REGLAS_RECALCULA     si la zona guardada da otro instante (reglas nuevas), dbo.Sesion se recalcula,
--                                        conserva procedenciaTemporal, deja auditoria y devuelve la fila
--   UTCZ_S04_REPROGRAMADA_SE_RECAPTURA   una sesion reprogramada por otro flujo no se revierte: se vuelve a capturar
--   UTCZ_S05_EXCLUIDAS                   pasada, sin zona (v1), cancelada o con toma: no se capturan
--   UTCZ_S06_HORA_INEXISTENTE_SE_OMITE   si la hora local cae en un salto de reloj de su zona, la sesion no se mueve
--   UTCZ_S07_ZONA_INVALIDA_GEN_001       zona SQL Server invalida: THROW DBCODE=GEN_001 y sin escrituras
--   UTCZ_S08_SAVEPOINT_LLAMADOR          con transaccion del llamador usa savepoint y no la cierra
--   UTCZ_S09_PERMISOS_RUNTIME            EXECUTE al rol runtime; DML sobre la tabla y SELECT sobre la vista negados
-- Cada escenario corre en una transaccion que se revierte (sin datos basura).
-- ============================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('tempdb..#utczCtx') IS NOT NULL DROP TABLE #utczCtx;
CREATE TABLE #utczCtx (idGrupo UNIQUEIDENTIFIER NOT NULL, idUsuario UNIQUEIDENTIFIER NOT NULL);
INSERT INTO #utczCtx (idGrupo, idUsuario)
SELECT TOP 1 g.id, (SELECT TOP 1 u.id FROM dbo.Usuario u ORDER BY u.id) FROM dbo.Grupo g ORDER BY g.id;
IF NOT EXISTS (SELECT 1 FROM #utczCtx)
    THROW 53901, 'TEST FAILED: UTCZ fixture sin grupo semilla.', 1;
GO

IF OBJECT_ID('tempdb..#utczRes') IS NOT NULL DROP TABLE #utczRes;
CREATE TABLE #utczRes (idSesion UNIQUEIDENTIFIER, idGrupo UNIQUEIDENTIFIER, inicioAnterior DATETIME2(7), finAnterior DATETIME2(7),
                       inicio DATETIME2(7), fin DATETIME2(7));
GO

-- UTCZ_S01 + S02 + S03
BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @g UNIQUEIDENTIFIER = (SELECT idGrupo FROM #utczCtx);
    DECLARE @s UNIQUEIDENTIFIER = NEWID();
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    -- 2027-03-15 14:00Z = 09:00 en Bogota (SA Pacific Standard Time, UTC-5 sin horario de verano)
    INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@s, N'UTCZ S1', 9901, N'UTCZ-9901', 1, @g, '2027-03-15T14:00:00', '2027-03-15T16:00:00', N'UTC_V2');

    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = @c;

    IF NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_horario_local h
                   WHERE h.idSesion = @s AND h.fechaHoraInicioLocal = '2027-03-15T09:00:00' AND h.fechaHoraFinLocal = '2027-03-15T11:00:00'
                     AND h.zonaHorariaIana = N'America/Bogota' AND h.zonaHorariaSqlServer = N'SA Pacific Standard Time'
                     AND h.fechaHoraInicioUtcVigente = '2027-03-15T14:00:00' AND h.idCorrelacion = @c AND h.fechaRecalculoUtc IS NULL)
        THROW 53902, 'TEST FAILED: UTCZ_S01_CAPTURA_HORA_LOCAL', 1;
    IF EXISTS (SELECT 1 FROM #utczRes WHERE idSesion = @s)
        THROW 53903, 'TEST FAILED: UTCZ_S01_CAPTURA_HORA_LOCAL (la captura no debe recalcular)', 1;
    PRINT 'TEST_PASS:UTCZ_S01_CAPTURA_HORA_LOCAL';

    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = @c;
    IF EXISTS (SELECT 1 FROM #utczRes WHERE idSesion = @s)
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s AND fechaHoraInicio = '2027-03-15T14:00:00' AND fechaHoraFin = '2027-03-15T16:00:00')
        THROW 53904, 'TEST FAILED: UTCZ_S02_SIN_CAMBIO_NO_RECALCULA', 1;
    PRINT 'TEST_PASS:UTCZ_S02_SIN_CAMBIO_NO_RECALCULA';

    -- Reglas nuevas simuladas: la misma hora local 09:00 ahora se interpreta con una zona de otro desfase (UTC-4 en marzo).
    UPDATE dbo.SesionHorarioLocal SET zonaHorariaSqlServer = N'Eastern Standard Time' WHERE sesion = @s;
    DECLARE @c3 UNIQUEIDENTIFIER = NEWID();
    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = @c3;
    IF NOT EXISTS (SELECT 1 FROM #utczRes WHERE idSesion = @s AND idGrupo = @g AND inicioAnterior = '2027-03-15T14:00:00'
                                              AND inicio = '2027-03-15T13:00:00' AND fin = '2027-03-15T15:00:00')
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s AND fechaHoraInicio = '2027-03-15T13:00:00'
                                                 AND fechaHoraFin = '2027-03-15T15:00:00' AND procedenciaTemporal = N'UTC_V2')
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_horario_local WHERE idSesion = @s AND fechaHoraInicioUtcVigente = '2027-03-15T13:00:00'
                                                                   AND fechaHoraInicioLocal = '2027-03-15T09:00:00' AND fechaRecalculoUtc IS NOT NULL)
       OR NOT EXISTS (SELECT 1 FROM dbo.AuditoriaEvento WHERE action = 'SESION_RECALCULADA_ZONA' AND resourceId = CONVERT(NVARCHAR(36), @s)
                                                          AND correlationId = @c3 AND actorType = 'SYSTEM')
        THROW 53905, 'TEST FAILED: UTCZ_S03_CAMBIO_REGLAS_RECALCULA', 1;
    PRINT 'TEST_PASS:UTCZ_S03_CAMBIO_REGLAS_RECALCULA';
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- UTCZ_S04
BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @g UNIQUEIDENTIFIER = (SELECT idGrupo FROM #utczCtx);
    DECLARE @s UNIQUEIDENTIFIER = NEWID();
    INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@s, N'UTCZ S4', 9904, N'UTCZ-9904', 1, @g, '2027-04-05T13:00:00', '2027-04-05T15:00:00', N'UTC_V2');
    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;

    -- Otro flujo la reprograma a las 10:00 Bogota (15:00Z)
    UPDATE dbo.Sesion SET fechaHoraInicio = '2027-04-05T15:00:00', fechaHoraFin = '2027-04-05T17:00:00', procedenciaTemporal = N'UTC_V2'
    WHERE id = @s;
    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
    IF EXISTS (SELECT 1 FROM #utczRes WHERE idSesion = @s)
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s AND fechaHoraInicio = '2027-04-05T15:00:00')
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_horario_local WHERE idSesion = @s AND fechaHoraInicioLocal = '2027-04-05T10:00:00'
                                                                   AND fechaHoraInicioUtcVigente = '2027-04-05T15:00:00')
        THROW 53906, 'TEST FAILED: UTCZ_S04_REPROGRAMADA_SE_RECAPTURA', 1;
    PRINT 'TEST_PASS:UTCZ_S04_REPROGRAMADA_SE_RECAPTURA';
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- UTCZ_S05
BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @g UNIQUEIDENTIFIER = (SELECT idGrupo FROM #utczCtx);
    DECLARE @u UNIQUEIDENTIFIER = (SELECT idUsuario FROM #utczCtx);
    DECLARE @pasada UNIQUEIDENTIFIER = NEWID();
    DECLARE @v1 UNIQUEIDENTIFIER = NEWID();
    DECLARE @cancelada UNIQUEIDENTIFIER = NEWID();
    DECLARE @conToma UNIQUEIDENTIFIER = NEWID();
    INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal) VALUES
        (@pasada, N'UTCZ S5a', 9951, N'UTCZ-9951', 1, @g, DATEADD(DAY, -2, SYSUTCDATETIME()), DATEADD(HOUR, -46, SYSUTCDATETIME()), N'UTC_V2'),
        (@v1, N'UTCZ S5b', 9952, N'UTCZ-9952', 1, @g, '2027-05-03T13:00:00', '2027-05-03T15:00:00', NULL),
        (@cancelada, N'UTCZ S5c', 9953, N'UTCZ-9953', 1, @g, '2027-05-04T13:00:00', '2027-05-04T15:00:00', N'UTC_V2'),
        (@conToma, N'UTCZ S5d', 9954, N'UTCZ-9954', 1, @g, '2027-05-05T13:00:00', '2027-05-05T15:00:00', N'UTC_V2');
    INSERT INTO dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, usuarioEjecutor, idCorrelacion)
    SELECT @cancelada, (SELECT TOP 1 id FROM dbo.TipoCancelacionSesion ORDER BY id), N'Prueba UTCZ', @u, NEWID();
    INSERT INTO dbo.TomaAsistencia (sesion, numero, modo, estado, fechaAperturaUtc, idCorrelacionApertura)
    SELECT @conToma, 1, (SELECT TOP 1 id FROM dbo.ModoTomaAsistencia ORDER BY id), (SELECT TOP 1 id FROM dbo.EstadoTomaAsistencia WHERE estaAbierta = 0),
           SYSUTCDATETIME(), NEWID();

    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
    IF EXISTS (SELECT 1 FROM dbo.uv_sesion_horario_local WHERE idSesion IN (@pasada, @v1, @cancelada, @conToma))
        THROW 53907, 'TEST FAILED: UTCZ_S05_EXCLUIDAS', 1;
    PRINT 'TEST_PASS:UTCZ_S05_EXCLUIDAS';
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- UTCZ_S06: en Pacific Standard Time el 2027-03-14 el reloj salta de 02:00 a 03:00; las 02:30 locales no existen.
BEGIN TRANSACTION;
BEGIN TRY
    DECLARE @g UNIQUEIDENTIFIER = (SELECT idGrupo FROM #utczCtx);
    DECLARE @s UNIQUEIDENTIFIER = NEWID();
    INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@s, N'UTCZ S6', 9906, N'UTCZ-9906', 1, @g, '2027-03-14T07:30:00', '2027-03-14T09:30:00', N'UTC_GENERADOR');
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
    UPDATE dbo.SesionHorarioLocal
    SET zonaHorariaSqlServer = N'Pacific Standard Time', fechaHoraInicioLocal = '2027-03-14T02:30:00', fechaHoraFinLocal = '2027-03-14T04:30:00'
    WHERE sesion = @s;
    DELETE FROM #utczRes;
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
    IF EXISTS (SELECT 1 FROM #utczRes WHERE idSesion = @s)
       OR NOT EXISTS (SELECT 1 FROM dbo.Sesion WHERE id = @s AND fechaHoraInicio = '2027-03-14T07:30:00' AND procedenciaTemporal = N'UTC_GENERADOR')
        THROW 53908, 'TEST FAILED: UTCZ_S06_HORA_INEXISTENTE_SE_OMITE', 1;
    PRINT 'TEST_PASS:UTCZ_S06_HORA_INEXISTENTE_SE_OMITE';
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- UTCZ_S07
DECLARE @mensaje NVARCHAR(4000);
DECLARE @capturadas INT;
BEGIN TRANSACTION;
DECLARE @g UNIQUEIDENTIFIER = (SELECT idGrupo FROM #utczCtx);
DECLARE @s UNIQUEIDENTIFIER = NEWID();
INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
VALUES (@s, N'UTCZ S7', 9907, N'UTCZ-9907', 1, @g, '2027-06-01T13:00:00', '2027-06-01T15:00:00', N'UTC_V2');
UPDATE dbo.CatalogoParametro SET valor = N'Zona/Inexistente' WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER';
BEGIN TRY
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
END TRY
BEGIN CATCH
    SET @mensaje = ERROR_MESSAGE();
END CATCH;
SET @capturadas = (SELECT COUNT(*) FROM dbo.uv_sesion_horario_local WHERE idSesion = @s);
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @mensaje IS NULL OR @mensaje NOT LIKE N'DBCODE=GEN[_]001|UTC_ZONA_001_PARAMETRO_INVALIDO%' OR @capturadas <> 0
    THROW 53909, 'TEST FAILED: UTCZ_S07_ZONA_INVALIDA_GEN_001', 1;
PRINT 'TEST_PASS:UTCZ_S07_ZONA_INVALIDA_GEN_001';
GO

-- UTCZ_S08
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO #utczRes EXEC dbo.usp_recalcular_sesiones_futuras_zona @idCorrelacion = NULL;
    IF @@TRANCOUNT <> 1 OR XACT_STATE() <> 1
        THROW 53910, 'TEST FAILED: UTCZ_S08_SAVEPOINT_LLAMADOR', 1;
    PRINT 'TEST_PASS:UTCZ_S08_SAVEPOINT_LLAMADOR';
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- UTCZ_S09
IF NOT EXISTS (SELECT 1 FROM sys.database_permissions p
               WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')
                 AND p.major_id = OBJECT_ID(N'dbo.usp_recalcular_sesiones_futuras_zona') AND p.permission_name = 'EXECUTE' AND p.state = 'G')
   OR (SELECT COUNT(*) FROM sys.database_permissions p
       WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')
         AND p.major_id = OBJECT_ID(N'dbo.SesionHorarioLocal') AND p.permission_name IN ('INSERT', 'UPDATE', 'DELETE') AND p.state = 'D') <> 3
   OR NOT EXISTS (SELECT 1 FROM sys.database_permissions p
                  WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')
                    AND p.major_id = OBJECT_ID(N'dbo.uv_sesion_horario_local') AND p.permission_name = 'SELECT' AND p.state = 'D')
    THROW 53911, 'TEST FAILED: UTCZ_S09_PERMISOS_RUNTIME', 1;
PRINT 'TEST_PASS:UTCZ_S09_PERMISOS_RUNTIME';
GO

DROP TABLE IF EXISTS #utczRes;
DROP TABLE IF EXISTS #utczCtx;
GO
