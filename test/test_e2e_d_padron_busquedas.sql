USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
-- Campana E2E 2026-11-30, paquete D (padron y busquedas). Fixture de asignatura compartida de B2NM; todo en una transaccion revertida.
--   E2ED_H24_01_ADMIN_SIN_GRUPOS               un estudiante con EstudiantePrograma y sin grupos aparece en el buscador del administrador (totalGrupos = 0)
--   E2ED_H24_02_COORDINADOR_PADRON_SIN_GRUPOS  y en el directorio del coordinador filtrado por su programa
--   E2ED_H24_03_DECANO_SIN_GRUPOS              y en el directorio del decano
--   E2ED_H24_04_UV_ESTUDIANTE_SIN_GRUPO        uv_estudiante lo expone con grupo NULL y sin tocar las filas por grupo de quien si tiene matricula
--   E2ED_H59_01_KPI_UNIVERSO_LISTADOS          las bases de las tarjetas (estudiantes, docentes, decanos) crecen con cada persona nueva de su listado
--   E2ED_H28_01_ESTUDIANTES_TILDES             el buscador de estudiantes ignora tildes y la enie en los dos sentidos
--   E2ED_H28_02_DOCENTES_ASIGNATURAS_TILDES    docentes y asignaturas del administrador ignoran tildes
--   E2ED_H28_03_PADRON_GRUPO_TILDES            el padron del grupo del docente ignora tildes
--   E2ED_H30_01_BUSQUEDA_POR_CORREO            el buscador del administrador acepta el correo
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_d_padron_busquedas';
DROP TABLE IF EXISTS #adm; DROP TABLE IF EXISTS #dir; DROP TABLE IF EXISTS #dec; DROP TABLE IF EXISTS #k; DROP TABLE IF EXISTS #doc; DROP TABLE IF EXISTS #asi; DROP TABLE IF EXISTS #pad;
GO
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_b2nm_asignatura_compartida.sql
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    DECLARE @msg NVARCHAR(4000);
    DECLARE @nomA NVARCHAR(200) = (SELECT nombre FROM dbo.Programa WHERE id = @progA);
    CREATE TABLE #adm (idEstudiante UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion INT, nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
        estaActivoUsuario BIT, facultades NVARCHAR(MAX), programas NVARCHAR(MAX), totalGrupos INT, totalRegistros INT,
        primerNombre NVARCHAR(100), segundoNombre NVARCHAR(100), primerApellido NVARCHAR(100), segundoApellido NVARCHAR(100), tipoIdentificacion NVARCHAR(20), correoConfirmado BIT);
    CREATE TABLE #dir (id UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, tipoIdentificacionId UNIQUEIDENTIFIER, numeroIdentificacion INT, primerApellido NVARCHAR(100),
        segundoApellido NVARCHAR(100), primerNombre NVARCHAR(100), segundoNombre NVARCHAR(100), nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
        estaActivoUsuario BIT, totalRegistros INT, idPrograma UNIQUEIDENTIFIER, nombrePrograma NVARCHAR(200), semestreActual INT);
    CREATE TABLE #dec (idEstudiante UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion INT, nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
        estaActivoUsuario BIT, programas NVARCHAR(MAX), totalGrupos INT, totalRegistros INT, codigoTipoIdentificacion NVARCHAR(20));
    CREATE TABLE #k (idInstitucion UNIQUEIDENTIFIER, nombreInstitucion NVARCHAR(200), idPeriodoAcademico UNIQUEIDENTIFIER, nombrePeriodoAcademico NVARCHAR(200),
        totalFacultades INT, totalProgramas INT, totalEstudiantes INT, estudiantesRegulares INT, estudiantesRiesgo INT, estudiantesPerdida INT, tasaRetencion DECIMAL(5,2),
        sesionesEjecutadas INT, faltasSinJustaCausa INT, porcentajeAusentismo DECIMAL(5,2), porcentajeAsistencia DECIMAL(5,2),
        sesionesVencidas INT, sesionesConRegistro INT, porcentajeCumplimiento DECIMAL(5,2),
        estudiantesConMatriculaActiva INT, estudiantesRegistrados INT, docentesConGrupoActivo INT, docentesRegistrados INT,
        umbralAdvertencia DECIMAL(5,2), umbralPerdida DECIMAL(5,2),
        tomasDictadas INT, horasDictadas DECIMAL(12,6), horasFalta DECIMAL(12,6), totalDecanos INT, decanosActivos INT, facultadesActivas INT);
    CREATE TABLE #doc (idDocente UNIQUEIDENTIFIER, idUsuario UNIQUEIDENTIFIER, numeroIdentificacion BIGINT, nombreCompleto NVARCHAR(250), correo NVARCHAR(255),
        estaActivoUsuario BIT, programas NVARCHAR(MAX), totalProgramas INT, totalGrupos INT, totalRegistros INT, tieneVinculoActivo BIT,
        primerNombre NVARCHAR(100), segundoNombre NVARCHAR(100), primerApellido NVARCHAR(100), segundoApellido NVARCHAR(100),
        idTipoIdentificacion UNIQUEIDENTIFIER, codigoTipoIdentificacion NVARCHAR(20));
    CREATE TABLE #asi (idAsignatura UNIQUEIDENTIFIER, codigo NVARCHAR(50), nombre NVARCHAR(50), credito INT, nombreArea NVARCHAR(100),
        nombreComponente NVARCHAR(100), planes NVARCHAR(1000), totalPlanes INT, estaActivaAsignatura BIT, totalRegistros INT);
    CREATE TABLE #pad (id UNIQUEIDENTIFIER, idEstudiante UNIQUEIDENTIFIER, documento NVARCHAR(20), nombreCompleto NVARCHAR(400), correo NVARCHAR(320),
        codigoEstado NVARCHAR(20), nombreEstado NVARCHAR(100), totalRegistros INT);

    -- Linea base de las tarjetas del administrador antes de agregar personas
    INSERT #k EXEC dbo.usp_consultar_kpis_institucion @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c;
    DECLARE @baseEst INT = (SELECT estudiantesRegistrados FROM #k), @baseDoc INT = (SELECT docentesRegistrados FROM #k),
            @baseDec INT = (SELECT totalDecanos FROM #k), @baseDecAct INT = (SELECT decanosActivos FROM #k);
    TRUNCATE TABLE #k;

    -- Personas nuevas: Miguel Garcia (programa A, sin grupos), Nuria Castano (idem, con enie), Marta Garcia (ASCII, programa A),
    -- Sofia Velez (programa A y matriculada en el grupo G), Julian Perez (docente con vinculo en A), un decano sin facultad y una asignatura con tilde.
    DECLARE @uM UNIQUEIDENTIFIER = NEWID(), @uN UNIQUEIDENTIFIER = NEWID(), @uK UNIQUEIDENTIFIER = NEWID(), @uS UNIQUEIDENTIFIER = NEWID(),
            @uJ UNIQUEIDENTIFIER = NEWID(), @uDs UNIQUEIDENTIFIER = NEWID();
    DECLARE @eM UNIQUEIDENTIFIER = NEWID(), @eN UNIQUEIDENTIFIER = NEWID(), @eK UNIQUEIDENTIFIER = NEWID(), @eS UNIQUEIDENTIFIER = NEWID();
    DECLARE @dJ UNIQUEIDENTIFIER = NEWID(), @decS UNIQUEIDENTIFIER = NEWID(), @asigE UNIQUEIDENTIFIER = NEWID();
    INSERT INTO dbo.Usuario (id, tipoIdIdentificacion, numeroIdentificacion, primerApellido, segundoApellido, primerNombre, segundoNombre, correo, correoConfirmado, estado)
    VALUES (@uM,  @tipoCC, 1950000011, N'García',  N'Ríos',  N'Miguel', N'', N'miguel.e2ed@fixture.invalid', 1, 1),
           (@uN,  @tipoCC, 1950000012, N'Castaño', N'',      N'Nuria',  N'', N'nuria.e2ed@fixture.invalid', 1, 1),
           (@uK,  @tipoCC, 1950000013, N'Garcia',  N'Lopez', N'Marta',  N'', N'marta.e2ed@fixture.invalid', 1, 1),
           (@uS,  @tipoCC, 1950000014, N'Vélez',   N'',      N'Sofía',  N'', N'sofia.e2ed@fixture.invalid', 1, 1),
           (@uJ,  @tipoCC, 1950000015, N'Pérez',   N'',      N'Julián', N'', N'julian.e2ed@fixture.invalid', 1, 1),
           (@uDs, @tipoCC, 1950000016, N'Sinfacultad', N'',  N'Decano', N'', N'decano.e2ed@fixture.invalid', 1, 1);
    INSERT INTO dbo.Estudiante (id, usuario) VALUES (@eM, @uM), (@eN, @uN), (@eK, @uK), (@eS, @uS);
    INSERT INTO dbo.EstudiantePrograma (id, estudiante, programa) VALUES (NEWID(), @eM, @progA), (NEWID(), @eN, @progA), (NEWID(), @eK, @progA), (NEWID(), @eS, @progA);
    INSERT INTO dbo.EstudianteGrupo (id, estado, estudiante, grupo) VALUES (NEWID(), @estA, @eS, @grupoG);
    INSERT INTO dbo.Docente (id, usuario) VALUES (@dJ, @uJ);
    INSERT INTO dbo.DocentePrograma (id, docente, programa, estado, fechaVinculacionUtc) VALUES (NEWID(), @dJ, @progA, 1, SYSUTCDATETIME());
    INSERT INTO dbo.Decano (id, usuario) VALUES (@decS, @uDs);
    INSERT INTO dbo.Asignatura (id, codigo, nombre, credito, area, componente, estado) VALUES (@asigE, N'E2ED-ETI', N'Ética E2ED', 3, @area, @comp, 1);
    INSERT INTO dbo.AsignaturaPlanEstudio (id, asignatura, semestrePlanEstudio, caracter, estaActivo, fechaVinculacionUtc) VALUES (NEWID(), @asigE, @speA, @caracterOPT, 1, '2020-01-01');

    -- ------------------------------------------------------------------ H24_01
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 50,
        @busqueda = N'1950000011', @idFacultad = NULL, @estaActivo = NULL;
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eM AND totalGrupos = 0 AND programas = @nomA)
        THROW 55201, 'TEST FAILED: E2ED_H24_01 un estudiante con programa y sin grupos debe aparecer en el buscador del administrador con totalGrupos = 0 y su programa.', 1;
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 50,
        @busqueda = N'1950000011', @idFacultad = @fac, @estaActivo = NULL;
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eM)
        THROW 55202, 'TEST FAILED: E2ED_H24_01 el filtro por facultad debe incluir al estudiante sin grupos vinculado a un programa de esa facultad.', 1;
    PRINT 'TEST_PASS:E2ED_H24_01_ADMIN_SIN_GRUPOS';

    -- ------------------------------------------------------------------ H24_02
    INSERT #dir EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idPrograma = @progA, @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM #dir WHERE id = @eM AND idPrograma = @progA) OR NOT EXISTS (SELECT 1 FROM #dir WHERE id = @eA)
        THROW 55211, 'TEST FAILED: E2ED_H24_02 el padron del coordinador filtrado por su programa debe incluir al estudiante sin grupos y al matriculado.', 1;
    IF (SELECT COUNT(*) FROM #dir) <> (SELECT COUNT(DISTINCT estudiante) FROM dbo.EstudiantePrograma WHERE programa = @progA)
        THROW 55212, 'TEST FAILED: E2ED_H24_02 el padron del programa debe tener tantos estudiantes como EstudiantePrograma distintos.', 1;
    PRINT 'TEST_PASS:E2ED_H24_02_COORDINADOR_PADRON_SIN_GRUPOS';

    -- ------------------------------------------------------------------ H24_03
    INSERT #dec EXEC dbo.usp_consultar_estudiantes_facultad_paginado @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 50,
        @busqueda = N'1950000011', @idPrograma = NULL, @estaActivo = NULL;
    IF NOT EXISTS (SELECT 1 FROM #dec WHERE idEstudiante = @eM AND totalGrupos = 0 AND programas = @nomA)
        THROW 55221, 'TEST FAILED: E2ED_H24_03 el decano debe ver al estudiante de su facultad que aun no tiene grupos.', 1;
    PRINT 'TEST_PASS:E2ED_H24_03_DECANO_SIN_GRUPOS';

    -- ------------------------------------------------------------------ H24_04
    IF (SELECT COUNT(*) FROM dbo.uv_estudiante WHERE id = @eM AND idPrograma = @progA AND idGrupo IS NULL AND tieneVinculoPrograma = 1) <> 1
       OR EXISTS (SELECT 1 FROM dbo.uv_estudiante WHERE id = @eS AND idGrupo IS NULL)
       OR (SELECT COUNT(*) FROM dbo.uv_estudiante WHERE id = @eA AND idGrupo = @grupoG) <> 2
       OR EXISTS (SELECT 1 FROM dbo.uv_estudiante WHERE id = @eA AND idGrupo IS NULL)
        THROW 55231, 'TEST FAILED: E2ED_H24_04 uv_estudiante debe dar una fila sin grupo solo a quien no tiene matriculas en el programa y conservar las filas por grupo (A: grupo G en los dos programas de la asignatura compartida).', 1;
    PRINT 'TEST_PASS:E2ED_H24_04_UV_ESTUDIANTE_SIN_GRUPO';

    -- ------------------------------------------------------------------ H59_01
    INSERT #k EXEC dbo.usp_consultar_kpis_institucion @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c;
    IF NOT EXISTS (SELECT 1 FROM #k WHERE estudiantesRegistrados = @baseEst + 4 AND docentesRegistrados = @baseDoc + 1 AND totalDecanos = @baseDec + 1 AND decanosActivos = @baseDecAct + 1)
    BEGIN
        SET @msg = CONCAT(N'TEST FAILED: E2ED_H59_01 las bases de las tarjetas deben crecer con cada persona nueva de su listado: estudiantes ', @baseEst, N'->',
            (SELECT estudiantesRegistrados FROM #k), N' (+4), docentes ', @baseDoc, N'->', (SELECT docentesRegistrados FROM #k), N' (+1), decanos ', @baseDec, N'->',
            (SELECT totalDecanos FROM #k), N' (+1), decanos activos ', @baseDecAct, N'->', (SELECT decanosActivos FROM #k), N' (+1).');
        THROW 55241, @msg, 1;
    END
    PRINT 'TEST_PASS:E2ED_H59_01_KPI_UNIVERSO_LISTADOS';

    -- ------------------------------------------------------------------ H28_01
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'garcia';
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eM) OR NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eK)
        THROW 55251, 'TEST FAILED: E2ED_H28_01 "garcia" debe encontrar tanto a "García" como a "Garcia".', 1;
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'GARCÍA';
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eM) OR NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eK)
        THROW 55252, 'TEST FAILED: E2ED_H28_01 "GARCÍA" debe encontrar tanto a "García" como a "Garcia".', 1;
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'castano';
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eN)
        THROW 55253, 'TEST FAILED: E2ED_H28_01 "castano" debe encontrar a "Castaño" (la enie cuenta como una tilde).', 1;
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'sofia velez';
    IF NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eS)
        THROW 55254, 'TEST FAILED: E2ED_H28_01 "sofia velez" debe encontrar a "Sofía Vélez".', 1;
    -- el directorio del coordinador (LIKE) y el del decano (CHARINDEX) tambien
    TRUNCATE TABLE #dir;
    INSERT #dir EXEC dbo.usp_consultar_directorio_estudiantes_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @nombre = N'castano', @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM #dir WHERE id = @eN)
        THROW 55255, 'TEST FAILED: E2ED_H28_01 el directorio del coordinador debe encontrar "Castaño" con "castano".', 1;
    TRUNCATE TABLE #dec;
    INSERT #dec EXEC dbo.usp_consultar_estudiantes_facultad_paginado @idUsuarioEjecutor = @uDec, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100,
        @busqueda = N'velez', @idPrograma = NULL, @estaActivo = NULL;
    IF NOT EXISTS (SELECT 1 FROM #dec WHERE idEstudiante = @eS)
        THROW 55256, 'TEST FAILED: E2ED_H28_01 el directorio del decano debe encontrar "Vélez" con "velez".', 1;
    PRINT 'TEST_PASS:E2ED_H28_01_ESTUDIANTES_TILDES';

    -- ------------------------------------------------------------------ H28_02
    INSERT #doc EXEC dbo.usp_consultar_docentes_facultad_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'julian perez';
    IF NOT EXISTS (SELECT 1 FROM #doc WHERE idDocente = @dJ)
        THROW 55261, 'TEST FAILED: E2ED_H28_02 "julian perez" debe encontrar al docente "Julián Pérez".', 1;
    INSERT #asi EXEC dbo.usp_buscar_asignaturas_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'etica';
    IF NOT EXISTS (SELECT 1 FROM #asi WHERE idAsignatura = @asigE)
        THROW 55262, 'TEST FAILED: E2ED_H28_02 "etica" debe encontrar la asignatura "Ética E2ED".', 1;
    TRUNCATE TABLE #asi;
    INSERT #asi EXEC dbo.usp_buscar_asignaturas_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = N'ÉTICA E2ED';
    IF NOT EXISTS (SELECT 1 FROM #asi WHERE idAsignatura = @asigE)
        THROW 55263, 'TEST FAILED: E2ED_H28_02 "ÉTICA E2ED" debe encontrar la asignatura "Ética E2ED".', 1;
    PRINT 'TEST_PASS:E2ED_H28_02_DOCENTES_ASIGNATURAS_TILDES';

    -- ------------------------------------------------------------------ H28_03
    INSERT #pad EXEC dbo.usp_consultar_estudiantes_grupo_ambito_paginado @idGrupo = @grupoG, @idUsuarioEjecutor = @uT, @idCorrelacion = @c,
        @numeroPagina = 1, @tamanoPagina = 50, @busqueda = N'velez';
    IF NOT EXISTS (SELECT 1 FROM #pad WHERE idEstudiante = @eS)
        THROW 55271, 'TEST FAILED: E2ED_H28_03 el padron del docente debe encontrar a "Vélez" con "velez".', 1;
    PRINT 'TEST_PASS:E2ED_H28_03_PADRON_GRUPO_TILDES';

    -- ------------------------------------------------------------------ H30_01
    TRUNCATE TABLE #adm;
    INSERT #adm EXEC dbo.usp_buscar_estudiantes_institucion_paginado @idUsuarioEjecutor = @uAdm, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 50,
        @busqueda = N'miguel.e2ed@fixture.invalid';
    IF (SELECT COUNT(*) FROM #adm) <> 1 OR NOT EXISTS (SELECT 1 FROM #adm WHERE idEstudiante = @eM)
        THROW 55281, 'TEST FAILED: E2ED_H30_01 el buscador del administrador debe encontrar al estudiante por su correo.', 1;
    PRINT 'TEST_PASS:E2ED_H30_01_BUSQUEDA_POR_CORREO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @fallo NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 55299, @fallo, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
PRINT 'TEST_PASS:E2ED_TRANCOUNT_ZERO';
GO
