-- ============================================================================
-- Pruebas PAG-SERVIDOR lote 3 (2026-12-07): usp_consultar_facultades_resumen_paginado, usp_consultar_decanos_paginado y
-- usp_consultar_areas_paginado
--   PAG3_S01_FACULTADES_PARIDAD     sin filtros: las mismas facultades que uv_facultad_resumen y el total
--   PAG3_S02_FACULTADES_FILTROS     busqueda sin tildes, estado activo/inactivo y pagina de una fila
--   PAG3_S03_DECANOS_PARIDAD        sin filtros: un decano por fila (los mismos de uv_decano) y el total
--   PAG3_S04_DECANOS_FILTROS        busqueda por nombre sin tildes y por documento, estado y sin coincidencias
--   PAG3_S05_AREAS                  paridad con uv_area, busqueda sin tildes por nombre y por codigo; decano y coordinador tambien
--   PAG3_S06_RECHAZOS               perfil equivocado y pagina invalida: THROW (sin filas)
--   PAG3_S07_PERMISOS_RUNTIME       EXECUTE al rol runtime
-- Solo lecturas (sin datos basura).
-- ============================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('tempdb..#pag3Facultades') IS NOT NULL DROP TABLE #pag3Facultades;
CREATE TABLE #pag3Facultades (id UNIQUEIDENTIFIER, nombreFacultad NVARCHAR(400), idInstitucion UNIQUEIDENTIFIER,
    nombreInstitucion NVARCHAR(400), idDecano UNIQUEIDENTIFIER, nombreCompletoDecano NVARCHAR(400), estaActivaFacultad BIT,
    estaActivaTextoFacultad NVARCHAR(10), totalProgramas INT, totalEstudiantes INT, totalRegistros INT);
IF OBJECT_ID('tempdb..#pag3Decanos') IS NOT NULL DROP TABLE #pag3Decanos;
CREATE TABLE #pag3Decanos (id UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion BIGINT, nombreCompleto NVARCHAR(400),
    idFacultad UNIQUEIDENTIFIER, nombreFacultad NVARCHAR(400), estaActivoDecano BIT, primerNombre NVARCHAR(100),
    segundoNombre NVARCHAR(100), primerApellido NVARCHAR(100), segundoApellido NVARCHAR(100), correo NVARCHAR(400),
    tipoIdentificacion NVARCHAR(20), totalRegistros INT);
IF OBJECT_ID('tempdb..#pag3Areas') IS NOT NULL DROP TABLE #pag3Areas;
CREATE TABLE #pag3Areas (id UNIQUEIDENTIFIER, codigo NVARCHAR(100), nombre NVARCHAR(400), estaActivaArea BIT, totalRegistros INT);
GO

-- PAG3_S01 .. S02: facultades
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @esperadas INT = (SELECT COUNT(*) FROM dbo.uv_facultad_resumen);
DECLARE @nombre NVARCHAR(400);
DECLARE @busqueda NVARCHAR(100);
IF @uAdmin IS NULL OR @esperadas = 0
    THROW 54901, 'TEST FAILED: PAG3 fixture sin administrador o sin facultades.', 1;

INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @tamanoPagina = 100, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag3Facultades) <> IIF(@esperadas > 100, 100, @esperadas)
   OR EXISTS (SELECT 1 FROM #pag3Facultades WHERE totalRegistros <> @esperadas)
   OR EXISTS (SELECT 1 FROM #pag3Facultades p WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_facultad_resumen f
              WHERE f.id = p.id AND f.nombreFacultad = p.nombreFacultad AND f.totalProgramas = p.totalProgramas))
    THROW 54902, 'TEST FAILED: PAG3_S01_FACULTADES_PARIDAD', 1;
PRINT 'TEST_PASS:PAG3_S01_FACULTADES_PARIDAD';

SELECT TOP 1 @nombre = nombreFacultad FROM #pag3Facultades ORDER BY nombreFacultad;
SET @busqueda = LOWER(LEFT(@nombre, 5)) COLLATE Latin1_General_100_CI_AS;
SET @busqueda = REPLACE(REPLACE(REPLACE(@busqueda, N'a', N'á'), N'e', N'é'), N'i', N'í');
DELETE FROM #pag3Facultades;
INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @busqueda = @busqueda, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag3Facultades WHERE nombreFacultad = @nombre)
    THROW 54903, 'TEST FAILED: PAG3_S02_FACULTADES_FILTROS (busqueda sin tildes)', 1;
