USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P2 / TD-007 (lado BD): todo rechazo sale con un codigo estable DBCODE=<codigo>.
--
-- 01  (a) Sonda dinamica: cada SP publico (usp_*, sin _interno) se invoca con entradas invalidas (ejecutor inexistente y
--         ejecutor administrador real, ids al azar, resto NULL) dentro de una transaccion revertida. Las columnas del primer
--         resultset salen de sys.dm_exec_describe_first_result_set_for_object. Todo estadoResultado = 0 y todo THROW 51000
--         debe llevar DBCODE= en el mensaje tecnico. Guarda de regresion si ya esta en verde.
-- 02  (c) Estatica sobre sys.sql_modules: todo THROW con numero de usuario (>= 50000) y mensaje literal debe llevar DBCODE= en el
--         mensaje. Los THROW con variable (@mensajeTecnicoResultado, @mensajeErrorInterno...) toman su texto de
--         usp_obtener_mensaje_catalogo y quedan fuera. Los archivos de test/ y los scripts de schema/security no cuentan.
-- 03  (b) Error nativo real (PK 2627) en un SP de comando (usp_crear_facultad_interno, triplete por OUTPUT): el
--         mensajeTecnicoResultado capturado en su CATCH debe empezar por DBCODE=SYS_001| y contener DBCODE= exactamente una vez.
-- 04  (b) Lo mismo en un SP de lectura (usp_consultar_periodos_academicos_paginado, cuyo CATCH hace THROW;): el mensaje del error
--         que llega al llamador debe empezar por DBCODE=SYS_001| una sola vez. Un cambio solo en ufn_obtener_detalle_error no
--         alcanza a los SP de lectura (relanzan con THROW;).
-- ============================================================================
PRINT 'TEST START: test_deuda001_p2_td007_dbcode';
GO

-- 01 -----------------------------------------------------------------------
SET LOCK_TIMEOUT 5000;
CREATE TABLE #res (sp SYSNAME, tier TINYINT, via VARCHAR(10), estado BIT NULL, mt NVARCHAR(4000) NULL);
CREATE TABLE #r4 (idCorrelacion UNIQUEIDENTIFIER, mu NVARCHAR(4000), mt NVARCHAR(4000), estado BIT);
DECLARE @admin UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a JOIN dbo.Usuario u ON u.id = a.usuario AND u.estado = 1 ORDER BY a.usuario);
IF @admin IS NULL
BEGIN
    DROP TABLE #res; DROP TABLE #r4;
    THROW 57940, 'TEST FAILED: DEUDA001_P2_TD007_01 fixture: falta un administrador activo.', 1;
END
DECLARE @sp SYSNAME, @oid INT, @tier TINYINT, @sql NVARCHAR(MAX), @decl NVARCHAR(MAX), @args NVARCHAR(MAX), @cols NVARCHAR(MAX);
DECLARE @tupla BIT, @en INT, @em NVARCHAR(4000), @otros INT = 0, @medidos INT = 0, @invocaciones INT = 0;
DECLARE csp CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.name, p.object_id FROM sys.procedures p
    WHERE p.schema_id = SCHEMA_ID('dbo') AND p.name LIKE 'usp[_]%' AND p.name NOT LIKE '%[_]interno' ORDER BY p.name;
