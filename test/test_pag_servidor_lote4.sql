-- ============================================================================
-- Pruebas PAG-SERVIDOR lote 4 (2026-12-07): usp_consultar_periodos_academicos_consulta_paginado y
-- usp_consultar_historial_cierres_masivos_paginado
--   PAG4_S01_PERIODOS_PARIDAD      sin filtros: los mismos periodos que uv_periodo_academico, mas reciente primero, y el total
--   PAG4_S02_PERIODOS_FILTROS      busqueda por nombre y codigo, estado, pagina de una fila, sin coincidencias; decano y coordinador
--   PAG4_S03_CIERRES_HISTORIAL     solo cierres exitosos con procesados y periodo existente (sin nulos), mas reciente primero, total y pagina (en transaccion revertida)
--   PAG4_S04_RECHAZOS              perfil equivocado y pagina invalida: THROW (sin filas)
--   PAG4_S05_PERMISOS_RUNTIME      EXECUTE al rol runtime
-- Solo lecturas; los eventos de auditoria de S03 se insertan en una transaccion que se revierte.
-- ============================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('tempdb..#pag4Periodos') IS NOT NULL DROP TABLE #pag4Periodos;
CREATE TABLE #pag4Periodos (id UNIQUEIDENTIFIER, idInstitucion UNIQUEIDENTIFIER, nombreInstitucion NVARCHAR(400), nombre NVARCHAR(400),
    codigo NVARCHAR(100), fechaInicio DATE, fechaFin DATE, anio INT, estado VARCHAR(20), totalRegistros INT,
    fila INT IDENTITY(1, 1));
IF OBJECT_ID('tempdb..#pag4Cierres') IS NOT NULL DROP TABLE #pag4Cierres;
CREATE TABLE #pag4Cierres (id UNIQUEIDENTIFIER, periodoCodigo NVARCHAR(400), occurredAt DATETIMEOFFSET(7), metadata NVARCHAR(MAX),
    result VARCHAR(20), actorId NVARCHAR(240), totalRegistros INT, fila INT IDENTITY(1, 1));
GO

-- PAG4_S01 .. S02: periodos
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @uDecano UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'DE' ORDER BY idUsuario);
DECLARE @uCoord UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'CD' ORDER BY idUsuario);
DECLARE @esperados INT = (SELECT COUNT(*) FROM dbo.uv_periodo_academico);
DECLARE @nombre NVARCHAR(400);
DECLARE @codigo NVARCHAR(100);
DECLARE @estado VARCHAR(20);
IF @uAdmin IS NULL OR @uDecano IS NULL OR @uCoord IS NULL OR @esperados = 0
    THROW 54951, 'TEST FAILED: PAG4 fixture sin administrador, decano, coordinador o periodos.', 1;

INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @tamanoPagina = 100, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag4Periodos) <> IIF(@esperados > 100, 100, @esperados)
   OR EXISTS (SELECT 1 FROM #pag4Periodos WHERE totalRegistros <> @esperados)
   OR EXISTS (SELECT 1 FROM #pag4Periodos p WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_periodo_academico v
              WHERE v.id = p.id AND v.nombre = p.nombre AND v.estado = p.estado AND v.fechaInicio = p.fechaInicio))
   OR EXISTS (SELECT 1 FROM #pag4Periodos a JOIN #pag4Periodos b ON b.fila = a.fila + 1 WHERE b.fechaInicio > a.fechaInicio)
    THROW 54952, 'TEST FAILED: PAG4_S01_PERIODOS_PARIDAD', 1;
PRINT 'TEST_PASS:PAG4_S01_PERIODOS_PARIDAD';

SELECT TOP 1 @nombre = nombre, @codigo = codigo, @estado = estado FROM #pag4Periodos ORDER BY fila;
TRUNCATE TABLE #pag4Periodos;
INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uDecano, @busqueda = @nombre, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag4Periodos WHERE nombre = @nombre)
    THROW 54953, 'TEST FAILED: PAG4_S02_PERIODOS_FILTROS (nombre, decano)', 1;
