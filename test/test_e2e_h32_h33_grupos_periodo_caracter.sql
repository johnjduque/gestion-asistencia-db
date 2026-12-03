USE [gestionasistenciadb];
GO
-- ============================================================================
-- E2E H-32 / H-33 (migracion 92): usp_consultar_grupos_paginado filtra en la base y dice de que periodo es cada grupo.
--   E2EH32_01_COLUMNAS_PERIODO      dos columnas al final: idPeriodoAcademico y nombrePeriodoAcademico
--   E2EH32_02_FILTRO_PERIODO        @idPeriodoAcademico deja solo los grupos de ese periodo y el total es el del filtro
--   E2EH32_03_BUSQUEDA_SIN_TILDES   nombre del grupo, codigo y asignatura, sin distinguir mayusculas ni tildes
--   E2EH33_01_FILTRO_CARACTER       @codigoCaracter filtra los grupos por el caracter de la asignatura en el programa del coordinador
--   E2EH33_02_CARACTER_VACIO        un caracter vacio equivale a sin filtro; uno inexistente no devuelve filas
--   E2EH33_03_CARACTER_DEL_PROGRAMA el caracter es el del plan del coordinador, no el de otro programa que comparte la asignatura
--   E2EH32_04_PAGINACION_TOTAL      el total es el del filtro y la pagina respeta OFFSET/FETCH
-- Corre en UNA transaccion con ROLLBACK final. Usa el fixture B2NM (asignatura optativa compartida por dos programas).
-- ============================================================================
SET NOCOUNT ON;
SET XACT_ABORT OFF;
PRINT 'TEST START: test_e2e_h32_h33_grupos_periodo_caracter';
BEGIN TRANSACTION;
BEGIN TRY
:r /tmp/test/fixtures/culm001_b2nm_asignatura_compartida.sql
    DECLARE @c UNIQUEIDENTIFIER = NEWID();
    DECLARE @otroPeriodo UNIQUEIDENTIFIER = NEWID();
    DECLARE @grupoG2 UNIQUEIDENTIFIER = NEWID();
    DECLARE @maxCodigo INT = (SELECT ISNULL(MAX(codigo), 0) FROM dbo.PeriodoAcademico);
    DECLARE @caracterOBL UNIQUEIDENTIFIER = (SELECT id FROM dbo.CaracterAsignaturaPlan WHERE codigo = N'OBL');
    DECLARE @nombrePeriodo NVARCHAR(100) = (SELECT nombre FROM dbo.PeriodoAcademico WHERE id = @periodo);
    DECLARE @g TABLE (id UNIQUEIDENTIFIER, codigo INT, nombre NVARCHAR(100), idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(200),
        idDocente UNIQUEIDENTIFIER, capacidadMaximaPermitida INT, estudiantesActivos INT, cuposDisponibles INT, grupoEstaHablitado BIT,
        fechaInicioPeriodoAcademico DATE, fechaFinPeriodoAcademico DATE, totalRegistros INT, idProgramaResponsable UNIQUEIDENTIFIER,
        nombreProgramaResponsable NVARCHAR(200), esResponsable BIT, nombreDocente NVARCHAR(400),
        idPeriodoAcademico UNIQUEIDENTIFIER, nombrePeriodoAcademico NVARCHAR(100));

    -- Un segundo periodo (futuro lejano) con otro grupo de la misma optativa
    INSERT INTO dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio)
    VALUES (@otroPeriodo, @inst, N'H32-OTRO', @maxCodigo + 201, DATEADD(DAY, 400, CAST(SYSUTCDATETIME() AS DATE)), DATEADD(DAY, 520, CAST(SYSUTCDATETIME() AS DATE)), 2996);
    INSERT INTO dbo.Grupo (id, asignatura, periodoAcademico, codigo, nombre, cantidadEstudiantes, cantidadEstudiantesFinalizaron,
        cantidadEstudiantesCancelaronVoluntadPropia, cantidadEstudiantesCancelaronAutomaticamente, docente)
    VALUES (@grupoG2, @asigOPT, @otroPeriodo, @codGrupo + 1, N'B2NM-G2', 25, 0, 0, 0, @docT);
    -- El coordinador A coordina tambien el programa B para ver ambos grupos (como en W2A)
    UPDATE dbo.Programa SET coordinador = (SELECT c.id FROM dbo.Coordinador c WHERE c.usuario = @uCA) WHERE id = @progB;

    -- ======================================================= H-32: periodo en la fila y filtro por periodo
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG AND idPeriodoAcademico = @periodo AND nombrePeriodoAcademico = @nombrePeriodo)
       OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2 AND idPeriodoAcademico = @otroPeriodo AND nombrePeriodoAcademico = N'H32-OTRO')
        THROW 57101, 'TEST FAILED E2EH32_01: cada grupo debe traer el id y el nombre de su periodo.', 1;
    IF EXISTS (SELECT 1 FROM @g WHERE idPeriodoAcademico IS NULL OR nombrePeriodoAcademico IS NULL)
        THROW 57102, 'TEST FAILED E2EH32_01: ningun grupo queda sin periodo.', 1;
    PRINT 'TEST_PASS:E2EH32_01_COLUMNAS_PERIODO';

    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idPeriodoAcademico = @otroPeriodo, @numeroPagina = 1, @tamanoPagina = 100;
    IF (SELECT COUNT(*) FROM @g) <> 1 OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2) OR (SELECT MAX(totalRegistros) FROM @g) <> 1
        THROW 57103, 'TEST FAILED E2EH32_02: con el periodo H32-OTRO solo sale su grupo y el total es 1.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @idPeriodoAcademico = @periodo, @numeroPagina = 1, @tamanoPagina = 100;
    IF EXISTS (SELECT 1 FROM @g WHERE idPeriodoAcademico <> @periodo) OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG) OR EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2)
        THROW 57104, 'TEST FAILED E2EH32_02: con el periodo del grupo G no sale ningun grupo de otro periodo.', 1;
    PRINT 'TEST_PASS:E2EH32_02_FILTRO_PERIODO';

    -- ======================================================= H-32: busqueda por nombre, codigo o asignatura sin tildes
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @filtroTexto = N'b2nm-g2', @numeroPagina = 1, @tamanoPagina = 100;
    IF (SELECT COUNT(*) FROM @g) <> 1 OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2)
        THROW 57105, 'TEST FAILED E2EH32_03: la busqueda por nombre del grupo no distingue mayusculas.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @filtroTexto = N'OPTATÍVA', @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG) OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2) OR EXISTS (SELECT 1 FROM @g WHERE idAsignatura <> @asigOPT)
        THROW 57106, 'TEST FAILED E2EH32_03: la busqueda por asignatura no distingue tildes ni mayusculas.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @filtroTexto = @codGrupo, @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG) OR EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2 AND codigo <> @codGrupo + 1)
        THROW 57107, 'TEST FAILED E2EH32_03: la busqueda por codigo encuentra el grupo.', 1;
    PRINT 'TEST_PASS:E2EH32_03_BUSQUEDA_SIN_TILDES';

    -- ======================================================= H-33: filtro por caracter de la asignatura
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @numeroPagina = 1, @tamanoPagina = 100;
    DECLARE @totalTodos INT = (SELECT MAX(totalRegistros) FROM @g), @totalOpt INT, @totalObl INT;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'OPT', @numeroPagina = 1, @tamanoPagina = 100;
    SELECT @totalOpt = MAX(totalRegistros) FROM @g;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG) OR NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG2)
        THROW 57108, 'TEST FAILED E2EH33_01: con OPT salen los dos grupos de la optativa.', 1;
    IF EXISTS (SELECT 1 FROM @g g WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                                                    WHERE v.idAsignatura = g.idAsignatura AND v.codigoCaracter = N'OPT' AND v.estaActivoVinculo = 1
                                                      AND v.idPrograma IN (SELECT cp.idPrograma FROM dbo.ufn_programas_coordinador(@uCA) cp)))
       OR @totalOpt <> (SELECT COUNT(*) FROM @g)
        THROW 57109, 'TEST FAILED E2EH33_01: el filtro OPT solo devuelve grupos de asignaturas optativas y su total.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'OBL', @numeroPagina = 1, @tamanoPagina = 100;
    SELECT @totalObl = MAX(totalRegistros) FROM @g;
    IF EXISTS (SELECT 1 FROM @g WHERE idAsignatura = @asigOPT) OR @totalOpt + ISNULL(@totalObl, 0) <> @totalTodos
        THROW 57110, 'TEST FAILED E2EH33_01: OBL no trae la optativa y los totales por caracter suman el total sin filtro.', 1;
    PRINT 'TEST_PASS:E2EH33_01_FILTRO_CARACTER';

    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'   ', @numeroPagina = 1, @tamanoPagina = 100;
    IF (SELECT MAX(totalRegistros) FROM @g) <> @totalTodos
        THROW 57111, 'TEST FAILED E2EH33_02: un caracter vacio equivale a sin filtro.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'ZZZ', @numeroPagina = 1, @tamanoPagina = 100;
    IF EXISTS (SELECT 1 FROM @g) THROW 57112, 'TEST FAILED E2EH33_02: un caracter inexistente no devuelve filas.', 1;
    PRINT 'TEST_PASS:E2EH33_02_CARACTER_VACIO';

    -- El caracter es el del plan del coordinador: en el programa A la asignatura pasa a ser obligatoria y en el B sigue optativa
    UPDATE dbo.AsignaturaPlanEstudio SET caracter = @caracterOBL WHERE asignatura = @asigOPT AND semestrePlanEstudio = @speA;
    UPDATE dbo.Programa SET coordinador = @coordB WHERE id = @progB;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'OPT', @numeroPagina = 1, @tamanoPagina = 100;
    IF EXISTS (SELECT 1 FROM @g WHERE idAsignatura = @asigOPT)
        THROW 57113, 'TEST FAILED E2EH33_03: para el coordinador de A la asignatura es obligatoria y no debe salir con OPT.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCA, @idCorrelacion = @c, @codigoCaracter = N'OBL', @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG)
        THROW 57114, 'TEST FAILED E2EH33_03: para el coordinador de A el grupo de la asignatura obligatoria sale con OBL.', 1;
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCB, @idCorrelacion = @c, @codigoCaracter = N'OPT', @numeroPagina = 1, @tamanoPagina = 100;
    IF NOT EXISTS (SELECT 1 FROM @g WHERE id = @grupoG)
        THROW 57115, 'TEST FAILED E2EH33_03: para el coordinador de B la asignatura sigue siendo optativa.', 1;
    PRINT 'TEST_PASS:E2EH33_03_CARACTER_DEL_PROGRAMA';

    -- ======================================================= H-32: paginacion con el total del filtro
    DELETE FROM @g;
    INSERT INTO @g EXEC dbo.usp_consultar_grupos_paginado @idUsuarioEjecutor = @uCB, @idCorrelacion = @c, @filtroTexto = N'B2NM', @numeroPagina = 2, @tamanoPagina = 1;
    IF (SELECT COUNT(*) FROM @g) <> 1 OR (SELECT MAX(totalRegistros) FROM @g) <> 2
        THROW 57116, 'TEST FAILED E2EH32_04: con dos coincidencias y tamano 1, la pagina 2 trae una fila y el total es 2.', 1;
    PRINT 'TEST_PASS:E2EH32_04_PAGINACION_TOTAL';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @msg NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' [', ISNULL(ERROR_PROCEDURE(), N'lote'), N':', ERROR_LINE(), N']');
    THROW 57199, @msg, 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @@TRANCOUNT <> 0 THROW 57198, 'TEST FAILED E2EH32_TRANCOUNT: la transaccion no se revirtio.', 1;
PRINT 'TEST_PASS:E2EH32_TRANCOUNT_ZERO';
GO
