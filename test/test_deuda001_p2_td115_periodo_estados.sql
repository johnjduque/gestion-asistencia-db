USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P2 / TD-115: uv_periodo_academico sin estados literales.
--
-- La vista calcula `estado` con los literales PLANEACION, ACTIVO y CERRADO escritos en el CASE, y otros cuatro modulos
-- (usp_crear_grupo, usp_ejecutar_cierre_masivo_periodo, usp_previsualizar_horario_grupo, usp_toggle_estado_asignatura) los comparan
-- tambien como literales. AGENTS.md 3.3 (Cero Datos Quemados) exige resolver los estados contra catalogo o parametro.
--
-- Contrato que fijan estas pruebas (decision de diseno del tester; no existe tabla de estados de periodo, por eso se usan parametros):
--   CatalogoParametro PERIODO/ESTADO_PLANEACION = PLANEACION, PERIODO/ESTADO_ACTIVO = ACTIVO, PERIODO/ESTADO_CERRADO = CERRADO (STRING).
--   La vista y sus consumidores resuelven los tres estados con dbo.ufn_obtener_parametro('PERIODO', ...).
--   04  parametros presentes con esos valores
--   05  la definicion de uv_periodo_academico no contiene ninguno de los tres literales
--   06  ningun otro modulo que lea uv_periodo_academico contiene esos literales
--   07  comportamiento: al cambiar los parametros (transaccion revertida) la vista devuelve los valores nuevos para un periodo
--       futuro, vigente y terminado
-- ============================================================================
PRINT 'TEST START: test_deuda001_p2_td115_periodo_estados';
GO

-- 04
DECLARE @esperado TABLE (clave VARCHAR(100), valor NVARCHAR(50));
INSERT INTO @esperado VALUES ('ESTADO_PLANEACION', N'PLANEACION'), ('ESTADO_ACTIVO', N'ACTIVO'), ('ESTADO_CERRADO', N'CERRADO');
IF EXISTS (
    SELECT 1 FROM @esperado e
    WHERE NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro c
                      WHERE c.grupo = 'PERIODO' AND c.clave = e.clave AND c.estaActivo = 1
                        AND CAST(c.valor AS NVARCHAR(50)) = e.valor))
BEGIN
    DECLARE @m4 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD115_04 faltan parametros activos PERIODO/ESTADO_PLANEACION=PLANEACION, ESTADO_ACTIVO=ACTIVO o ESTADO_CERRADO=CERRADO. Presentes: ',
        COALESCE((SELECT STRING_AGG(CONCAT(c.clave, N'=', CAST(c.valor AS NVARCHAR(50))), N', ') FROM dbo.CatalogoParametro c
                  WHERE c.grupo = 'PERIODO' AND c.clave LIKE 'ESTADO[_]%'), N'ninguno'));
    THROW 57920, @m4, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD115_04_PARAMETROS_ESTADO_PERIODO';
GO

-- 05
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.uv_periodo_academico'));
IF @def IS NULL THROW 57921, 'TEST FAILED: DEUDA001_P2_TD115_05 no existe dbo.uv_periodo_academico.', 1;
-- Sin comentarios de linea (la cabecera explica los estados con comillas)
SET @def = (SELECT STRING_AGG(CASE WHEN CHARINDEX(N'--', l.value) > 0 THEN LEFT(l.value, CHARINDEX(N'--', l.value) - 1) ELSE l.value END, CHAR(10))
            FROM STRING_SPLIT(REPLACE(@def, CHAR(13), N''), CHAR(10)) l);
IF @def LIKE N'%''PLANEACION''%' OR @def LIKE N'%''ACTIVO''%' OR @def LIKE N'%''CERRADO''%'
    THROW 57922, 'TEST FAILED: DEUDA001_P2_TD115_05 uv_periodo_academico conserva los estados PLANEACION, ACTIVO o CERRADO como literales; deben resolverse con PERIODO/ESTADO_* (ufn_obtener_parametro).', 1;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_05_VISTA_SIN_ESTADOS_LITERALES';
GO

-- 06
CREATE TABLE #cons (modulo SYSNAME NOT NULL, literal VARCHAR(20) NOT NULL);
DECLARE @mod SYSNAME, @d NVARCHAR(MAX);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT o.name, m.definition
    FROM sys.sql_modules m INNER JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.schema_id = SCHEMA_ID('dbo') AND o.name <> N'uv_periodo_academico'
      AND m.definition LIKE N'%uv_periodo_academico%';
