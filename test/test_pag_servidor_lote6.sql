USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;

-- ============================================================================
-- Pruebas PAG-SERVIDOR lote 6 (2026-12-07): toma, resumen y detalle de la sesion paginados en la BD, acciones masivas en la BD
--   PAG6_S01_TOMA_FILTRADA        conteos de toda la toma, filtro por estado (AN, SJC, EX, SIN, POR_VALIDAR), busqueda, pagina y total
--   PAG6_S02_TOMA_PAGINA_VACIA     pagina sin filas: una fila sin estudiante con los conteos
--   PAG6_S03_MASIVO_FALTANTES      FALTANTES marca SJC solo a quien no tiene registro (manual, registradoPorEstudiante = 0)
--   PAG6_S04_MASIVO_PRESENTES      PRESENTES pasa a AN a quien no tiene AN ni EX y respeta la excusa; repetirlo no cambia a nadie
--   PAG6_S05_MASIVO_RECHAZOS       accion invalida (GEN_002) y docente ajeno: estadoResultado = 0 sin escribir
--   PAG6_S06_RESUMEN_PAGINADO      mismas columnas que usp_consultar_resumen_tomas_sesion + estado por toma en JSON, busqueda y pagina
--   PAG6_S07_REGISTROS_SESION      detalle de la sesion: documento, ultimo estado, busqueda por nombre y documento, pagina
--   PAG6_S08_RECHAZOS_LECTURA      filtro invalido, toma o sesion inexistente y pagina invalida: THROW
--   PAG6_S09_PERMISOS_RUNTIME      EXECUTE al rol runtime (y no sobre el interno de validacion)
--   PAG6_S10_VALIDAR_SESION_PAG    usp_validar_consulta_sesion_docente_paginada_interno: desplazamiento y patron, PAG_001, docente ajeno
--   PAG6_TRANCOUNT_ZERO
-- S01..S07 dentro de una transaccion revertida (fixture propio); S08 sin escrituras.
-- ============================================================================
PRINT 'TEST START: test_pag_servidor_lote6';

IF OBJECT_ID('tempdb..#p6F') IS NOT NULL DROP TABLE #p6F;
CREATE TABLE #p6F (idEstudiante UNIQUEIDENTIFIER NULL, nombre NVARCHAR(400) NULL, codigo NVARCHAR(10) NULL, registradoPorEstudiante BIT NULL,
    fechaRegistroUtc DATETIME2(0) NULL, esFaltante BIT NULL, fueMarcadoAlCerrar BIT NULL, totalRegistros INT NULL, totalEstudiantes INT NULL,
    totalPresentes INT NULL, totalAusentes INT NULL, totalExcusas INT NULL, totalSinRegistro INT NULL, totalMarcadosAlCerrar INT NULL,
    fila INT IDENTITY(1, 1));
IF OBJECT_ID('tempdb..#p6L') IS NOT NULL DROP TABLE #p6L;
CREATE TABLE #p6L (idCorrelacion UNIQUEIDENTIFIER NULL, mu NVARCHAR(4000) NULL, mt NVARCHAR(4000) NULL, estado BIT NOT NULL,
    idToma UNIQUEIDENTIFIER NULL, idSesion UNIQUEIDENTIFIER NULL, idGrupo UNIQUEIDENTIFIER NULL, totalRegistros INT NULL);
IF OBJECT_ID('tempdb..#p6R') IS NOT NULL DROP TABLE #p6R;
CREATE TABLE #p6R (idEstudiante UNIQUEIDENTIFIER, nombre NVARCHAR(400), minutosSesion INT, minutosAsistidos INT, minutosFalta INT,
    minutosExcusa INT, minutosSinRegistro INT, codigoEstado NVARCHAR(20), tomasAusentes INT, estadosTomasJson NVARCHAR(MAX), totalRegistros INT,
    fila INT IDENTITY(1, 1));
IF OBJECT_ID('tempdb..#p6Rv') IS NOT NULL DROP TABLE #p6Rv;
CREATE TABLE #p6Rv (idEstudiante UNIQUEIDENTIFIER, nombre NVARCHAR(400), minutosSesion INT, minutosAsistidos INT, minutosFalta INT,
    minutosExcusa INT, minutosSinRegistro INT, codigoEstado NVARCHAR(20), tomasAusentes INT);
