USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;

-- ============================================================================
-- Pruebas decision 10B (2026-12-10), partes 1 y 2: ISNULL, COALESCE e IIF prohibidos en la BD en todo caso (tambien en agregaciones)
--   D10B_TODO_OBJETOS_REVISADOS       la revision recorre objetos reales (evita una consulta vacia que no compruebe nada)
--   D10B_TODO_SIN_ISNULL_COALESCE_IIF ningun objeto del esquema contiene ISNULL(, COALESCE( ni IIF( (sin lista de excepciones)
--   D10B_TODO_TRANCOUNT_ZERO
-- Recorre TODO el esquema dbo: sys.sql_modules (SP, vistas, funciones, triggers, defaults y reglas) y, ademas, las columnas
-- calculadas, los defaults y las restricciones CHECK. Se revisa la definicion completa, comentarios incluidos (no deben quedar
-- menciones con parentesis).
-- ============================================================================
PRINT 'TEST START: test_10b_sin_isnull';

IF OBJECT_ID('tempdb..#d10bDefiniciones') IS NOT NULL DROP TABLE #d10bDefiniciones;
CREATE TABLE #d10bDefiniciones (origen NVARCHAR(400) NOT NULL, definicion NVARCHAR(MAX) NOT NULL);

INSERT INTO #d10bDefiniciones (origen, definicion)
SELECT CONCAT(o.type_desc, N' ', o.name), m.definition
FROM sys.sql_modules AS m
INNER JOIN sys.objects AS o ON o.object_id = m.object_id
WHERE o.is_ms_shipped = 0 AND o.schema_id = SCHEMA_ID(N'dbo') AND m.definition IS NOT NULL;

INSERT INTO #d10bDefiniciones (origen, definicion)
SELECT CONCAT(N'COLUMNA_CALCULADA ', OBJECT_NAME(c.object_id), N'.', c.name), c.definition
FROM sys.computed_columns AS c
INNER JOIN sys.objects AS o ON o.object_id = c.object_id
WHERE o.is_ms_shipped = 0 AND o.schema_id = SCHEMA_ID(N'dbo');

INSERT INTO #d10bDefiniciones (origen, definicion)
SELECT CONCAT(N'DEFAULT ', d.name), d.definition
FROM sys.default_constraints AS d
INNER JOIN sys.objects AS o ON o.object_id = d.parent_object_id
WHERE o.is_ms_shipped = 0 AND o.schema_id = SCHEMA_ID(N'dbo');

INSERT INTO #d10bDefiniciones (origen, definicion)
SELECT CONCAT(N'CHECK ', k.name), k.definition
FROM sys.check_constraints AS k
INNER JOIN sys.objects AS o ON o.object_id = k.parent_object_id
WHERE o.is_ms_shipped = 0 AND o.schema_id = SCHEMA_ID(N'dbo');

DECLARE @revisadas INT = (SELECT COUNT(*) FROM #d10bDefiniciones);
DECLARE @procedimientos INT = (SELECT COUNT(*) FROM #d10bDefiniciones WHERE origen LIKE N'SQL_STORED_PROCEDURE %');
DECLARE @vistas INT = (SELECT COUNT(*) FROM #d10bDefiniciones WHERE origen LIKE N'VIEW %');
IF @procedimientos < 100 OR @vistas < 50
BEGIN
    DECLARE @mensajeRevisadas NVARCHAR(MAX) = CONCAT(N'TEST FAILED D10B_TODO_OBJETOS_REVISADOS: la revision no recorre el esquema (definiciones=', @revisadas,
        N', procedimientos=', @procedimientos, N', vistas=', @vistas, N').');
    THROW 56901, @mensajeRevisadas, 1;
END
PRINT 'TEST_PASS:D10B_TODO_OBJETOS_REVISADOS';

DECLARE @infractores NVARCHAR(MAX) = (
    SELECT STRING_AGG(CAST(x.origen AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY x.origen)
    FROM #d10bDefiniciones AS x
    WHERE x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%ISNULL(%'
       OR x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%ISNULL (%'
       OR x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%COALESCE(%'
       OR x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%COALESCE (%'
       OR x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%IIF(%'
       OR x.definicion COLLATE Latin1_General_100_CI_AI LIKE N'%IIF (%');
IF @infractores IS NOT NULL
BEGIN
    DECLARE @mensajeInfractores NVARCHAR(MAX) = CONCAT(N'TEST FAILED D10B_TODO_SIN_ISNULL_COALESCE_IIF: usan ISNULL, COALESCE o IIF: ', @infractores);
    THROW 56902, @mensajeInfractores, 1;
END
PRINT 'TEST_PASS:D10B_TODO_SIN_ISNULL_COALESCE_IIF';

IF @@TRANCOUNT <> 0
    THROW 56903, 'TEST FAILED D10B_TODO_TRANCOUNT_ZERO: @@TRANCOUNT distinto de 0 al terminar.', 1;
PRINT 'TEST_PASS:D10B_TODO_TRANCOUNT_ZERO';
PRINT 'TEST END: test_10b_sin_isnull';
GO
