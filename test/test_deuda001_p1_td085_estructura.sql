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
--   (B) DE CARGA: genera sesiones en 20 grupos con ambos SP, sin 2601 ni 3915, sin codigos repetidos por grupo y con el indice unico
--       intacto. Esta capa por si sola es probabilistica (con 6 hex la colision por grupo de ~670 sesiones es ~1,3 %), por eso (A) es
--       la que fija el contrato y (B) la acompana. Los parametros @grupos y @franjas dan el volumen (por defecto 20 x 6 franjas x 112 dias
--       = 13 440 sesiones por SP; el minimo del plan, 730 en 20 grupos, queda cubierto con holgura).
-- Este archivo contiene la capa (A); la capa (B) vive en test_deuda001_p1_td085_carga.sql (archivos separados para que ambas
-- capas reporten aunque una falle: sqlcmd -b se detiene en el primer error).
-- ============================================================================
PRINT 'TEST START: test_deuda001_p1_td085_estructura';
GO

-- (A) Estructural
DECLARE @defGenerar NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_generar_sesiones_grupo'));
DECLARE @defPrecargar NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_precargar_sesiones_grupo_interno'));
IF @defGenerar IS NULL OR @defPrecargar IS NULL THROW 57600, 'TEST FAILED: DEUDA001_P1_TD085 faltan los SP a verificar.', 1;
DECLARE @spNombre TABLE (nombre SYSNAME, definicion NVARCHAR(MAX), orden INT);
INSERT @spNombre VALUES (N'usp_generar_sesiones_grupo', @defGenerar, 1), (N'usp_precargar_sesiones_grupo_interno', @defPrecargar, 2);
DECLARE @usaAzar BIT, @tieneControl BIT, @nombre SYSNAME, @def NVARCHAR(MAX), @mensaje NVARCHAR(400);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT nombre, definicion FROM @spNombre ORDER BY orden;
OPEN c; FETCH NEXT FROM c INTO @nombre, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @usaAzar = IIF(EXISTS (SELECT 1 FROM STRING_SPLIT(@def, ';') s
        WHERE s.value COLLATE Latin1_General_CI_AI LIKE N'%LEFT(%' AND s.value COLLATE Latin1_General_CI_AI LIKE N'%REPLACE(%'
          AND s.value COLLATE Latin1_General_CI_AI LIKE N'%NEWID()%'), 1, 0);
    SET @tieneControl = IIF(EXISTS (SELECT 1 FROM STRING_SPLIT(@def, ';') s
        WHERE (s.value COLLATE Latin1_General_CI_AI LIKE N'%EXISTS%' OR s.value COLLATE Latin1_General_CI_AI LIKE N'%WHILE%')
          AND (s.value COLLATE Latin1_General_CI_AI LIKE N'%dbo.Sesion%' OR s.value COLLATE Latin1_General_CI_AI LIKE N'%uv_sesion_registro%')
          AND (s.value COLLATE Latin1_General_CI_AI LIKE N'%codigo =%' OR s.value COLLATE Latin1_General_CI_AI LIKE N'%codigo=%')), 1, 0);
    IF @usaAzar = 1 AND @tieneControl = 0
    BEGIN
        SET @mensaje = CONCAT(N'TEST FAILED: DEUDA001_P1_TD085_01 ', @nombre, N' arma el codigo de sesion solo con NEWID() sin control de colision (derivarlo de numero o reintentar de forma acotada).');
        THROW 57601, @mensaje, 1;
    END
    FETCH NEXT FROM c INTO @nombre, @def;
END
CLOSE c; DEALLOCATE c;
PRINT 'TEST_PASS:DEUDA001_P1_TD085_01_CODIGO_SIN_AZAR_NO_CONTROLADO';
IF NOT EXISTS (SELECT 1 FROM sys.indexes i
               INNER JOIN sys.index_columns c1 ON c1.object_id = i.object_id AND c1.index_id = i.index_id AND c1.key_ordinal = 1
               INNER JOIN sys.index_columns c2 ON c2.object_id = i.object_id AND c2.index_id = i.index_id AND c2.key_ordinal = 2
               INNER JOIN sys.columns k1 ON k1.object_id = c1.object_id AND k1.column_id = c1.column_id AND k1.name = 'grupo'
               INNER JOIN sys.columns k2 ON k2.object_id = c2.object_id AND k2.column_id = c2.column_id AND k2.name = 'codigo'
               WHERE i.object_id = OBJECT_ID(N'dbo.Sesion') AND i.is_unique = 1)
    THROW 57602, 'TEST FAILED: DEUDA001_P1_TD085_02 el indice unico (grupo, codigo) de Sesion debe seguir existiendo.', 1;
PRINT 'TEST_PASS:DEUDA001_P1_TD085_02_INDICE_UNICO_VIGENTE';
GO
PRINT 'TEST END: test_deuda001_p1_td085_estructura';
GO
