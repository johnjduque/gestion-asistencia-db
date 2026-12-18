-- ============================================================================
-- Pruebas PAG-SERVIDOR lote 1 (2026-12-06): usp_consultar_grupos_docente_paginado y usp_consultar_materias_estudiante_paginado
--   PAG1_S01_GRUPOS_PARIDAD          sin filtros: un grupo por fila, los mismos grupos que uv_docente para el docente
--   PAG1_S02_GRUPOS_PAGINA_Y_TOTAL   tamano 1: una fila y totalRegistros = total de grupos
--   PAG1_S03_GRUPOS_BUSQUEDA         busqueda sin tildes ni mayusculas; sin coincidencias: sin filas
--   PAG1_S04_GRUPOS_NIVEL            filtro por tipo de programa (el del grupo y uno inexistente)
--   PAG1_S04B_GRUPOS_POR_ID          filtro por id de grupo (propio: una fila; inexistente: ninguna)
--   PAG1_S05_MATERIAS_PARIDAD        mismas filas que usp_consultar_materias_estudiante
--   PAG1_S06_MATERIAS_BUSQUEDA       busqueda por nombre del docente y por codigo de la asignatura
--   PAG1_S07_RECHAZOS                perfil equivocado y pagina invalida: THROW (sin filas)
--   PAG1_S08_PERMISOS_RUNTIME        EXECUTE al rol runtime
--   PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE  N-04 (2026-12-17): @soloPeriodoVigente = 1 deja solo los grupos con periodo vigente hoy
--                                    (uv_grupo.grupoEstaHablitado, el mismo criterio de usp_consultar_resumen_grupos_docente); sin el
--                                    filtro siguen todos ("Mis grupos"). Un grupo se pasa a un periodo terminado dentro de una transaccion revertida.
-- Solo lecturas (sin datos basura); S09 escribe dentro de una transaccion que revierte.
-- ============================================================================
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID('tempdb..#pag1Grupos') IS NOT NULL DROP TABLE #pag1Grupos;
CREATE TABLE #pag1Grupos (idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(400), codigoAsignatura NVARCHAR(100),
    idGrupo UNIQUEIDENTIFIER, nombreGrupo NVARCHAR(400), codigoGrupo NVARCHAR(100), idPrograma UNIQUEIDENTIFIER,
    nombrePrograma NVARCHAR(400), idTipoPrograma UNIQUEIDENTIFIER, nombreTipoPrograma NVARCHAR(400), estudiantesActivos INT,
    capacidadMaximaPermitida INT, nombreDocente NVARCHAR(400), idPeriodoAcademico UNIQUEIDENTIFIER,
    nombrePeriodoAcademico NVARCHAR(400), totalRegistros INT);
IF OBJECT_ID('tempdb..#pag1Materias') IS NOT NULL DROP TABLE #pag1Materias;
CREATE TABLE #pag1Materias (idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(400), idGrupo UNIQUEIDENTIFIER,
    nombreGrupo NVARCHAR(400), creditos INT, codigoEstadoMatricula VARCHAR(5), nombreEstadoMatricula NVARCHAR(100),
    esMatriculaActiva BIT, codigoAsignatura NVARCHAR(100), nombreDocente NVARCHAR(400), totalRegistros INT);
IF OBJECT_ID('tempdb..#pag1MateriasBase') IS NOT NULL DROP TABLE #pag1MateriasBase;
CREATE TABLE #pag1MateriasBase (idAsignatura UNIQUEIDENTIFIER, nombreAsignatura NVARCHAR(400), idGrupo UNIQUEIDENTIFIER,
    nombreGrupo NVARCHAR(400), creditos INT, codigoEstadoMatricula VARCHAR(5), nombreEstadoMatricula NVARCHAR(100),
    esMatriculaActiva BIT);
GO

-- PAG1_S01 .. S04: docente con mas grupos
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uDocente UNIQUEIDENTIFIER = (SELECT TOP 1 di.idUsuario FROM dbo.uv_docente_identidad di
    INNER JOIN dbo.uv_grupo g ON g.idDocente = di.id GROUP BY di.idUsuario ORDER BY COUNT(*) DESC, di.idUsuario);
DECLARE @esperados INT = (SELECT COUNT(DISTINCT d.idGrupo) FROM dbo.uv_docente d WHERE d.idUsuario = @uDocente);
DECLARE @nombre NVARCHAR(400);
DECLARE @tipo UNIQUEIDENTIFIER;
IF @uDocente IS NULL OR @esperados = 0
    THROW 54801, 'TEST FAILED: PAG1 fixture sin docente con grupos.', 1;

INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @tamanoPagina = 100, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag1Grupos) <> @esperados
   OR (SELECT COUNT(DISTINCT idGrupo) FROM #pag1Grupos) <> @esperados
   OR EXISTS (SELECT 1 FROM #pag1Grupos WHERE totalRegistros <> @esperados)
   OR EXISTS (SELECT 1 FROM #pag1Grupos p WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_docente d WHERE d.idUsuario = @uDocente AND d.idGrupo = p.idGrupo))
    THROW 54802, 'TEST FAILED: PAG1_S01_GRUPOS_PARIDAD', 1;
PRINT 'TEST_PASS:PAG1_S01_GRUPOS_PARIDAD';

SELECT TOP 1 @nombre = nombreAsignatura, @tipo = idTipoPrograma FROM #pag1Grupos ORDER BY nombreAsignatura;
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @numeroPagina = 1, @tamanoPagina = 1, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag1Grupos) <> 1 OR (SELECT MAX(totalRegistros) FROM #pag1Grupos) <> @esperados
    THROW 54803, 'TEST FAILED: PAG1_S02_GRUPOS_PAGINA_Y_TOTAL', 1;
PRINT 'TEST_PASS:PAG1_S02_GRUPOS_PAGINA_Y_TOTAL';

DECLARE @busqueda NVARCHAR(100) = LOWER(LEFT(@nombre, 4)) COLLATE Latin1_General_100_CI_AS;
SET @busqueda = REPLACE(REPLACE(REPLACE(@busqueda, N'a', N'á'), N'e', N'é'), N'i', N'í');
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @busqueda = @busqueda, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag1Grupos WHERE nombreAsignatura = @nombre)
    THROW 54804, 'TEST FAILED: PAG1_S03_GRUPOS_BUSQUEDA (sin tildes)', 1;
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @busqueda = N'zzqx_no_existe%', @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag1Grupos)
    THROW 54805, 'TEST FAILED: PAG1_S03_GRUPOS_BUSQUEDA (sin coincidencias)', 1;
PRINT 'TEST_PASS:PAG1_S03_GRUPOS_BUSQUEDA';

DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @idTipoPrograma = @tipo, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag1Grupos) OR EXISTS (SELECT 1 FROM #pag1Grupos WHERE idTipoPrograma <> @tipo)
    THROW 54806, 'TEST FAILED: PAG1_S04_GRUPOS_NIVEL', 1;
SET @tipo = NEWID();
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @idTipoPrograma = @tipo, @tamanoPagina = 100, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag1Grupos)
    THROW 54807, 'TEST FAILED: PAG1_S04_GRUPOS_NIVEL (tipo inexistente)', 1;
