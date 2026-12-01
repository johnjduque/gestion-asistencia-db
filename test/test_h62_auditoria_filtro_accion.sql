USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;

-- H-62 (migracion 81, HU172): usp_consultar_auditoria_eventos_paginado filtra @accion por fragmento ("contiene"), sin distinguir mayusculas ni
-- tildes, y trata % _ [ y \ del texto buscado como literales. Todo en una transaccion revertida.
PRINT 'TEST START: test_h62_auditoria_filtro_accion (H-62, HU172)';
GO
DECLARE @admin UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a JOIN dbo.uv_usuario u ON u.id = a.usuario WHERE u.estaActivoUsuario = 1 ORDER BY a.id);
IF @admin IS NULL THROW 59810, 'TEST FAILED H62: falta el administrador del seed.', 1;

CREATE TABLE #h62 (id UNIQUEIDENTIFIER, occurredAt DATETIMEOFFSET(7), actorId NVARCHAR(240), actorType VARCHAR(20), nombreActor NVARCHAR(400), action VARCHAR(120),
    resourceType VARCHAR(120), resourceId NVARCHAR(240), result VARCHAR(20), correlationId UNIQUEIDENTIFIER, httpMethod VARCHAR(16), path NVARCHAR(240),
    httpStatus SMALLINT, clientIp VARCHAR(45), errorCode VARCHAR(120), metadata NVARCHAR(MAX), esAccionAsistencia BIT, totalRegistros INT);
DECLARE @corr UNIQUEIDENTIFIER = NEWID();
DECLARE @desde DATETIMEOFFSET(7) = DATEADD(DAY, -1, SYSDATETIMEOFFSET()), @hasta DATETIMEOFFSET(7) = DATEADD(DAY, 1, SYSDATETIMEOFFSET());

BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus)
    VALUES (NEWID(), SYSDATETIMEOFFSET(), CONVERT(NVARCHAR(120), @admin), 'USER', 'ACTUALIZAR_PARAMETRO', 'H62', N'1', 'SUCCESS', @corr, 'PUT', N'/api/v1/admin/parametros/1', 200),
           (NEWID(), SYSDATETIMEOFFSET(), CONVERT(NVARCHAR(120), @admin), 'USER', 'CANCELAR_SESION', 'H62', N'2', 'SUCCESS', @corr, 'POST', N'/api/v1/x', 200),
           (NEWID(), SYSDATETIMEOFFSET(), CONVERT(NVARCHAR(120), @admin), 'USER', 'CANCELARXSESION', 'H62', N'3', 'SUCCESS', @corr, 'POST', N'/api/v1/y', 200),
           (NEWID(), SYSDATETIMEOFFSET(), CONVERT(NVARCHAR(120), @admin), 'USER', 'SINCRONIZAR_PARAMETRO_EXTERNO', 'H62', N'4', 'FAILURE', @corr, 'PULSAR', N'pulsar:catalogo-parametros', 409);

    -- H62_01: fragmento, sin distinguir mayusculas ni tildes
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = 'parametro';
    IF (SELECT COUNT(*) FROM #h62) <> 2 OR EXISTS (SELECT 1 FROM #h62 WHERE action NOT LIKE '%PARAMETRO%')
        THROW 59811, 'TEST FAILED H62_01: el fragmento "parametro" debe devolver las 2 acciones que lo contienen.', 1;
    TRUNCATE TABLE #h62;
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = N'Sesión';
    IF (SELECT COUNT(*) FROM #h62) <> 2
        THROW 59812, 'TEST FAILED H62_01: "Sesión" (mayuscula y tilde) debe encontrar las acciones con SESION.', 1;
    TRUNCATE TABLE #h62;
    PRINT 'TEST_PASS:H62_01_ACCION_CONTIENE_SIN_MAYUSCULAS_NI_TILDES';

    -- H62_02: el guion bajo y el porcentaje son literales, no comodines
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = 'R_S';
    IF (SELECT COUNT(*) FROM #h62) <> 1 OR NOT EXISTS (SELECT 1 FROM #h62 WHERE action = 'CANCELAR_SESION')
        THROW 59813, 'TEST FAILED H62_02: "R_S" solo debe encontrar CANCELAR_SESION (el guion bajo es literal).', 1;
    TRUNCATE TABLE #h62;
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = '%';
    IF EXISTS (SELECT 1 FROM #h62)
        THROW 59814, 'TEST FAILED H62_02: "%" es literal y ninguna accion lo contiene.', 1;
    TRUNCATE TABLE #h62;
    PRINT 'TEST_PASS:H62_02_COMODINES_LITERALES';

    -- H62_03: el nombre exacto sigue funcionando y el resto de filtros se combinan (resultado FAILURE)
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = 'ACTUALIZAR_PARAMETRO';
    IF (SELECT COUNT(*) FROM #h62) <> 1 OR (SELECT MIN(totalRegistros) FROM #h62) <> 1
        THROW 59815, 'TEST FAILED H62_03: el nombre exacto sigue devolviendo su evento.', 1;
    TRUNCATE TABLE #h62;
    INSERT INTO #h62 EXEC dbo.usp_consultar_auditoria_eventos_paginado @idUsuarioEjecutor = @admin, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 50,
        @desdeUtc = @desde, @hastaUtc = @hasta, @tipoRecurso = 'H62', @soloAsistencia = 0, @accion = 'parametro', @resultado = 'FAILURE';
    IF (SELECT COUNT(*) FROM #h62) <> 1 OR NOT EXISTS (SELECT 1 FROM #h62 WHERE action = 'SINCRONIZAR_PARAMETRO_EXTERNO' AND result = 'FAILURE')
        THROW 59816, 'TEST FAILED H62_03: fragmento y resultado se combinan.', 1;
    TRUNCATE TABLE #h62;
    PRINT 'TEST_PASS:H62_03_EXACTO_Y_COMBINADO';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    DECLARE @msg NVARCHAR(4000) = ERROR_MESSAGE(), @num INT = ERROR_NUMBER();
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    IF @num BETWEEN 59810 AND 59819 THROW 59819, @msg, 1;
    SET @msg = CONCAT(N'TEST FAILED H62: error inesperado ', @num, N': ', @msg);
    THROW 59818, @msg, 1;
END CATCH;
IF @@TRANCOUNT <> 0 THROW 59817, 'TEST FAILED H62: la prueba dejo una transaccion abierta.', 1;
PRINT 'TEST_PASS:H62_TRANCOUNT_ZERO';
PRINT 'TEST END: test_h62_auditoria_filtro_accion';
GO