OPEN c;
FETCH NEXT FROM c INTO @mod, @d;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @d = (SELECT STRING_AGG(CASE WHEN CHARINDEX(N'--', l.value) > 0 THEN LEFT(l.value, CHARINDEX(N'--', l.value) - 1) ELSE l.value END, CHAR(10))
              FROM STRING_SPLIT(REPLACE(@d, CHAR(13), N''), CHAR(10)) l);
    INSERT INTO #cons (modulo, literal)
    SELECT @mod, v.literal FROM (VALUES ('PLANEACION'), ('ACTIVO'), ('CERRADO')) v(literal)
    WHERE @d LIKE N'%''' + v.literal + N'''%';
    FETCH NEXT FROM c INTO @mod, @d;
END
CLOSE c; DEALLOCATE c;
IF EXISTS (SELECT 1 FROM #cons)
BEGIN
    DECLARE @m6 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD115_06 modulos que leen uv_periodo_academico con estados literales: ',
        (SELECT STRING_AGG(CONCAT(modulo, N'(', literal, N')'), N', ') FROM #cons));
    DROP TABLE #cons;
    THROW 57923, @m6, 1;
END
DROP TABLE #cons;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_06_CONSUMIDORES_SIN_ESTADOS_LITERALES';
GO

-- 07
DECLARE @periodo UNIQUEIDENTIFIER, @fi DATE, @ff DATE;
SELECT TOP 1 @periodo = id, @fi = fechaInicio, @ff = fechaFin FROM dbo.PeriodoAcademico ORDER BY id;
IF @periodo IS NULL THROW 57924, 'TEST FAILED: DEUDA001_P2_TD115_07 fixture: no hay periodos academicos.', 1;
DECLARE @zona NVARCHAR(100) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(100));
DECLARE @hoy DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE);
DECLARE @e NVARCHAR(50);

BEGIN TRANSACTION;
BEGIN TRY
    IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave IN ('ESTADO_PLANEACION', 'ESTADO_ACTIVO', 'ESTADO_CERRADO')) <> 3
        THROW 57925, 'TEST FAILED: DEUDA001_P2_TD115_07 faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO.', 1;
    UPDATE dbo.CatalogoParametro SET valor = N'PRUEBA_PLAN'  WHERE grupo = 'PERIODO' AND clave = 'ESTADO_PLANEACION';
    UPDATE dbo.CatalogoParametro SET valor = N'PRUEBA_ACTIVO' WHERE grupo = 'PERIODO' AND clave = 'ESTADO_ACTIVO';
    UPDATE dbo.CatalogoParametro SET valor = N'PRUEBA_CERRADO' WHERE grupo = 'PERIODO' AND clave = 'ESTADO_CERRADO';

    UPDATE dbo.PeriodoAcademico SET fechaInicio = DATEADD(DAY, 10, @hoy), fechaFin = DATEADD(DAY, 100, @hoy) WHERE id = @periodo;
    SELECT @e = estado FROM dbo.uv_periodo_academico WHERE id = @periodo;
    IF @e IS NULL OR @e <> N'PRUEBA_PLAN'
        THROW 57926, 'TEST FAILED: DEUDA001_P2_TD115_07 un periodo futuro debe salir con el valor de PERIODO/ESTADO_PLANEACION.', 1;

    UPDATE dbo.PeriodoAcademico SET fechaInicio = DATEADD(DAY, -1, @hoy), fechaFin = DATEADD(DAY, 1, @hoy) WHERE id = @periodo;
    SELECT @e = estado FROM dbo.uv_periodo_academico WHERE id = @periodo;
    IF @e IS NULL OR @e <> N'PRUEBA_ACTIVO'
        THROW 57927, 'TEST FAILED: DEUDA001_P2_TD115_07 un periodo vigente debe salir con el valor de PERIODO/ESTADO_ACTIVO.', 1;

    UPDATE dbo.PeriodoAcademico SET fechaInicio = DATEADD(DAY, -100, @hoy), fechaFin = DATEADD(DAY, -10, @hoy) WHERE id = @periodo;
    SELECT @e = estado FROM dbo.uv_periodo_academico WHERE id = @periodo;
    IF @e IS NULL OR @e <> N'PRUEBA_CERRADO'
        THROW 57928, 'TEST FAILED: DEUDA001_P2_TD115_07 un periodo terminado debe salir con el valor de PERIODO/ESTADO_CERRADO.', 1;
    PRINT 'TEST_PASS:DEUDA001_P2_TD115_07_VISTA_RESUELVE_ESTADO_POR_PARAMETRO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @m7 NVARCHAR(2048) = ERROR_MESSAGE(); THROW 57929, @m7, 1;
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF NOT EXISTS (SELECT 1 FROM dbo.PeriodoAcademico WHERE id = @periodo AND fechaInicio = @fi AND fechaFin = @ff)
    THROW 57930, 'TEST FAILED: DEUDA001_P2_TD115_07 la prueba debe revertir las fechas del periodo.', 1;
GO

-- 09 (N-01; migraciones 148 y 151): el periodo semilla 2026-2 termina el 2027-02-28 (antes 2026-12-30). Las pruebas
--    que crean sesiones a pocos dias de hoy (test_group_capacity_decoupling) necesitan un periodo vigente.
IF NOT EXISTS (SELECT 1 FROM dbo.PeriodoAcademico
               WHERE id = 'F2A3B4C5-0000-0000-0000-000000000001' AND nombre = N'2026-2'
                 AND fechaInicio = '2026-08-01' AND fechaFin = '2027-02-28')
    THROW 57933, 'TEST FAILED: DEUDA001_P2_TD115_09 el periodo semilla 2026-2 debe ir del 2026-08-01 al 2027-02-28 (schema/seed/13_academico_asignaturas.sql, migracion 151).', 1;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_09_PERIODO_SEMILLA_2026_2_HASTA_28_FEB';
GO

-- 10 (migracion 151): los periodos sembrados de una institucion no comparten dias (la regla de PER_012, que un UPDATE directo no aplica).
IF EXISTS (SELECT 1 FROM dbo.PeriodoAcademico a
           INNER JOIN dbo.PeriodoAcademico b ON b.institucion = a.institucion AND b.id > a.id
                                            AND b.fechaInicio <= a.fechaFin AND b.fechaFin >= a.fechaInicio
           WHERE 'F2A3B4C5-0000-0000-0000-000000000001' IN (a.id, b.id))
    THROW 57934, 'TEST FAILED: DEUDA001_P2_TD115_10 el periodo semilla 2026-2 se solapa con otro periodo de la institucion (PER_012).', 1;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_10_PERIODO_SEMILLA_SIN_SOLAPE';
GO

IF @@TRANCOUNT <> 0 THROW 57931, 'TEST FAILED: DEUDA001_P2_TD115 periodo dejo transacciones abiertas.', 1;
PRINT 'TEST END: test_deuda001_p2_td115_periodo_estados';
GO
