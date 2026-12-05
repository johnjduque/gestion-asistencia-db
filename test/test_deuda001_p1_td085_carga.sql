USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P1 / TD-085: el codigo de sesion (Sesion.codigo, indice unico UX_Sesion_Grupo_Codigo = (grupo, codigo)) debe ser unico
-- POR CONSTRUCCION dentro del grupo en usp_generar_sesiones_grupo y en usp_precargar_sesiones_grupo_interno. Hoy ambos lo arman con
-- UPPER(LEFT(REPLACE(CAST(NEWID() ...), '-', ''), 6)) (24 bits de azar) sin reintento: una colision rompe el INSERT con 2601 y,
-- dentro de una transaccion del llamador, termina en 3915.
--
-- Criterio (PLAN.md 3.1): el codigo se deriva de `numero` o se reintenta de forma acotada ante colision. La prueba es de DOS capas:
--   (A) ESTRUCTURAL (determinista, no probabilistica): la definicion de cada SP no puede generar el codigo solo con NEWID() sin
--       control de colision. Pasa si NO usa una expresion aleatoria (LEFT/REPLACE/NEWID) o si, ademas, contiene un control de
--       colision contra dbo.Sesion/uv_sesion_registro que compara la columna codigo (`codigo = ...`) dentro de EXISTS o WHILE.
--   (B) DE CARGA: genera sesiones en 20 grupos con usp_generar_sesiones_grupo y en 20 con usp_precargar_sesiones_grupo, sin 2601 ni
--       3915 y sin codigos repetidos por grupo. Esta capa por si sola es probabilistica: con 6 hex (24 bits) la colision en un grupo
--       de 672 sesiones es ~1,3 %, o ~24 % en los 20 grupos de precargar (13 440 sesiones; el minimo del plan, 730 en 20 grupos, queda
--       cubierto con holgura). Por eso (A) fija el contrato y (B) la acompana. @grupos y @franjas dan el volumen.
-- Este archivo contiene la capa (B) (dentro de UNA transaccion que se revierte); la capa (A) vive en test_deuda001_p1_td085_estructura.sql.
-- ============================================================================
PRINT 'TEST START: test_deuda001_p1_td085_carga';
GO

-- (B) Carga
DECLARE @grupos INT = 20, @franjas INT = 6;
DECLARE @institution UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_institucion);
DECLARE @assignment UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_asignatura);
DECLARE @teacher UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.uv_docente);
DECLARE @teacherUser UNIQUEIDENTIFIER = (SELECT TOP 1 idUsuario FROM dbo.uv_docente WHERE id = @teacher);
IF @institution IS NULL OR @assignment IS NULL OR @teacher IS NULL OR @teacherUser IS NULL
    THROW 57610, 'TEST FAILED: DEUDA001_P1_TD085 fixture missing (seed data).', 1;
-- generar exige un grupo habilitado (periodo vigente hoy); precargar acepta un periodo futuro fijo (2098, determinista).
DECLARE @zona SYSNAME = COALESCE((SELECT TOP 1 valor FROM dbo.CatalogoParametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1), 'SA Pacific Standard Time');
DECLARE @inicioGen DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE);
DECLARE @finGen DATE = DATEADD(DAY, 111, @inicioGen);           -- 112 dias, como el periodo de 16 semanas
DECLARE @inicioPre DATE = '2098-01-06';
DECLARE @finPre DATE = DATEADD(DAY, 111, @inicioPre);
DECLARE @codigoBase INT = 3000000 + ABS(CHECKSUM(NEWID()) % 400000) * 2;
DECLARE @periodoGen UNIQUEIDENTIFIER = NEWID(), @periodoPre UNIQUEIDENTIFIER = NEWID();
DECLARE @corr UNIQUEIDENTIFIER, @i INT, @g UNIQUEIDENTIFIER, @err INT, @msg NVARCHAR(2048), @esperadas INT = 112 * @franjas;
DECLARE @fallos INT = 0, @detalle NVARCHAR(2048) = N'';
CREATE TABLE #grupos (n INT, id UNIQUEIDENTIFIER, periodo UNIQUEIDENTIFIER, metodo CHAR(3));