TRUNCATE TABLE #pag4Periodos;
INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uCoord, @busqueda = @codigo, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag4Periodos WHERE codigo = @codigo)
    THROW 54954, 'TEST FAILED: PAG4_S02_PERIODOS_FILTROS (codigo, coordinador)', 1;
TRUNCATE TABLE #pag4Periodos;
INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @estado = @estado, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag4Periodos WHERE estado <> @estado)
   OR (SELECT COUNT(*) FROM #pag4Periodos) <> (SELECT COUNT(*) FROM dbo.uv_periodo_academico WHERE estado = @estado)
    THROW 54955, 'TEST FAILED: PAG4_S02_PERIODOS_FILTROS (estado)', 1;
TRUNCATE TABLE #pag4Periodos;
INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @numeroPagina = 1, @tamanoPagina = 1, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag4Periodos) <> 1 OR (SELECT MAX(totalRegistros) FROM #pag4Periodos) <> @esperados
    THROW 54956, 'TEST FAILED: PAG4_S02_PERIODOS_FILTROS (pagina y total)', 1;
TRUNCATE TABLE #pag4Periodos;
INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @busqueda = N'zzqx_no_existe%', @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag4Periodos)
    THROW 54957, 'TEST FAILED: PAG4_S02_PERIODOS_FILTROS (sin coincidencias)', 1;
PRINT 'TEST_PASS:PAG4_S02_PERIODOS_FILTROS';
GO

-- PAG4_S03: historial de cierres masivos (eventos del fixture en una transaccion revertida)
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @idPeriodo UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_periodo_academico ORDER BY fechaInicio DESC, id);
DECLARE @nombrePeriodo NVARCHAR(400) = (SELECT nombre FROM dbo.uv_periodo_academico WHERE id = @idPeriodo);
DECLARE @previos INT = (SELECT COUNT(*) FROM dbo.uv_auditoria_evento WHERE action = 'CIERRE_MASIVO_PERIODO' AND result = 'SUCCESS'
                        AND JSON_VALUE(metadata, '$.procesados') IS NOT NULL);