PRINT 'TEST_PASS:PAG1_S04_GRUPOS_NIVEL';
-- @idGrupo: solo ese grupo del titular; uno ajeno o inexistente no devuelve filas
DECLARE @grupoUno UNIQUEIDENTIFIER;
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @tamanoPagina = 1, @idCorrelacion = @c;
SELECT TOP 1 @grupoUno = idGrupo FROM #pag1Grupos;
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @idGrupo = @grupoUno, @idCorrelacion = @c;
IF (SELECT COUNT(*) FROM #pag1Grupos WHERE idGrupo = @grupoUno AND totalRegistros = 1) <> 1 OR (SELECT COUNT(*) FROM #pag1Grupos) <> 1
    THROW 54808, 'TEST FAILED: PAG1_S04B_GRUPOS_POR_ID', 1;
SET @grupoUno = NEWID();
DELETE FROM #pag1Grupos;
INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @idGrupo = @grupoUno, @idCorrelacion = @c;
IF EXISTS (SELECT 1 FROM #pag1Grupos)
    THROW 54809, 'TEST FAILED: PAG1_S04B_GRUPOS_POR_ID (inexistente)', 1;
PRINT 'TEST_PASS:PAG1_S04B_GRUPOS_POR_ID';
GO

-- PAG1_S05 .. S06: estudiante con mas materias
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uEst UNIQUEIDENTIFIER = (SELECT TOP 1 m.idUsuario FROM dbo.uv_materia_estudiante m
    INNER JOIN dbo.uv_usuario_perfil up ON up.idUsuario = m.idUsuario AND up.codigoPerfil = 'ES'
    GROUP BY m.idUsuario ORDER BY COUNT(*) DESC, m.idUsuario);
DECLARE @docente NVARCHAR(400);
DECLARE @codigo NVARCHAR(100);
IF @uEst IS NULL
    THROW 54811, 'TEST FAILED: PAG1 fixture sin estudiante con materias.', 1;

INSERT INTO #pag1MateriasBase EXEC dbo.usp_consultar_materias_estudiante @idUsuarioEjecutor = @uEst, @idCorrelacion = @c;
INSERT INTO #pag1Materias EXEC dbo.usp_consultar_materias_estudiante_paginado @idUsuario = @uEst, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag1MateriasBase)
   OR EXISTS (SELECT idAsignatura, idGrupo, codigoEstadoMatricula FROM #pag1MateriasBase
              EXCEPT SELECT idAsignatura, idGrupo, codigoEstadoMatricula FROM #pag1Materias)
   OR EXISTS (SELECT idAsignatura, idGrupo, codigoEstadoMatricula FROM #pag1Materias
              EXCEPT SELECT idAsignatura, idGrupo, codigoEstadoMatricula FROM #pag1MateriasBase)
   OR EXISTS (SELECT 1 FROM #pag1Materias WHERE totalRegistros <> (SELECT COUNT(*) FROM #pag1MateriasBase))
    THROW 54812, 'TEST FAILED: PAG1_S05_MATERIAS_PARIDAD', 1;
PRINT 'TEST_PASS:PAG1_S05_MATERIAS_PARIDAD';

SELECT TOP 1 @docente = nombreDocente, @codigo = codigoAsignatura FROM #pag1Materias WHERE nombreDocente IS NOT NULL ORDER BY idGrupo;
DELETE FROM #pag1Materias;
INSERT INTO #pag1Materias EXEC dbo.usp_consultar_materias_estudiante_paginado @idUsuario = @uEst, @busqueda = @docente, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag1Materias WHERE nombreDocente = @docente)
    THROW 54813, 'TEST FAILED: PAG1_S06_MATERIAS_BUSQUEDA (docente)', 1;
DELETE FROM #pag1Materias;
INSERT INTO #pag1Materias EXEC dbo.usp_consultar_materias_estudiante_paginado @idUsuario = @uEst, @busqueda = @codigo, @tamanoPagina = 100, @idCorrelacion = @c;
IF NOT EXISTS (SELECT 1 FROM #pag1Materias WHERE codigoAsignatura = @codigo)
    THROW 54814, 'TEST FAILED: PAG1_S06_MATERIAS_BUSQUEDA (codigo)', 1;
PRINT 'TEST_PASS:PAG1_S06_MATERIAS_BUSQUEDA';
GO

-- PAG1_S07: rechazos (estudiante pidiendo grupos de docente; pagina invalida)
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @uEst UNIQUEIDENTIFIER = (SELECT TOP 1 up.idUsuario FROM dbo.uv_usuario_perfil up WHERE up.codigoPerfil = 'ES'
    AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil x WHERE x.idUsuario = up.idUsuario AND x.codigoPerfil = 'DO') ORDER BY up.idUsuario);
DECLARE @uDoc UNIQUEIDENTIFIER = (SELECT TOP 1 di.idUsuario FROM dbo.uv_docente_identidad di ORDER BY di.idUsuario);
DECLARE @fallos INT = 0;
DELETE FROM #pag1Grupos;
BEGIN TRY
    INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uEst, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDoc, @tamanoPagina = 0, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
BEGIN TRY
    INSERT INTO #pag1Materias EXEC dbo.usp_consultar_materias_estudiante_paginado @idUsuario = @uEst, @numeroPagina = 0, @idCorrelacion = @c;
END TRY
BEGIN CATCH
    SET @fallos += 1;
END CATCH
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @uEst IS NULL OR @fallos <> 3 OR EXISTS (SELECT 1 FROM #pag1Grupos)
    THROW 54821, 'TEST FAILED: PAG1_S07_RECHAZOS', 1;
PRINT 'TEST_PASS:PAG1_S07_RECHAZOS';
GO

-- PAG1_S08: permisos
IF NOT EXISTS (SELECT 1 FROM sys.database_permissions p WHERE p.major_id = OBJECT_ID(N'dbo.usp_consultar_grupos_docente_paginado')
               AND p.permission_name = 'EXECUTE' AND p.state = 'G' AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime'))
   OR NOT EXISTS (SELECT 1 FROM sys.database_permissions p WHERE p.major_id = OBJECT_ID(N'dbo.usp_consultar_materias_estudiante_paginado')
               AND p.permission_name = 'EXECUTE' AND p.state = 'G' AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime'))
    THROW 54831, 'TEST FAILED: PAG1_S08_PERMISOS_RUNTIME', 1;
PRINT 'TEST_PASS:PAG1_S08_PERMISOS_RUNTIME';
GO

-- PAG1_S09 (N-04): el inicio del docente cuenta solo el periodo vigente; "Mis grupos" (sin el filtro) sigue mostrando todos
DECLARE @c UNIQUEIDENTIFIER = NEWID();
DECLARE @idDocente UNIQUEIDENTIFIER, @uDocente UNIQUEIDENTIFIER, @grupoViejo UNIQUEIDENTIFIER;
DECLARE @pViejo UNIQUEIDENTIFIER = NEWID();
DECLARE @todos INT, @vigentes INT, @ok BIT = 0;
DECLARE @universo TABLE (idGrupo UNIQUEIDENTIFIER PRIMARY KEY);
SELECT TOP 1 @idDocente = g.idDocente, @uDocente = di.idUsuario FROM dbo.uv_grupo g
    INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
    GROUP BY g.idDocente, di.idUsuario ORDER BY COUNT(*) DESC, g.idDocente;
BEGIN TRY
    BEGIN TRANSACTION;
    -- Mismo universo que S01 (uv_docente: grupos con programa), tomado ANTES de mover el grupo; los vigentes, por uv_grupo.grupoEstaHablitado
    INSERT INTO @universo (idGrupo) SELECT DISTINCT d.idGrupo FROM dbo.uv_docente d WHERE d.idUsuario = @uDocente;
    SELECT TOP 1 @grupoViejo = u.idGrupo FROM @universo u ORDER BY u.idGrupo;
    -- Periodo de un solo dia que empieza con el del grupo: ya termino y el grupo sigue en el ambito de su programa
    -- (un periodo anterior a la vinculacion grupo-programa lo sacaria tambien de la lista sin filtro).
    INSERT INTO dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio)
    SELECT @pViejo, p.institucion, N'N04-PRUEBA', 19991, p.fechaInicio, p.fechaInicio, p.anio
    FROM dbo.PeriodoAcademico p INNER JOIN dbo.Grupo g ON g.periodoAcademico = p.id WHERE g.id = @grupoViejo;
    UPDATE dbo.Grupo SET periodoAcademico = @pViejo WHERE id = @grupoViejo;
    SET @todos = (SELECT COUNT(*) FROM @universo);
    SET @vigentes = (SELECT COUNT(*) FROM @universo u INNER JOIN dbo.uv_grupo g ON g.id = u.idGrupo WHERE g.grupoEstaHablitado = 1);

    DELETE FROM #pag1Grupos;
    INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @tamanoPagina = 100, @idCorrelacion = @c;
    IF (SELECT COUNT(*) FROM #pag1Grupos) = @todos AND EXISTS (SELECT 1 FROM #pag1Grupos WHERE idGrupo = @grupoViejo)
    BEGIN
        DELETE FROM #pag1Grupos;
        INSERT INTO #pag1Grupos EXEC dbo.usp_consultar_grupos_docente_paginado @idUsuario = @uDocente, @soloPeriodoVigente = 1,
            @tamanoPagina = 100, @idCorrelacion = @c;
        IF (SELECT COUNT(*) FROM #pag1Grupos) = @vigentes
           AND NOT EXISTS (SELECT 1 FROM #pag1Grupos WHERE idGrupo = @grupoViejo)
           AND NOT EXISTS (SELECT 1 FROM #pag1Grupos WHERE totalRegistros <> @vigentes)
           AND NOT EXISTS (SELECT 1 FROM #pag1Grupos p INNER JOIN dbo.uv_grupo g ON g.id = p.idGrupo WHERE g.grupoEstaHablitado = 0)
            SET @ok = 1;
    END
    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @m9 NVARCHAR(2048) = CONCAT(N'TEST FAILED: PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE ', ERROR_MESSAGE());
    THROW 54815, @m9, 1;
END CATCH;
IF @uDocente IS NULL OR @grupoViejo IS NULL OR @ok = 0
    THROW 54816, 'TEST FAILED: PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE (con @soloPeriodoVigente = 1 deben salir solo los grupos con periodo vigente, sin el grupo del periodo terminado; sin el filtro, todos).', 1;
IF EXISTS (SELECT 1 FROM dbo.PeriodoAcademico WHERE id = @pViejo)
    THROW 54817, 'TEST FAILED: PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE dejo datos de prueba.', 1;
PRINT 'TEST_PASS:PAG1_S09_GRUPOS_SOLO_PERIODO_VIGENTE';
GO