OPEN csp; FETCH NEXT FROM csp INTO @sp, @oid;
WHILE @@FETCH_STATUS = 0
BEGIN
    SELECT @decl = COALESCE(STRING_AGG(CASE WHEN pr.is_output = 1 THEN CONCAT('DECLARE @o', pr.parameter_id, ' ',
                CASE WHEN t.name IN ('nvarchar','nchar') THEN CONCAT(t.name, '(', IIF(pr.max_length = -1, 'MAX', CAST(pr.max_length / 2 AS VARCHAR(10))), ')')
                     WHEN t.name IN ('varchar','char','varbinary','binary') THEN CONCAT(t.name, '(', IIF(pr.max_length = -1, 'MAX', CAST(pr.max_length AS VARCHAR(10))), ')')
                     WHEN t.name IN ('decimal','numeric') THEN CONCAT(t.name, '(', pr.precision, ',', pr.scale, ')')
                     WHEN t.name IN ('datetime2','time','datetimeoffset') THEN CONCAT(t.name, '(', pr.scale, ')')
                     ELSE t.name END, ';') END, ' '), ''),
           @args = COALESCE(STRING_AGG(CASE
                WHEN pr.has_default_value = 1 AND pr.is_output = 0 THEN NULL
                WHEN pr.is_output = 1 THEN CONCAT(pr.name, ' = @o', pr.parameter_id, ' OUTPUT')
                WHEN pr.name LIKE '@idCorrelacion%' THEN CONCAT(pr.name, ' = @corr')
                WHEN pr.name LIKE '%Ejecutor%' AND t.name = 'uniqueidentifier' THEN CONCAT(pr.name, ' = @exec')
                WHEN t.name = 'uniqueidentifier' THEN CONCAT(pr.name, ' = @rnd')
                ELSE CONCAT(pr.name, ' = NULL') END, ', '), '')
    FROM sys.parameters pr JOIN sys.types t ON t.user_type_id = pr.system_type_id AND t.system_type_id = t.user_type_id
    WHERE pr.object_id = @oid;

    SET @cols = NULL; SET @tupla = 0;
    IF NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(@oid, 0) WHERE error_number IS NOT NULL)
    BEGIN
        SELECT @cols = STRING_AGG(CONCAT(QUOTENAME(name), ' ', system_type_name, ' NULL'), ', ') WITHIN GROUP (ORDER BY column_ordinal)
        FROM sys.dm_exec_describe_first_result_set_for_object(@oid, 0) WHERE is_hidden = 0 AND name IS NOT NULL;
        IF EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(@oid, 0) WHERE name = 'estadoResultado')
           AND EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(@oid, 0) WHERE name = 'mensajeTecnicoResultado')
            SET @tupla = 1;
    END
    IF @tupla = 1 SET @medidos += 1;

    SET @tier = 1;
    WHILE @tier <= 2
    BEGIN
        SET @sql = CONCAT('DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @rnd UNIQUEIDENTIFIER = NEWID(), @exec UNIQUEIDENTIFIER = ',
                          IIF(@tier = 2, CONCAT('''', CAST(@admin AS VARCHAR(36)), ''''), 'NEWID()'), '; ', @decl, ' ',
                          IIF(@tupla = 1,
                              CONCAT('CREATE TABLE #o (', @cols, '); INSERT INTO #o EXEC dbo.', QUOTENAME(@sp), ' ', @args,
                                     '; INSERT INTO #res SELECT @spN, @tierN, ''TUPLA'', estadoResultado, mensajeTecnicoResultado FROM #o;'),
                              CONCAT('INSERT INTO #r4 EXEC dbo.', QUOTENAME(@sp), ' ', @args, ';')));
        DELETE FROM #r4;
        SET @invocaciones += 1;
        BEGIN TRY
            BEGIN TRANSACTION;
            EXEC sys.sp_executesql @sql, N'@spN SYSNAME, @tierN TINYINT', @spN = @sp, @tierN = @tier;
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END TRY
        BEGIN CATCH
            SET @en = ERROR_NUMBER(); SET @em = ERROR_MESSAGE();
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
            IF @en = 51000
            BEGIN
                INSERT INTO #res VALUES (@sp, @tier, 'THROW', NULL, @em);
            END
            ELSE
            BEGIN
                SET @otros += 1;
            END
        END CATCH
        SET @tier += 1;
    END
    FETCH NEXT FROM csp INTO @sp, @oid;
END
CLOSE csp; DEALLOCATE csp;

DECLARE @rechazos INT = (SELECT COUNT(*) FROM #res WHERE via = 'THROW' OR estado = 0);
DECLARE @viol INT = (SELECT COUNT(*) FROM #res WHERE (via = 'THROW' AND mt NOT LIKE N'%DBCODE=%') OR (via = 'TUPLA' AND estado = 0 AND (mt IS NULL OR mt NOT LIKE N'DBCODE=%')));
PRINT CONCAT('DBCODE_SCAN sp_con_tupla_medible=', @medidos, ' invocaciones=', @invocaciones, ' rechazos=', @rechazos, ' violaciones=', @viol, ' errores_no_51000=', @otros);
DECLARE @det NVARCHAR(1500) = (SELECT STRING_AGG(CAST(CONCAT(x.sp, '(t', x.tier, ')=', LEFT(COALESCE(x.mt, N'NULL'), 50)) AS NVARCHAR(MAX)), N'; ')
    FROM (SELECT TOP (8) sp, tier, mt FROM #res WHERE (via = 'THROW' AND mt NOT LIKE N'%DBCODE=%') OR (via = 'TUPLA' AND estado = 0 AND (mt IS NULL OR mt NOT LIKE N'DBCODE=%')) ORDER BY sp, tier) x);
DROP TABLE #res; DROP TABLE #r4;
IF @rechazos < 60
    THROW 57941, 'TEST FAILED: DEUDA001_P2_TD007_01 la sonda observo menos de 60 rechazos (la prueba no mide lo bastante).', 1;
IF @viol > 0
BEGIN
    DECLARE @m1 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD007_01 ', @viol, N' rechazos sin DBCODE= en el mensaje tecnico. Ejemplos: ', @det);
    THROW 57942, @m1, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD007_01_RECHAZOS_SONDEADOS_CON_DBCODE';
GO

-- 02 -----------------------------------------------------------------------
CREATE TABLE #viol (modulo SYSNAME NOT NULL, numero INT NOT NULL, texto NVARCHAR(80) NOT NULL);
DECLARE @sitios INT = 0, @variables INT = 0, @modulo SYSNAME, @def NVARCHAR(MAX), @pos INT, @n INT, @i INT, @j INT, @digitos INT, @numero INT;
DECLARE @inicioLinea INT, @linea NVARCHAR(MAX), @lit NVARCHAR(MAX), @fin INT;
DECLARE cm CURSOR LOCAL FAST_FORWARD FOR
    SELECT o.name, m.definition FROM sys.sql_modules m INNER JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.schema_id = SCHEMA_ID('dbo') AND m.definition LIKE N'%THROW%';
OPEN cm; FETCH NEXT FROM cm INTO @modulo, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @n = LEN(@def);
    SET @pos = CHARINDEX(N'THROW', @def);
    WHILE @pos > 0
    BEGIN
        SET @inicioLinea = @pos - CHARINDEX(CHAR(10), REVERSE(LEFT(@def, @pos - 1)) + CHAR(10)) + 1;
        SET @linea = SUBSTRING(@def, @inicioLinea, @pos - @inicioLinea);
        IF CHARINDEX(N'--', @linea) = 0
        BEGIN
            SET @i = @pos + 5;
            WHILE @i <= @n AND SUBSTRING(@def, @i, 1) IN (N' ', CHAR(9), CHAR(13), CHAR(10)) SET @i += 1;
            SET @j = @i;
            WHILE @j <= @n AND SUBSTRING(@def, @j, 1) LIKE N'[0-9]' SET @j += 1;
            SET @digitos = @j - @i;
            IF @digitos = 5
            BEGIN
                SET @numero = CAST(SUBSTRING(@def, @i, 5) AS INT);
                SET @i = @j;
                WHILE @i <= @n AND SUBSTRING(@def, @i, 1) IN (N' ', CHAR(9), CHAR(13), CHAR(10)) SET @i += 1;
                IF SUBSTRING(@def, @i, 1) = N','
                BEGIN
                    SET @i += 1;
                    WHILE @i <= @n AND SUBSTRING(@def, @i, 1) IN (N' ', CHAR(9), CHAR(13), CHAR(10)) SET @i += 1;
                    SET @sitios += 1;
                    IF SUBSTRING(@def, @i, 1) IN (N'N', N'n') AND SUBSTRING(@def, @i + 1, 1) = N'''' SET @i += 1;
                    IF SUBSTRING(@def, @i, 1) = N''''
                    BEGIN
                        SET @fin = @i + 1;
                        WHILE @fin <= @n
                        BEGIN
                            SET @fin = CHARINDEX(N'''', @def, @fin);
                            IF @fin = 0 BREAK;
                            IF SUBSTRING(@def, @fin + 1, 1) = N''''
                            BEGIN
                                SET @fin += 2;
                            END
                            ELSE
                            BEGIN
                                BREAK;
                            END
                        END
                        SET @lit = SUBSTRING(@def, @i + 1, CASE WHEN @fin = 0 THEN 0 ELSE @fin - @i - 1 END);
                        IF @lit NOT LIKE N'%DBCODE=%' INSERT INTO #viol VALUES (@modulo, @numero, LEFT(@lit, 80));
                    END
                    ELSE
                    BEGIN
                        SET @variables += 1;
                    END
                END
            END
        END
        SET @pos = CHARINDEX(N'THROW', @def, @pos + 1);
    END
    FETCH NEXT FROM cm INTO @modulo, @def;
END
CLOSE cm; DEALLOCATE cm;
DECLARE @tv INT = (SELECT COUNT(*) FROM #viol);
PRINT CONCAT('THROW_SCAN sitios_con_numero_de_usuario=', @sitios, ' con_variable=', @variables, ' literales_sin_DBCODE=', @tv);
DECLARE @det2 NVARCHAR(1500) = (SELECT STRING_AGG(CAST(CONCAT(modulo, '=', numero) AS NVARCHAR(MAX)), N'; ') FROM #viol);
DROP TABLE #viol;
IF @sitios < 100
    THROW 57943, 'TEST FAILED: DEUDA001_P2_TD007_02 el recorrido encontro menos de 100 THROW con numero de usuario (la prueba no mide nada).', 1;
IF @tv > 0
BEGIN
    DECLARE @m2 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD007_02 ', @tv, N' THROW con numero de usuario y texto literal sin DBCODE=: ', @det2);
    THROW 57944, @m2, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD007_02_THROW_USUARIO_LITERAL_CON_DBCODE';
GO

-- 03 -----------------------------------------------------------------------
-- Error nativo real (violacion de PK 2627 al insertar una facultad con un id existente) en el CATCH de un SP de comando. Se usa
-- usp_crear_facultad_interno (lo ejecuta usp_crear_facultad) porque su triplete sale por parametros OUTPUT: un SP publico con
-- XACT_ABORT ON no puede leerse con INSERT ... EXEC (error 3930 al devolver la tupla dentro de la transaccion condenada).
DECLARE @fac3 UNIQUEIDENTIFIER, @inst3 UNIQUEIDENTIFIER, @dec3 UNIQUEIDENTIFIER, @c3 UNIQUEIDENTIFIER = NEWID();
SELECT TOP 1 @fac3 = f.id, @inst3 = f.institucion FROM dbo.Facultad f ORDER BY f.id;
-- E2E F-01: el decano de la facultad repetida (no se le ofrece otra facultad, que respondería FAC_002 antes del INSERT).
SELECT @dec3 = f.decano FROM dbo.Facultad f WHERE f.id = @fac3;
IF @fac3 IS NULL OR @dec3 IS NULL
    THROW 57945, 'TEST FAILED: DEUDA001_P2_TD007_03 fixture: faltan una facultad y un decano.', 1;
DECLARE @mu3 NVARCHAR(4000), @mt3 NVARCHAR(4000), @ok3 BIT;
EXEC dbo.usp_crear_facultad_interno @id = @fac3, @nombre = N'P2 TD007 facultad con id repetido', @idInstitucion = @inst3,
    @idDecano = @dec3, @idCorrelacion = @c3,
    @mensajeUsuarioResultado = @mu3 OUTPUT, @mensajeTecnicoResultado = @mt3 OUTPUT, @estadoResultado = @ok3 OUTPUT;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @ok3 IS NULL OR @ok3 <> 0 OR @mt3 NOT LIKE N'%NUMBER=2627%'
    THROW 57946, 'TEST FAILED: DEUDA001_P2_TD007_03 fixture: la violacion de PK no llego al CATCH como error nativo 2627.', 1;
IF @mt3 NOT LIKE N'DBCODE=SYS_001|%' OR (LEN(@mt3) - LEN(REPLACE(@mt3, N'DBCODE=', N''))) / LEN(N'DBCODE=') <> 1
BEGIN
    DECLARE @m3 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD007_03 el mensaje tecnico de un error nativo capturado en el CATCH de un SP de comando debe empezar por DBCODE=SYS_001| exactamente una vez; recibido: ', LEFT(@mt3, 200));
    THROW 57947, @m3, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD007_03_ERROR_NATIVO_COMANDO_PREFIJO_UNICO';
GO

-- 04 -----------------------------------------------------------------------
DECLARE @zonaOrig4 NVARCHAR(200) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(200));
DECLARE @admin4 UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a JOIN dbo.Usuario u ON u.id = a.usuario AND u.estado = 1 ORDER BY a.usuario);
DECLARE @msg4 NVARCHAR(4000) = NULL, @num4 INT = NULL, @c4 UNIQUEIDENTIFIER = NEWID();
IF @admin4 IS NULL THROW 57948, 'TEST FAILED: DEUDA001_P2_TD007_04 fixture: falta un administrador activo.', 1;
BEGIN TRY
    UPDATE dbo.CatalogoParametro SET valor = N'Zona/Inexistente' WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER';
    EXEC dbo.usp_consultar_periodos_academicos_paginado @idUsuarioEjecutor = @admin4, @idCorrelacion = @c4, @numeroPagina = 1, @tamanoPagina = 10;
END TRY
BEGIN CATCH
    SET @msg4 = ERROR_MESSAGE(); SET @num4 = ERROR_NUMBER();
END CATCH
UPDATE dbo.CatalogoParametro SET valor = @zonaOrig4 WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER';
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF @msg4 IS NULL
    THROW 57949, 'TEST FAILED: DEUDA001_P2_TD007_04 fixture: el error nativo no llego al llamador.', 1;
-- Decision del orquestador (2026-12-05, DECISIONES.md): los SP de lectura relanzan con THROW; y conservan el numero nativo de
-- SQL Server, que es un codigo estable que el backend clasifica. Se exige que ese numero llegue intacto (no 51000 ni 0).
IF @num4 IS NULL OR @num4 IN (0, 51000) OR @num4 >= 50000
BEGIN
    DECLARE @m4 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD007_04 el error nativo de un SP de lectura debe llegar al llamador con su numero de SQL Server intacto; llego ', COALESCE(CONVERT(NVARCHAR(20), @num4), N'NULL'), N': ', LEFT(@msg4, 300));
    THROW 57950, @m4, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD007_04_ERROR_NATIVO_LECTURA_CONSERVA_NUMERO';
GO

IF @@TRANCOUNT <> 0 THROW 57951, 'TEST FAILED: DEUDA001_P2_TD007 dejo transacciones abiertas.', 1;
PRINT 'TEST END: test_deuda001_p2_td007_dbcode';
GO