DELETE FROM #pag3Facultades;
INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @estaActiva = 1, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Facultades WHERE estaActivaFacultad = 0)
   OR (SELECT COUNT(*) FROM #pag3Facultades) <> (SELECT COUNT(*) FROM dbo.uv_facultad_resumen WHERE estaActivaFacultad = 1)
    THROW 54904, 'TEST FAILED: PAG3_S02_FACULTADES_FILTROS (activas)', 1;
DELETE FROM #pag3Facultades;
INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @estaActiva = 0, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Facultades WHERE estaActivaFacultad = 1)
    THROW 54905, 'TEST FAILED: PAG3_S02_FACULTADES_FILTROS (inactivas)', 1;
DELETE FROM #pag3Facultades;
INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @numeroPagina = 1, @tamanoPagina = 1, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag3Facultades) <> 1 OR (SELECT MAX(totalRegistros) FROM #pag3Facultades) <> @esperadas
    THROW 54906, 'TEST FAILED: PAG3_S02_FACULTADES_FILTROS (pagina y total)', 1;
DELETE FROM #pag3Facultades;
INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @busqueda = N'zzqx_no_existe%', @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Facultades)
    THROW 54907, 'TEST FAILED: PAG3_S02_FACULTADES_FILTROS (sin coincidencias)', 1;
PRINT 'TEST_PASS:PAG3_S02_FACULTADES_FILTROS';
GO

-- PAG3_S03 .. S04: decanos
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @esperados INT = (SELECT COUNT(DISTINCT id) FROM dbo.uv_decano);
DECLARE @nombre NVARCHAR(400);
DECLARE @documento BIGINT;
DECLARE @busqueda NVARCHAR(100);
IF @esperados = 0
    THROW 54911, 'TEST FAILED: PAG3 fixture sin decanos.', 1;

INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @tamanoPagina = 100, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag3Decanos) <> IIF(@esperados > 100, 100, @esperados)
   OR EXISTS (SELECT 1 FROM #pag3Decanos WHERE totalRegistros <> @esperados)
   OR (SELECT COUNT(DISTINCT id) FROM #pag3Decanos) <> (SELECT COUNT(*) FROM #pag3Decanos)
   OR EXISTS (SELECT 1 FROM #pag3Decanos p WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_decano d
              WHERE d.id = p.id AND d.nombreCompleto = p.nombreCompleto AND CAST(d.estaActivoDecano AS BIT) = p.estaActivoDecano))
    THROW 54912, 'TEST FAILED: PAG3_S03_DECANOS_PARIDAD', 1;
PRINT 'TEST_PASS:PAG3_S03_DECANOS_PARIDAD';

SELECT TOP 1 @nombre = nombreCompleto, @documento = numeroIdentificacion FROM #pag3Decanos ORDER BY nombreCompleto;
SET @busqueda = LOWER(LEFT(@nombre, 4)) COLLATE Latin1_General_100_CI_AS;
SET @busqueda = REPLACE(REPLACE(REPLACE(@busqueda, N'a', N'á'), N'e', N'é'), N'o', N'ó');
DELETE FROM #pag3Decanos;
INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @busqueda = @busqueda, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag3Decanos WHERE nombreCompleto = @nombre)
    THROW 54913, 'TEST FAILED: PAG3_S04_DECANOS_FILTROS (nombre sin tildes)', 1;
SET @busqueda = CAST(@documento AS NVARCHAR(100));
DELETE FROM #pag3Decanos;
INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @busqueda = @busqueda, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag3Decanos WHERE numeroIdentificacion = @documento)
    THROW 54914, 'TEST FAILED: PAG3_S04_DECANOS_FILTROS (documento)', 1;
DELETE FROM #pag3Decanos;
INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @estaActivo = 1, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Decanos WHERE estaActivoDecano = 0)
   OR (SELECT COUNT(*) FROM #pag3Decanos) <> (SELECT COUNT(DISTINCT id) FROM (SELECT id, estaActivoDecano, orden = ROW_NUMBER() OVER (PARTITION BY id ORDER BY nombreFacultad, idFacultad) FROM dbo.uv_decano) x WHERE x.orden = 1 AND x.estaActivoDecano = 1)
    THROW 54915, 'TEST FAILED: PAG3_S04_DECANOS_FILTROS (activos)', 1;
DELETE FROM #pag3Decanos;
INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @estaActivo = 0, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Decanos WHERE estaActivoDecano = 1)
    THROW 54916, 'TEST FAILED: PAG3_S04_DECANOS_FILTROS (inactivos)', 1;