DECLARE @nuevo UNIQUEIDENTIFIER = NEWID();
DECLARE @viejo UNIQUEIDENTIFIER = NEWID();
DECLARE @err NVARCHAR(4000);
BEGIN TRANSACTION;
BEGIN TRY
    INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
    VALUES (@nuevo, DATEADD(MINUTE, 5, SYSDATETIMEOFFSET()), CONVERT(NVARCHAR(120), @uAdmin), 'USER', 'CIERRE_MASIVO_PERIODO', 'PERIODO_ACADEMICO',
            CONVERT(NVARCHAR(120), @idPeriodo), 'SUCCESS', @c, 'POST', N'/api/v1/admin/cierre-masivo', 200, N'{"procesados":3,"canceladosPorInasistencia":1}'),
           (@viejo, DATEADD(MINUTE, 4, SYSDATETIMEOFFSET()), CONVERT(NVARCHAR(120), @uAdmin), 'USER', 'CIERRE_MASIVO_PERIODO', 'PERIODO_ACADEMICO',
            CONVERT(NVARCHAR(120), NEWID()), 'SUCCESS', @c, 'POST', N'/api/v1/admin/cierre-masivo', 200, N'{"procesados":1}'),
           (NEWID(), DATEADD(MINUTE, 6, SYSDATETIMEOFFSET()), CONVERT(NVARCHAR(120), @uAdmin), 'USER', 'CIERRE_MASIVO_PERIODO', 'PERIODO_ACADEMICO',
            CONVERT(NVARCHAR(120), @idPeriodo), 'FAILURE', @c, 'POST', N'/api/v1/admin/cierre-masivo', 400, N'{"procesados":0}'),
           (NEWID(), DATEADD(MINUTE, 7, SYSDATETIMEOFFSET()), CONVERT(NVARCHAR(120), @uAdmin), 'USER', 'CIERRE_MASIVO_PERIODO', 'PERIODO_ACADEMICO',
            CONVERT(NVARCHAR(120), @idPeriodo), 'SUCCESS', @c, 'POST', N'/api/v1/admin/cierre-masivo', 200, N'{"otro":1}');

    INSERT INTO #pag4Cierres (id, periodoCodigo, occurredAt, metadata, result, actorId, totalRegistros)
    EXEC dbo.usp_consultar_historial_cierres_masivos_paginado @idUsuario = @uAdmin, @numeroPagina = 1, @tamanoPagina = 2, @idCorrelacion = @c;
    IF (SELECT COUNT(*) FROM #pag4Cierres) <> IIF(@previos + 1 >= 2, 2, @previos + 1)
       OR EXISTS (SELECT 1 FROM #pag4Cierres WHERE totalRegistros <> @previos + 1)
       OR NOT EXISTS (SELECT 1 FROM #pag4Cierres WHERE fila = 1 AND id = @nuevo AND periodoCodigo = @nombrePeriodo)
       OR EXISTS (SELECT 1 FROM #pag4Cierres WHERE id = @viejo OR periodoCodigo IS NULL)
        THROW 54961, 'TEST FAILED: PAG4_S03_CIERRES_HISTORIAL', 1;
    TRUNCATE TABLE #pag4Cierres;
    INSERT INTO #pag4Cierres (id, periodoCodigo, occurredAt, metadata, result, actorId, totalRegistros)
    EXEC dbo.usp_consultar_historial_cierres_masivos_paginado @idUsuario = @uAdmin, @numeroPagina = 2, @tamanoPagina = 2, @idCorrelacion = @c;
    IF EXISTS (SELECT 1 FROM #pag4Cierres WHERE id IN (@nuevo, @viejo))
        THROW 54962, 'TEST FAILED: PAG4_S03_CIERRES_HISTORIAL (pagina 2)', 1;
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    SET @err = ERROR_MESSAGE();
    THROW 54963, @err, 1;
END CATCH
PRINT 'TEST_PASS:PAG4_S03_CIERRES_HISTORIAL';
GO

-- PAG4_S04: rechazos (estudiante pidiendo periodos, decano pidiendo el historial; pagina invalida)
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uEst UNIQUEIDENTIFIER = (SELECT TOP 1 up.idUsuario FROM dbo.uv_usuario_perfil up WHERE up.codigoPerfil = 'ES'
    AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil x WHERE x.idUsuario = up.idUsuario AND x.codigoPerfil IN ('AD', 'DE', 'CD'))
    ORDER BY up.idUsuario);
DECLARE @uDecano UNIQUEIDENTIFIER = (SELECT TOP 1 up.idUsuario FROM dbo.uv_usuario_perfil up WHERE up.codigoPerfil = 'DE'
    AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil x WHERE x.idUsuario = up.idUsuario AND x.codigoPerfil = 'AD')
    ORDER BY up.idUsuario);
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @fallos INT = 0;
BEGIN TRY
    INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
    EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uEst, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag4Cierres (id, periodoCodigo, occurredAt, metadata, result, actorId, totalRegistros)
    EXEC dbo.usp_consultar_historial_cierres_masivos_paginado @idUsuario = @uDecano, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag4Periodos (id, idInstitucion, nombreInstitucion, nombre, codigo, fechaInicio, fechaFin, anio, estado, totalRegistros)
    EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @tamanoPagina = 0, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @uEst IS NULL OR @uDecano IS NULL OR @fallos <> 3
    THROW 54971, 'TEST FAILED: PAG4_S04_RECHAZOS', 1;
PRINT 'TEST_PASS:PAG4_S04_RECHAZOS';
GO

-- PAG4_S05: permisos
IF EXISTS (SELECT 1 FROM (VALUES (N'dbo.usp_consultar_periodos_academicos_consulta_paginado'),
                                 (N'dbo.usp_consultar_historial_cierres_masivos_paginado')) v(nombre)
           WHERE NOT EXISTS (SELECT 1 FROM sys.database_permissions p WHERE p.major_id = OBJECT_ID(v.nombre)
                             AND p.permission_name = 'EXECUTE' AND p.state = 'G'
                             AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')))
    THROW 54981, 'TEST FAILED: PAG4_S05_PERMISOS_RUNTIME', 1;
PRINT 'TEST_PASS:PAG4_S05_PERMISOS_RUNTIME';
GO