IF OBJECT_ID('tempdb..#p6D') IS NOT NULL DROP TABLE #p6D;
CREATE TABLE #p6D (idEstudiante UNIQUEIDENTIFIER, documento NVARCHAR(20), nombreCompleto NVARCHAR(400), codigo NVARCHAR(10), totalRegistros INT,
    fila INT IDENTITY(1, 1));
IF OBJECT_ID('tempdb..#p6A') IS NOT NULL DROP TABLE #p6A;
CREATE TABLE #p6A (idCorrelacion UNIQUEIDENTIFIER NULL, mu NVARCHAR(4000) NULL, mt NVARCHAR(4000) NULL, estado BIT NOT NULL,
    idToma UNIQUEIDENTIFIER NULL, numero SMALLINT NULL, codigoModo NVARCHAR(20) NULL, usaCodigoQr BIT NULL, fechaAperturaUtc DATETIME2(0) NULL,
    ventanaCierreUtc DATETIME2(0) NULL, totalTomasSesion INT NULL, horasToma DECIMAL(12,6) NULL,
    idTomaCerradaAnterior UNIQUEIDENTIFIER NULL, numeroTomaCerradaAnterior SMALLINT NULL, totalAusentesMarcadosAnterior INT NULL);
GO

DECLARE @tipoCC UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_tipo_identificacion WHERE tipoIdentificacion = 'CC');
DECLARE @idAsig UNIQUEIDENTIFIER = (SELECT TOP 1 a.id FROM dbo.uv_asignatura a WHERE a.estaActivaAsignatura = 1 ORDER BY a.id);
DECLARE @idInstitucion UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_institucion ORDER BY id);
DECLARE @estadoA UNIQUEIDENTIFIER = (SELECT id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = 'A');
DECLARE @estadoR UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_estado_estudiante_grupo WHERE codigo <> 'A' ORDER BY codigo);
DECLARE @zona SYSNAME = dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER');
DECLARE @hoy DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE);
IF @tipoCC IS NULL OR @idAsig IS NULL OR @idInstitucion IS NULL OR @estadoA IS NULL OR @estadoR IS NULL
    THROW 56601, 'TEST FAILED PAG6: faltan fixtures del seed (asignatura, institucion, estados de matricula).', 1;

DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @json NVARCHAR(MAX), @t1 UNIQUEIDENTIFIER, @t2 UNIQUEIDENTIFIER;