DELETE FROM #pag3Decanos;
INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uAdmin, @busqueda = N'zzqx_no_existe%', @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag3Decanos)
    THROW 54917, 'TEST FAILED: PAG3_S04_DECANOS_FILTROS (sin coincidencias)', 1;
PRINT 'TEST_PASS:PAG3_S04_DECANOS_FILTROS';
GO

-- PAG3_S05: areas (administrador, decano y coordinador)
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @uDecano UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'DE' ORDER BY idUsuario);
DECLARE @uCoord UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'CD' ORDER BY idUsuario);
DECLARE @esperadas INT = (SELECT COUNT(*) FROM dbo.uv_area);
DECLARE @nombre NVARCHAR(400);
DECLARE @codigo NVARCHAR(100);
DECLARE @busqueda NVARCHAR(100);
IF @esperadas = 0 OR @uDecano IS NULL OR @uCoord IS NULL
    THROW 54921, 'TEST FAILED: PAG3 fixture sin areas, decano o coordinador.', 1;

INSERT INTO #pag3Areas EXEC dbo.usp_consultar_areas_paginado @idUsuario = @uAdmin, @tamanoPagina = 100, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag3Areas) <> IIF(@esperadas > 100, 100, @esperadas)
   OR EXISTS (SELECT 1 FROM #pag3Areas WHERE totalRegistros <> @esperadas)
   OR EXISTS (SELECT 1 FROM #pag3Areas p WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_area a WHERE a.id = p.id AND a.codigo = p.codigo))
    THROW 54922, 'TEST FAILED: PAG3_S05_AREAS (paridad)', 1;
SELECT TOP 1 @nombre = nombre, @codigo = codigo FROM #pag3Areas ORDER BY nombre;
SET @busqueda = REPLACE(REPLACE(LOWER(@nombre) COLLATE Latin1_General_100_CI_AS, N'í', N'i'), N'é', N'e');
DELETE FROM #pag3Areas;
INSERT INTO #pag3Areas EXEC dbo.usp_consultar_areas_paginado @idUsuario = @uDecano, @busqueda = @busqueda, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag3Areas WHERE nombre = @nombre)
    THROW 54923, 'TEST FAILED: PAG3_S05_AREAS (nombre sin tildes, decano)', 1;
DELETE FROM #pag3Areas;
INSERT INTO #pag3Areas EXEC dbo.usp_consultar_areas_paginado @idUsuario = @uCoord, @busqueda = @codigo, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag3Areas WHERE codigo = @codigo)
    THROW 54924, 'TEST FAILED: PAG3_S05_AREAS (codigo, coordinador)', 1;
PRINT 'TEST_PASS:PAG3_S05_AREAS';
GO

-- PAG3_S06: rechazos (estudiante pidiendo facultades, decanos y areas; pagina invalida)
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
    INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uEst, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag3Decanos EXEC dbo.usp_consultar_decanos_paginado @idUsuario = @uDecano, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag3Areas EXEC dbo.usp_consultar_areas_paginado @idUsuario = @uEst, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag3Facultades EXEC dbo.usp_consultar_facultades_resumen_paginado @idUsuario = @uAdmin, @tamanoPagina = 0, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @uEst IS NULL OR @uDecano IS NULL OR @fallos <> 4
    THROW 54931, 'TEST FAILED: PAG3_S06_RECHAZOS', 1;
PRINT 'TEST_PASS:PAG3_S06_RECHAZOS';
GO

-- PAG3_S07: permisos
IF EXISTS (SELECT 1 FROM (VALUES (N'dbo.usp_consultar_facultades_resumen_paginado'), (N'dbo.usp_consultar_decanos_paginado'),
                                 (N'dbo.usp_consultar_areas_paginado')) v(nombre)
           WHERE NOT EXISTS (SELECT 1 FROM sys.database_permissions p WHERE p.major_id = OBJECT_ID(v.nombre)
                             AND p.permission_name = 'EXECUTE' AND p.state = 'G'
                             AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')))
    THROW 54941, 'TEST FAILED: PAG3_S07_PERMISOS_RUNTIME', 1;
PRINT 'TEST_PASS:PAG3_S07_PERMISOS_RUNTIME';
GO