BEGIN TRANSACTION;
BEGIN TRY
    INSERT dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio)
    VALUES (@periodoGen, @institution, N'QA TD085 generar', @codigoBase, @inicioGen, @finGen, YEAR(@inicioGen)),
           (@periodoPre, @institution, N'QA TD085 precargar', @codigoBase + 1, @inicioPre, @finPre, 2098);
    SET @i = 1;
    WHILE @i <= @grupos * 2
    BEGIN
        SET @g = NEWID();
        INSERT dbo.Grupo (id, asignatura, periodoAcademico, codigo, nombre, cantidadEstudiantes, cantidadEstudiantesFinalizaron,
            cantidadEstudiantesCancelaronVoluntadPropia, cantidadEstudiantesCancelaronAutomaticamente, docente)
        VALUES (@g, @assignment, IIF(@i <= @grupos, @periodoGen, @periodoPre), @codigoBase * 100 + @i, CONCAT(N'QA TD085 ', @i), 20, 0, 0, 0, @teacher);
        -- @franjas franjas de una hora por dia, 06:00 en adelante, los 7 dias de la semana
        INSERT dbo.Horario (id, grupo, dia, horaInicio, horaFin)
        SELECT NEWID(), @g, d.id, CAST(DATEADD(HOUR, f.n - 1, CAST('06:00' AS TIME)) AS TIME), CAST(DATEADD(HOUR, f.n, CAST('06:00' AS TIME)) AS TIME)
        FROM dbo.uv_dia d CROSS JOIN (SELECT TOP (@franjas) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS n FROM sys.all_objects) f;
        INSERT #grupos VALUES (@i, @g, IIF(@i <= @grupos, @periodoGen, @periodoPre), IIF(@i <= @grupos, 'GEN', 'PRE'));
        SET @i = @i + 1;
    END
    IF EXISTS (SELECT 1 FROM #grupos x WHERE (SELECT COUNT(*) FROM dbo.Horario h WHERE h.grupo = x.id) <> 7 * @franjas)
        THROW 57611, 'TEST FAILED: DEUDA001_P1_TD085 fixture de horarios incompleto.', 1;

    DECLARE gc CURSOR LOCAL FAST_FORWARD FOR SELECT id, metodo FROM #grupos ORDER BY n;
    DECLARE @metodo CHAR(3);
    OPEN gc; FETCH NEXT FROM gc INTO @g, @metodo;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @corr = NEWID(); SET @err = NULL; SET @msg = NULL;
        BEGIN TRY
            -- EXEC directo (sin INSERT ... EXEC): un ROLLBACK interno del SP ante una colision se vería como 3915 y taparia el error real.
            IF @metodo = 'GEN'
                EXEC dbo.usp_generar_sesiones_grupo @idGrupo = @g, @idCorrelacion = @corr, @idUsuarioEjecutor = @teacherUser;
            ELSE
                EXEC dbo.usp_precargar_sesiones_grupo @idGrupo = @g, @idCorrelacion = @corr, @idUsuarioEjecutor = @teacherUser;
        END TRY
        BEGIN CATCH
            SET @err = ERROR_NUMBER(); SET @msg = ERROR_MESSAGE();
        END CATCH;
        IF XACT_STATE() = -1
        BEGIN
            SET @msg = LEFT(CONCAT(N'TEST FAILED: DEUDA001_P1_TD085_03 la transaccion de la prueba quedo condenada (error ', ISNULL(CONVERT(NVARCHAR(20), @err), N'-'), N' en ', @metodo, N' ', CONVERT(NVARCHAR(36), @g), N'): ', ISNULL(@msg, N'')), 2000);
            THROW 57616, @msg, 1;
        END
        IF @@TRANCOUNT = 0 THROW 57612, 'TEST FAILED: DEUDA001_P1_TD085_03 la generacion cerro la transaccion de la prueba (3915/rollback).', 1;
        IF @err IS NOT NULL
        BEGIN
            SET @fallos = @fallos + 1;
            SET @detalle = CONCAT(@detalle, @metodo, N':', CONVERT(NVARCHAR(36), @g), N' err=', ISNULL(CONVERT(NVARCHAR(20), @err), N'-'),
                N' ', ISNULL(@msg, N''), N'; ');
        END
        FETCH NEXT FROM gc INTO @g, @metodo;
    END
    CLOSE gc; DEALLOCATE gc;
    IF @fallos > 0
    BEGIN
        SET @msg = LEFT(CONCAT(N'TEST FAILED: DEUDA001_P1_TD085_03 la carga de sesiones fallo en ', @fallos, N' grupo(s) (2601/3915 o rechazo): ', @detalle), 2000);
        THROW 57613, @msg, 1;
    END
    -- precargar crea una sesion por franja y dia del periodo (112 x franjas). generar, en cambio, crea al menos una por dia (112): su ciclo
    -- de franjas del dia no reinicia el IDENTITY de @HorariosOrdenados y deja de crear franjas tras el primer dia (caracterizacion del
    -- comportamiento actual, ajeno a TD-085); por eso para GEN se exige el minimo de una por dia y no la cifra exacta.
    IF EXISTS (SELECT 1 FROM #grupos x WHERE (SELECT COUNT(*) FROM dbo.Sesion s WHERE s.grupo = x.id) < IIF(x.metodo = 'PRE', @esperadas, 112))
    BEGIN
        SET @msg = (SELECT TOP 1 CONCAT(N'TEST FAILED: DEUDA001_P1_TD085_03 grupo con menos sesiones de las esperadas (', x.metodo, N' reales=',
                    (SELECT COUNT(*) FROM dbo.Sesion s WHERE s.grupo = x.id), N').')
                    FROM #grupos x WHERE (SELECT COUNT(*) FROM dbo.Sesion s WHERE s.grupo = x.id) < IIF(x.metodo = 'PRE', @esperadas, 112) ORDER BY x.n);
        THROW 57614, @msg, 1;
    END
    IF EXISTS (SELECT 1 FROM dbo.Sesion s INNER JOIN #grupos x ON x.id = s.grupo GROUP BY s.grupo, s.codigo HAVING COUNT(*) > 1)
        THROW 57615, 'TEST FAILED: DEUDA001_P1_TD085_03 hay codigos de sesion repetidos dentro de un grupo.', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_TD085_03_CARGA_20_GRUPOS_SIN_COLISION';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @m NVARCHAR(2048) = ERROR_MESSAGE(); THROW 57699, @m, 1;
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
DROP TABLE #grupos;
PRINT 'TEST END: test_deuda001_p1_td085_carga';
GO