BEGIN TRANSACTION;
BEGIN TRY
    -- Fixture: docente titular (uD), docente ajeno (uX); estudiantes 1..4 activos y 5 retirado en el grupo g; sesion en curso
    DECLARE @uD UNIQUEIDENTIFIER = NEWID(), @d UNIQUEIDENTIFIER = NEWID(), @uX UNIQUEIDENTIFIER = NEWID(), @dX UNIQUEIDENTIFIER = NEWID();
    DECLARE @tag NVARCHAR(12) = LEFT(REPLACE(CONVERT(NVARCHAR(36), NEWID()), N'-', N''), 12);
    CREATE TABLE #p6Est (n INT, idUsuario UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, idEG UNIQUEIDENTIFIER, documento BIGINT);
    INSERT INTO #p6Est (n, idUsuario, idEstudiante, idEG, documento)
    SELECT v.n, NEWID(), NEWID(), NEWID(), 986000000 + v.n * 10000 + ABS(CHECKSUM(NEWID()) % 9999) FROM (VALUES (1),(2),(3),(4),(5)) v(n);
    INSERT INTO dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
    VALUES (@uD, @tipoCC, 985000000 + ABS(CHECKSUM(NEWID()) % 999999), N'Titular', N'Pagseis', N'Doc', N'Uno', CONCAT(N'pag6.d.', @tag, N'@test.local'), 1, 1),
           (@uX, @tipoCC, 984000000 + ABS(CHECKSUM(NEWID()) % 999999), N'Ajeno', N'Pagseis', N'Doc', N'Dos', CONCAT(N'pag6.x.', @tag, N'@test.local'), 1, 1);
    INSERT INTO dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
    SELECT e.idUsuario, @tipoCC, e.documento, CONCAT(N'Pagseis', CHAR(64 + e.n)), N'Lote', N'Est', N'Seis',
           CONCAT(N'pag6.e', e.n, N'.', @tag, N'@test.local'), 1, 1
    FROM #p6Est e;
    INSERT INTO dbo.Docente (id, usuario) VALUES (@d, @uD), (@dX, @uX);
    INSERT INTO dbo.Estudiante (id, usuario) SELECT idEstudiante, idUsuario FROM #p6Est;
    DECLARE @per UNIQUEIDENTIFIER = NEWID(), @g UNIQUEIDENTIFIER = NEWID();
    INSERT INTO dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio)
    VALUES (@per, @idInstitucion, N'PAG6 periodo', 3990000 + ABS(CHECKSUM(NEWID()) % 9000), DATEADD(DAY, -30, @hoy), DATEADD(DAY, 60, @hoy), YEAR(@hoy));
    INSERT INTO dbo.Grupo (id, asignatura, periodoAcademico, codigo, nombre, cantidadEstudiantes, cantidadEstudiantesFinalizaron,
        cantidadEstudiantesCancelaronVoluntadPropia, cantidadEstudiantesCancelaronAutomaticamente, docente)
    VALUES (@g, @idAsig, @per, 969000 + ABS(CHECKSUM(NEWID()) % 4999), N'PAG6 Grupo', 30, 0, 0, 0, @d);
    INSERT INTO dbo.EstudianteGrupo (id, estado, estudiante, grupo)
    SELECT e.idEG, IIF(e.n = 5, @estadoR, @estadoA), e.idEstudiante, @g FROM #p6Est e;
    DECLARE @e1 UNIQUEIDENTIFIER = (SELECT idEstudiante FROM #p6Est WHERE n = 1), @e2 UNIQUEIDENTIFIER = (SELECT idEstudiante FROM #p6Est WHERE n = 2),
            @e3 UNIQUEIDENTIFIER = (SELECT idEstudiante FROM #p6Est WHERE n = 3), @e4 UNIQUEIDENTIFIER = (SELECT idEstudiante FROM #p6Est WHERE n = 4);
    DECLARE @doc3 NVARCHAR(20) = (SELECT CONVERT(NVARCHAR(20), documento) FROM #p6Est WHERE n = 3);
    DECLARE @s UNIQUEIDENTIFIER = NEWID();
    INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
    VALUES (@s, N'PAG6 en curso', 1, CONCAT(N'PG6-', @tag), 1, @g, DATEADD(MINUTE, -30, SYSUTCDATETIME()), DATEADD(MINUTE, 90, SYSUTCDATETIME()), N'UTC_V2');

    -- Toma 1 manual: e1 AN, e2 SJC, e3 EX, e4 sin registro
    INSERT INTO #p6A EXEC dbo.usp_abrir_toma_asistencia @idSesion = @s, @codigoModo = N'MANUAL', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    SET @t1 = (SELECT idToma FROM #p6A WHERE estado = 1);
    TRUNCATE TABLE #p6A;
    SET @json = CONCAT(N'[{"idEstudiante":"', @e1, N'","estado":"AN"},{"idEstudiante":"', @e2, N'","estado":"SJC"},{"idEstudiante":"', @e3, N'","estado":"EX"}]');
    INSERT INTO #p6L EXEC dbo.usp_registrar_asistencias_toma @idToma = @t1, @asistenciaJSON = @json, @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    IF @t1 IS NULL OR NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 1 AND totalRegistros = 3)
        THROW 56602, 'TEST FAILED PAG6: no se pudo preparar la toma 1 con tres registros.', 1;
    TRUNCATE TABLE #p6L;

    -- ----------------------------------------------------------------------------------------------------------
    -- S01: conteos, filtros, busqueda y pagina
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1;
    IF (SELECT COUNT(*) FROM #p6F) <> 4
       OR EXISTS (SELECT 1 FROM #p6F WHERE totalRegistros <> 4 OR totalEstudiantes <> 4 OR totalPresentes <> 1 OR totalAusentes <> 1
                  OR totalExcusas <> 1 OR totalSinRegistro <> 1 OR totalMarcadosAlCerrar <> 0)
       OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e1 AND codigo = N'AN' AND esFaltante = 0 AND registradoPorEstudiante = 0)
       OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e2 AND codigo = N'SJC' AND esFaltante = 1)
       OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e4 AND codigo IS NULL AND esFaltante = 1 AND fechaRegistroUtc IS NULL)
       OR EXISTS (SELECT 1 FROM #p6F a JOIN #p6F b ON b.fila = a.fila + 1 WHERE b.nombre < a.nombre)
       OR EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = (SELECT idEstudiante FROM #p6Est WHERE n = 5))
        THROW 56610, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (sin filtro)', 1;
    TRUNCATE TABLE #p6F;
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1, @filtroEstado = 'por_validar';
    IF (SELECT COUNT(*) FROM #p6F) <> 2 OR EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante NOT IN (@e2, @e4) OR totalRegistros <> 2 OR totalEstudiantes <> 4)
        THROW 56611, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (POR_VALIDAR)', 1;
    TRUNCATE TABLE #p6F;
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1, @filtroEstado = 'SIN';
    IF (SELECT COUNT(*) FROM #p6F) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e4)
        THROW 56612, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (SIN)', 1;
    TRUNCATE TABLE #p6F;
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1, @filtroEstado = 'EX';
    IF (SELECT COUNT(*) FROM #p6F) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e3 AND codigo = N'EX')
        THROW 56613, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (EX)', 1;
    TRUNCATE TABLE #p6F;
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1, @busqueda = N'pagséisb';
    IF (SELECT COUNT(*) FROM #p6F) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e2 AND totalRegistros = 1)
        THROW 56614, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (busqueda sin tildes)', 1;
    TRUNCATE TABLE #p6F;
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1,
        @numeroPagina = 2, @tamanoPagina = 3;
    IF (SELECT COUNT(*) FROM #p6F) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante = @e4 AND totalRegistros = 4)
        THROW 56615, 'TEST FAILED PAG6_S01_TOMA_FILTRADA (pagina 2 de 3 filas)', 1;
    TRUNCATE TABLE #p6F;
    PRINT 'TEST_PASS:PAG6_S01_TOMA_FILTRADA';

    -- ----------------------------------------------------------------------------------------------------------
    -- S02: pagina vacia con conteos
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6F (idEstudiante, nombre, codigo, registradoPorEstudiante, fechaRegistroUtc, esFaltante, fueMarcadoAlCerrar, totalRegistros,
        totalEstudiantes, totalPresentes, totalAusentes, totalExcusas, totalSinRegistro, totalMarcadosAlCerrar)
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idToma = @t1,
        @busqueda = N'zzqx_no_existe%';
    IF (SELECT COUNT(*) FROM #p6F) <> 1
       OR NOT EXISTS (SELECT 1 FROM #p6F WHERE idEstudiante IS NULL AND totalRegistros = 0 AND totalEstudiantes = 4 AND totalPresentes = 1
                      AND totalAusentes = 1 AND totalExcusas = 1 AND totalSinRegistro = 1)
        THROW 56620, 'TEST FAILED PAG6_S02_TOMA_PAGINA_VACIA', 1;
    TRUNCATE TABLE #p6F;
    PRINT 'TEST_PASS:PAG6_S02_TOMA_PAGINA_VACIA';

    -- ----------------------------------------------------------------------------------------------------------
    -- S03: FALTANTES
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6L EXEC dbo.usp_marcar_asistencias_toma_masivo @idToma = @t1, @accion = 'faltantes', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    IF NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 1 AND totalRegistros = 1 AND idToma = @t1 AND idSesion = @s AND idGrupo = @g
                   AND mt LIKE N'DBCODE=TOM[_]010|%')
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_detalle_asistencia_v2 v INNER JOIN dbo.EstudianteGrupo eg ON eg.id = v.idEstudianteGrupo
                      INNER JOIN dbo.DetalleAsistencia da ON da.id = v.id
                      WHERE v.idToma = @t1 AND eg.estudiante = @e4 AND v.codigoRazonCausa = N'SJC' AND da.registradoPorEstudiante = 0)
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_detalle_asistencia_v2 v INNER JOIN dbo.EstudianteGrupo eg ON eg.id = v.idEstudianteGrupo
                      WHERE v.idToma = @t1 AND eg.estudiante = @e1 AND v.codigoRazonCausa = N'AN')
       OR EXISTS (SELECT 1 FROM dbo.DetalleAsistencia da INNER JOIN dbo.Asistencia a ON a.id = da.asistencia
                  WHERE da.toma = @t1 AND a.estudianteGrupo = (SELECT idEG FROM #p6Est WHERE n = 5))
        THROW 56630, 'TEST FAILED PAG6_S03_MASIVO_FALTANTES', 1;
    TRUNCATE TABLE #p6L;
    PRINT 'TEST_PASS:PAG6_S03_MASIVO_FALTANTES';

    -- ----------------------------------------------------------------------------------------------------------
    -- S04: PRESENTES (e2 y e4 pasan a AN; e3 conserva la excusa); repetirlo no cambia a nadie
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6L EXEC dbo.usp_marcar_asistencias_toma_masivo @idToma = @t1, @accion = 'PRESENTES', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    IF NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 1 AND totalRegistros = 2)
       OR (SELECT COUNT(*) FROM dbo.uv_detalle_asistencia_v2 v INNER JOIN dbo.EstudianteGrupo eg ON eg.id = v.idEstudianteGrupo
           WHERE v.idToma = @t1 AND eg.estudiante IN (@e1, @e2, @e4) AND v.codigoRazonCausa = N'AN') <> 3
       OR NOT EXISTS (SELECT 1 FROM dbo.uv_detalle_asistencia_v2 v INNER JOIN dbo.EstudianteGrupo eg ON eg.id = v.idEstudianteGrupo
                      WHERE v.idToma = @t1 AND eg.estudiante = @e3 AND v.codigoRazonCausa = N'EX')
        THROW 56640, 'TEST FAILED PAG6_S04_MASIVO_PRESENTES', 1;
    TRUNCATE TABLE #p6L;
    INSERT INTO #p6L EXEC dbo.usp_marcar_asistencias_toma_masivo @idToma = @t1, @accion = 'PRESENTES', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    IF NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 1 AND totalRegistros = 0)
        THROW 56641, 'TEST FAILED PAG6_S04_MASIVO_PRESENTES (repetido)', 1;
    TRUNCATE TABLE #p6L;
    PRINT 'TEST_PASS:PAG6_S04_MASIVO_PRESENTES';

    -- ----------------------------------------------------------------------------------------------------------
    -- S05: rechazos del comando
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6L EXEC dbo.usp_marcar_asistencias_toma_masivo @idToma = @t1, @accion = 'TODOS', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    IF NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 0 AND totalRegistros IS NULL AND idToma IS NULL AND mt LIKE N'DBCODE=GEN[_]002|%')
        THROW 56650, 'TEST FAILED PAG6_S05_MASIVO_RECHAZOS (accion)', 1;
    TRUNCATE TABLE #p6L;
    INSERT INTO #p6L EXEC dbo.usp_marcar_asistencias_toma_masivo @idToma = @t1, @accion = 'FALTANTES', @idCorrelacion = @corr, @idUsuarioEjecutor = @uX;
    IF NOT EXISTS (SELECT 1 FROM #p6L WHERE estado = 0 AND totalRegistros IS NULL)
        THROW 56651, 'TEST FAILED PAG6_S05_MASIVO_RECHAZOS (docente ajeno)', 1;
    TRUNCATE TABLE #p6L;
    PRINT 'TEST_PASS:PAG6_S05_MASIVO_RECHAZOS';

    -- ----------------------------------------------------------------------------------------------------------
    -- S06: resumen paginado (segunda toma sin registros: estado null en el JSON)
    -- ----------------------------------------------------------------------------------------------------------
    -- E2E P2 (V2B-112, migracion 116): una toma recien abierta no se cierra para abrir otra (TOM_013); la prueba da por transcurrido el tiempo minimo.
    UPDATE dbo.TomaAsistencia SET fechaAperturaUtc = DATEADD(MINUTE, -5, fechaAperturaUtc) WHERE id = @t1;
    INSERT INTO #p6A EXEC dbo.usp_abrir_toma_asistencia @idSesion = @s, @codigoModo = N'MANUAL', @idCorrelacion = @corr, @idUsuarioEjecutor = @uD;
    SET @t2 = (SELECT idToma FROM #p6A WHERE estado = 1);
    TRUNCATE TABLE #p6A;
    IF @t2 IS NULL
        THROW 56660, 'TEST FAILED PAG6_S06_RESUMEN_PAGINADO: no se pudo abrir la toma 2.', 1;
    INSERT INTO #p6Rv EXEC dbo.usp_consultar_resumen_tomas_sesion @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s;
    INSERT INTO #p6R (idEstudiante, nombre, minutosSesion, minutosAsistidos, minutosFalta, minutosExcusa, minutosSinRegistro, codigoEstado,
        tomasAusentes, estadosTomasJson, totalRegistros)
    EXEC dbo.usp_consultar_resumen_tomas_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s;
    IF (SELECT COUNT(*) FROM #p6R) <> 4 OR EXISTS (SELECT 1 FROM #p6R WHERE totalRegistros <> 4)
       OR EXISTS (SELECT 1 FROM #p6R r WHERE NOT EXISTS (SELECT 1 FROM #p6Rv v WHERE v.idEstudiante = r.idEstudiante AND v.nombre = r.nombre
                  AND v.minutosSesion = r.minutosSesion AND v.minutosAsistidos = r.minutosAsistidos AND v.minutosFalta = r.minutosFalta
                  AND v.minutosExcusa = r.minutosExcusa AND v.minutosSinRegistro = r.minutosSinRegistro AND v.codigoEstado = r.codigoEstado
                  AND v.tomasAusentes = r.tomasAusentes))
       OR EXISTS (SELECT 1 FROM #p6R WHERE (SELECT COUNT(*) FROM OPENJSON(estadosTomasJson)) <> 2)
       OR NOT EXISTS (SELECT 1 FROM #p6R r CROSS APPLY OPENJSON(r.estadosTomasJson) WITH (idToma UNIQUEIDENTIFIER, codigo NVARCHAR(10)) j
                      WHERE r.idEstudiante = @e3 AND j.idToma = @t1 AND j.codigo = N'EX')
       OR EXISTS (SELECT 1 FROM #p6R r CROSS APPLY OPENJSON(r.estadosTomasJson) WITH (idToma UNIQUEIDENTIFIER, codigo NVARCHAR(10)) j
                  WHERE j.idToma = @t2 AND j.codigo IS NOT NULL)
       OR EXISTS (SELECT 1 FROM #p6R a JOIN #p6R b ON b.fila = a.fila + 1 WHERE b.nombre < a.nombre)
       OR EXISTS (SELECT 1 FROM #p6R WHERE minutosSesion IS NULL OR minutosAsistidos IS NULL OR minutosFalta IS NULL OR minutosExcusa IS NULL
                  OR minutosSinRegistro IS NULL OR codigoEstado IS NULL OR tomasAusentes IS NULL)
        THROW 56661, 'TEST FAILED PAG6_S06_RESUMEN_PAGINADO (paridad y JSON)', 1;
    TRUNCATE TABLE #p6R;
    INSERT INTO #p6R (idEstudiante, nombre, minutosSesion, minutosAsistidos, minutosFalta, minutosExcusa, minutosSinRegistro, codigoEstado,
        tomasAusentes, estadosTomasJson, totalRegistros)
    EXEC dbo.usp_consultar_resumen_tomas_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s, @busqueda = N'PAGSEISD';
    IF (SELECT COUNT(*) FROM #p6R) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6R WHERE idEstudiante = @e4 AND totalRegistros = 1)
        THROW 56662, 'TEST FAILED PAG6_S06_RESUMEN_PAGINADO (busqueda)', 1;
    TRUNCATE TABLE #p6R;
    INSERT INTO #p6R (idEstudiante, nombre, minutosSesion, minutosAsistidos, minutosFalta, minutosExcusa, minutosSinRegistro, codigoEstado,
        tomasAusentes, estadosTomasJson, totalRegistros)
    EXEC dbo.usp_consultar_resumen_tomas_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s, @numeroPagina = 2, @tamanoPagina = 2;
    IF (SELECT COUNT(*) FROM #p6R) <> 2 OR EXISTS (SELECT 1 FROM #p6R WHERE totalRegistros <> 4)
       OR NOT EXISTS (SELECT 1 FROM #p6R WHERE idEstudiante = @e4)
        THROW 56663, 'TEST FAILED PAG6_S06_RESUMEN_PAGINADO (pagina)', 1;
    TRUNCATE TABLE #p6R;
    PRINT 'TEST_PASS:PAG6_S06_RESUMEN_PAGINADO';

    -- ----------------------------------------------------------------------------------------------------------
    -- S07: detalle de la sesion (ultimo estado: e2 AN tras PRESENTES; e3 EX)
    -- ----------------------------------------------------------------------------------------------------------
    INSERT INTO #p6D (idEstudiante, documento, nombreCompleto, codigo, totalRegistros)
    EXEC dbo.usp_consultar_registros_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s, @tamanoPagina = 50;
    IF (SELECT COUNT(*) FROM #p6D) <> 4 OR EXISTS (SELECT 1 FROM #p6D WHERE totalRegistros <> 4 OR documento IS NULL OR codigo IS NULL)
       OR NOT EXISTS (SELECT 1 FROM #p6D WHERE idEstudiante = @e3 AND codigo = N'EX' AND documento = @doc3)
       OR NOT EXISTS (SELECT 1 FROM #p6D WHERE idEstudiante = @e2 AND codigo = N'AN')
       OR EXISTS (SELECT 1 FROM #p6D a JOIN #p6D b ON b.fila = a.fila + 1 WHERE b.nombreCompleto < a.nombreCompleto)
        THROW 56670, 'TEST FAILED PAG6_S07_REGISTROS_SESION (lista)', 1;
    TRUNCATE TABLE #p6D;
    INSERT INTO #p6D (idEstudiante, documento, nombreCompleto, codigo, totalRegistros)
    EXEC dbo.usp_consultar_registros_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s, @busqueda = @doc3;
    IF (SELECT COUNT(*) FROM #p6D) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6D WHERE idEstudiante = @e3 AND totalRegistros = 1)
        THROW 56671, 'TEST FAILED PAG6_S07_REGISTROS_SESION (documento)', 1;
    TRUNCATE TABLE #p6D;
    INSERT INTO #p6D (idEstudiante, documento, nombreCompleto, codigo, totalRegistros)
    EXEC dbo.usp_consultar_registros_sesion_paginado @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @idSesion = @s, @busqueda = N'pagseisa',
        @numeroPagina = 1, @tamanoPagina = 1;
    IF (SELECT COUNT(*) FROM #p6D) <> 1 OR NOT EXISTS (SELECT 1 FROM #p6D WHERE idEstudiante = @e1 AND totalRegistros = 1)
        THROW 56672, 'TEST FAILED PAG6_S07_REGISTROS_SESION (nombre y pagina)', 1;
    TRUNCATE TABLE #p6D;
    PRINT 'TEST_PASS:PAG6_S07_REGISTROS_SESION';

    -- ----------------------------------------------------------------------------------------------------------
    -- S10: interno de validacion compartido por el resumen y el detalle de la sesion
    -- ----------------------------------------------------------------------------------------------------------
    DECLARE @vPatron NVARCHAR(220), @vOffset INT, @vMu NVARCHAR(4000), @vMt NVARCHAR(4000), @vEstado BIT;
    EXEC dbo.usp_validar_consulta_sesion_docente_paginada_interno
        @idSesion = @s, @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @numeroPagina = 3, @tamanoPagina = 10, @busqueda = N' a%b_c ',
        @patron = @vPatron OUTPUT, @offset = @vOffset OUTPUT,
        @mensajeUsuarioResultado = @vMu OUTPUT, @mensajeTecnicoResultado = @vMt OUTPUT, @estadoResultado = @vEstado OUTPUT;
    IF @vEstado <> 1 OR @vOffset <> 20 OR @vPatron <> N'%A\%B\_C%'
        THROW 56700, 'TEST FAILED PAG6_S10_VALIDAR_SESION_PAG (valido: desplazamiento y patron escapado)', 1;
    EXEC dbo.usp_validar_consulta_sesion_docente_paginada_interno
        @idSesion = @s, @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 10, @busqueda = NULL,
        @patron = @vPatron OUTPUT, @offset = @vOffset OUTPUT,
        @mensajeUsuarioResultado = @vMu OUTPUT, @mensajeTecnicoResultado = @vMt OUTPUT, @estadoResultado = @vEstado OUTPUT;
    IF @vEstado <> 1 OR @vOffset <> 0 OR @vPatron <> N'%%'
        THROW 56701, 'TEST FAILED PAG6_S10_VALIDAR_SESION_PAG (sin busqueda: patron %%)', 1;
    EXEC dbo.usp_validar_consulta_sesion_docente_paginada_interno
        @idSesion = @s, @idUsuarioEjecutor = @uD, @idCorrelacion = @corr, @numeroPagina = 0, @tamanoPagina = 10, @busqueda = NULL,
        @patron = @vPatron OUTPUT, @offset = @vOffset OUTPUT,
        @mensajeUsuarioResultado = @vMu OUTPUT, @mensajeTecnicoResultado = @vMt OUTPUT, @estadoResultado = @vEstado OUTPUT;
    IF @vEstado <> 0 OR @vMt NOT LIKE N'%PAG[_]001%'
        THROW 56702, 'TEST FAILED PAG6_S10_VALIDAR_SESION_PAG (PAG_001)', 1;
    EXEC dbo.usp_validar_consulta_sesion_docente_paginada_interno
        @idSesion = @s, @idUsuarioEjecutor = @corr, @idCorrelacion = @corr, @numeroPagina = 1, @tamanoPagina = 10, @busqueda = NULL,
        @patron = @vPatron OUTPUT, @offset = @vOffset OUTPUT,
        @mensajeUsuarioResultado = @vMu OUTPUT, @mensajeTecnicoResultado = @vMt OUTPUT, @estadoResultado = @vEstado OUTPUT;
    IF @vEstado <> 0
        THROW 56703, 'TEST FAILED PAG6_S10_VALIDAR_SESION_PAG (ejecutor que no es el docente titular)', 1;
    PRINT 'TEST_PASS:PAG6_S10_VALIDAR_SESION_PAG';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @err NVARCHAR(4000) = ERROR_MESSAGE();
    PRINT CONCAT('TEST FAILED: ', @err);
    THROW;
END CATCH;
GO

-- PAG6_S08: rechazos de las lecturas (sin escrituras)
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uDoc UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'DO' ORDER BY idUsuario);
DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_usuario_perfil WHERE codigoPerfil = 'AD' ORDER BY idUsuario);
DECLARE @tomaFixture UNIQUEIDENTIFIER = (SELECT TOP 1 t.id FROM dbo.uv_toma_asistencia_registro t ORDER BY t.id);
DECLARE @fallos INT = 0;
IF @uDoc IS NULL OR @uAdmin IS NULL
    THROW 56680, 'TEST FAILED PAG6_S08: fixture sin docente o administrador.', 1;
BEGIN TRY
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uDoc, @idCorrelacion = @c, @idToma = @tomaFixture, @filtroEstado = 'OTRO';
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH;
BEGIN TRY
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uDoc, @idCorrelacion = @c, @idToma = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH;
BEGIN TRY
    EXEC dbo.usp_consultar_asistencias_toma_filtrada_paginado @idUsuarioEjecutor = @uAdmin, @idCorrelacion = @c, @idToma = @tomaFixture, @tamanoPagina = 0;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH;
BEGIN TRY
    EXEC dbo.usp_consultar_resumen_tomas_sesion_paginado @idUsuarioEjecutor = @uDoc, @idCorrelacion = @c, @idSesion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH;
BEGIN TRY
    EXEC dbo.usp_consultar_registros_sesion_paginado @idUsuarioEjecutor = @uAdmin, @idCorrelacion = @c, @idSesion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH;
IF @fallos <> 5 OR @@TRANCOUNT <> 0
    THROW 56681, 'TEST FAILED: PAG6_S08_RECHAZOS_LECTURA', 1;
PRINT 'TEST_PASS:PAG6_S08_RECHAZOS_LECTURA';
GO

-- PAG6_S09: permisos del rol runtime
IF EXISTS (SELECT 1 FROM (VALUES (N'usp_consultar_asistencias_toma_filtrada_paginado'), (N'usp_marcar_asistencias_toma_masivo'),
                                 (N'usp_consultar_resumen_tomas_sesion_paginado'), (N'usp_consultar_registros_sesion_paginado')) v(nombre)
           WHERE NOT EXISTS (SELECT 1 FROM sys.database_permissions p
                             INNER JOIN sys.database_principals r ON r.principal_id = p.grantee_principal_id
                             WHERE r.name = N'rol_asistencias_runtime' AND p.permission_name = N'EXECUTE' AND p.state = 'G'
                               AND p.major_id = OBJECT_ID(N'dbo.' + v.nombre)))
    THROW 56690, 'TEST FAILED: PAG6_S09_PERMISOS_RUNTIME', 1;
IF EXISTS (SELECT 1 FROM sys.database_permissions p
           INNER JOIN sys.database_principals r ON r.principal_id = p.grantee_principal_id
           WHERE r.name = N'rol_asistencias_runtime' AND p.permission_name = N'EXECUTE'
             AND p.major_id = OBJECT_ID(N'dbo.usp_validar_consulta_sesion_docente_paginada_interno'))
    THROW 56691, 'TEST FAILED: PAG6_S09_PERMISOS_RUNTIME (el interno no se concede al runtime)', 1;
PRINT 'TEST_PASS:PAG6_S09_PERMISOS_RUNTIME';
GO

IF @@TRANCOUNT <> 0
    THROW 56698, 'TEST FAILED PAG6_TRANCOUNT_ZERO: @@TRANCOUNT distinto de 0 al terminar.', 1;
PRINT 'TEST_PASS:PAG6_TRANCOUNT_ZERO';
PRINT 'TEST END: test_pag_servidor_lote6';
GO
