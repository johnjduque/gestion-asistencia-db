USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P2 / TD-115: RBAC por CODIGO de perfil, no por nombre.
--
-- Perfil.codigo (AD, DE, CD, DO, ES) es el valor canonico y estable; Perfil.nombre ('administrador', 'decano', ...) es un texto
-- descriptivo que puede cambiar. usp_validar_permiso_rbac_usuario_interno acepta hoy ambos (codigo o nombre, sin distinguir
-- mayusculas) y ~100 llamadas en schema/ pasan el NOMBRE en mayusculas ('DOCENTE', 'ADMINISTRADOR', ...).
--
-- Criterio (el mas fuerte que se puede medir sobre sys.sql_modules sin prohibir literales de catalogo):
--   01  Ningun modulo pasa a @codigoPerfilRequerido un literal cuyos elementos (lista separada por comas) no sean, uno por uno y
--       con la grafia exacta, un Perfil.codigo. Las llamadas por variable (@perfilEjecutor, @perfilRequerido) se listan y su
--       origen se mide en 03 (parametros) o viene de Perfil.codigo (uv_usuario_perfil.codigoPerfil).
--   02  Regresion verde de entrada: el validador acepta el codigo y rechaza (SEC_001) un codigo ajeno.
--   03  Los parametros IDENTIDAD/PERFILES_CORRECCION_* (alimentan @perfilRequerido de usp_corregir_identidad_usuario) valen codigos.
--   08  El validador rechaza nombres de perfil (solo Perfil.codigo), con estadoResultado = 0 y DBCODE=SEC_001.
-- Cada prueba va en su lote para que un fallo no oculte a los demas.
-- ============================================================================
PRINT 'TEST START: test_deuda001_p2_td115_rbac_codigo';
GO

-- 01: recorrido de sys.sql_modules
DECLARE @validador SYSNAME = N'usp_validar_permiso_rbac_usuario_interno';
CREATE TABLE #viol (modulo SYSNAME NOT NULL, valor NVARCHAR(200) NOT NULL, motivo VARCHAR(40) NOT NULL);
DECLARE @literales INT = 0, @variables INT = 0, @modulo SYSNAME, @def NVARCHAR(MAX), @pos INT, @n INT, @c NCHAR(1);
DECLARE @ini INT, @fin INT, @valor NVARCHAR(400), @linea NVARCHAR(MAX), @inicioLinea INT;

DECLARE cm CURSOR LOCAL FAST_FORWARD FOR
    SELECT o.name, m.definition
    FROM sys.sql_modules m
    INNER JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.schema_id = SCHEMA_ID('dbo') AND o.name <> @validador
      AND m.definition LIKE N'%@codigoPerfilRequerido%';
OPEN cm;
FETCH NEXT FROM cm INTO @modulo, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @n = LEN(@def);
    SET @pos = CHARINDEX(N'@codigoPerfilRequerido', @def);
    WHILE @pos > 0
    BEGIN
        -- Descarta apariciones dentro de un comentario de linea
        SET @inicioLinea = @pos - CHARINDEX(CHAR(10), REVERSE(LEFT(@def, @pos - 1)) + CHAR(10)) + 1;
        SET @linea = SUBSTRING(@def, @inicioLinea, @pos - @inicioLinea);
        IF CHARINDEX(N'--', @linea) = 0
        BEGIN
            SET @ini = @pos + LEN(N'@codigoPerfilRequerido');
            WHILE @ini <= @n AND SUBSTRING(@def, @ini, 1) IN (N' ', CHAR(9), CHAR(13), CHAR(10)) SET @ini += 1;
            IF @ini <= @n AND SUBSTRING(@def, @ini, 1) = N'='
            BEGIN
                SET @ini += 1;
                WHILE @ini <= @n AND SUBSTRING(@def, @ini, 1) IN (N' ', CHAR(9), CHAR(13), CHAR(10)) SET @ini += 1;
                IF SUBSTRING(@def, @ini, 1) IN (N'N', N'n') AND SUBSTRING(@def, @ini + 1, 1) = N'''' SET @ini += 1;
                IF SUBSTRING(@def, @ini, 1) = N''''
                BEGIN
                    SET @fin = CHARINDEX(N'''', @def, @ini + 1);
                    SET @valor = SUBSTRING(@def, @ini + 1, @fin - @ini - 1);
                    SET @literales += 1;
                    INSERT INTO #viol (modulo, valor, motivo)
                    SELECT @modulo, @valor, 'NO_ES_CODIGO_CANONICO'
                    FROM (SELECT TRIM(s.value) AS elemento FROM STRING_SPLIT(@valor, N',') s) e
                    WHERE e.elemento = N''
                       OR NOT EXISTS (SELECT 1 FROM dbo.Perfil p
                                      WHERE p.codigo COLLATE Latin1_General_BIN = e.elemento COLLATE Latin1_General_BIN);
                END
                ELSE SET @variables += 1;
            END
        END
        SET @pos = CHARINDEX(N'@codigoPerfilRequerido', @def, @pos + 1);
    END
    FETCH NEXT FROM cm INTO @modulo, @def;
END
CLOSE cm; DEALLOCATE cm;

DECLARE @totViol INT = (SELECT COUNT(*) FROM #viol);
DECLARE @modViol INT = (SELECT COUNT(DISTINCT modulo) FROM #viol);
PRINT CONCAT('RBAC_SCAN literales=', @literales, ' variables=', @variables, ' violaciones=', @totViol, ' modulos_con_violacion=', @modViol);
IF @literales + @variables < 80
BEGIN
    DROP TABLE #viol;
    THROW 57910, 'TEST FAILED: DEUDA001_P2_TD115_01 el recorrido de sys.sql_modules encontro menos de 80 llamadas con @codigoPerfilRequerido (la prueba no mide nada).', 1;
END
IF @totViol > 0
BEGIN
    DECLARE @detalle NVARCHAR(1500) = (SELECT STRING_AGG(CAST(CONCAT(x.modulo, '=', x.valor) AS NVARCHAR(MAX)), N'; ')
                                       FROM (SELECT TOP (8) modulo, valor FROM #viol ORDER BY modulo, valor) x);
    DECLARE @msg NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD115_01 ', @totViol, N' llamadas en ', @modViol,
        N' modulos pasan un valor que no es Perfil.codigo (AD, DE, CD, DO, ES). Ejemplos: ', @detalle);
    DROP TABLE #viol;
    THROW 57911, @msg, 1;
END
DROP TABLE #viol;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_01_LLAMADAS_RBAC_SOLO_CODIGO_CANONICO';
GO

-- 02: el validador acepta el codigo y rechaza un codigo ajeno (verde de entrada; guarda de regresion de la migracion)
DECLARE @u UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER = NEWID();
DECLARE @mu NVARCHAR(4000), @mt NVARCHAR(4000), @ok BIT;
SELECT TOP 1 @u = up.idUsuario
FROM dbo.uv_usuario_perfil up
WHERE up.codigoPerfil = 'DO' AND up.estado = 1
  AND (SELECT COUNT(*) FROM dbo.uv_usuario_perfil x WHERE x.idUsuario = up.idUsuario) = 1
ORDER BY up.idUsuario;
IF @u IS NULL THROW 57912, 'TEST FAILED: DEUDA001_P2_TD115_02 fixture: falta un docente activo con un solo perfil.', 1;

EXEC dbo.usp_validar_permiso_rbac_usuario_interno @idUsuario = @u, @codigoPerfilRequerido = N'DO', @idCorrelacion = @corr,
    @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
IF @ok <> 1 THROW 57913, 'TEST FAILED: DEUDA001_P2_TD115_02 el codigo DO debe autorizar a un docente.', 1;

EXEC dbo.usp_validar_permiso_rbac_usuario_interno @idUsuario = @u, @codigoPerfilRequerido = N'AD,DE,CD,DO', @idCorrelacion = @corr,
    @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
IF @ok <> 1 THROW 57914, 'TEST FAILED: DEUDA001_P2_TD115_02 una lista de codigos que incluye DO debe autorizar a un docente.', 1;

EXEC dbo.usp_validar_permiso_rbac_usuario_interno @idUsuario = @u, @codigoPerfilRequerido = N'ES', @idCorrelacion = @corr,
    @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
IF @ok <> 0 OR @mt NOT LIKE N'DBCODE=SEC_001|%'
    THROW 57915, 'TEST FAILED: DEUDA001_P2_TD115_02 el codigo ES no autoriza a un docente y debe rechazar con DBCODE=SEC_001.', 1;
PRINT 'TEST_PASS:DEUDA001_P2_TD115_02_VALIDADOR_ACEPTA_CODIGO';
GO

-- 03: los parametros que alimentan @perfilRequerido son codigos
DECLARE @p TABLE (clave VARCHAR(100), valor NVARCHAR(200));
INSERT INTO @p VALUES
    ('PERFILES_CORRECCION_ESTUDIANTE', CAST(dbo.ufn_obtener_parametro('IDENTIDAD', 'PERFILES_CORRECCION_ESTUDIANTE') AS NVARCHAR(200))),
    ('PERFILES_CORRECCION_DECANO',     CAST(dbo.ufn_obtener_parametro('IDENTIDAD', 'PERFILES_CORRECCION_DECANO') AS NVARCHAR(200)));
IF EXISTS (SELECT 1 FROM @p WHERE valor IS NULL OR TRIM(valor) = N'')
    THROW 57916, 'TEST FAILED: DEUDA001_P2_TD115_03 faltan los parametros IDENTIDAD/PERFILES_CORRECCION_ESTUDIANTE o _DECANO.', 1;
IF EXISTS (
    SELECT 1
    FROM @p p
    CROSS APPLY STRING_SPLIT(p.valor, N',') s
    WHERE NOT EXISTS (SELECT 1 FROM dbo.Perfil pf
                      WHERE pf.codigo COLLATE Latin1_General_BIN = TRIM(s.value) COLLATE Latin1_General_BIN))
BEGIN
    DECLARE @m3 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD115_03 los parametros IDENTIDAD/PERFILES_CORRECCION_* deben listar Perfil.codigo (AD, DE, CD, DO, ES); valores actuales: ',
        (SELECT STRING_AGG(CONCAT(clave, N'=', valor), N'; ') FROM @p));
    THROW 57917, @m3, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD115_03_PARAMETROS_PERFILES_CORRECCION_SON_CODIGOS';
GO

-- 08: el validador RECHAZA nombres de perfil (decision del orquestador 2026-12-05: solo Perfil.codigo)
DECLARE @u8 UNIQUEIDENTIFIER, @corr8 UNIQUEIDENTIFIER = NEWID();
DECLARE @mu8 NVARCHAR(4000), @mt8 NVARCHAR(4000), @ok8 BIT, @val NVARCHAR(50), @malos NVARCHAR(500) = N'';
SELECT TOP 1 @u8 = up.idUsuario
FROM dbo.uv_usuario_perfil up
WHERE up.codigoPerfil = 'DO' AND up.estado = 1
  AND (SELECT COUNT(*) FROM dbo.uv_usuario_perfil x WHERE x.idUsuario = up.idUsuario) = 1
ORDER BY up.idUsuario;
IF @u8 IS NULL THROW 57918, 'TEST FAILED: DEUDA001_P2_TD115_08 fixture: falta un docente activo con un solo perfil.', 1;
DECLARE cn CURSOR LOCAL FAST_FORWARD FOR SELECT v FROM (VALUES (N'DOCENTE'), (N'docente'), (N'Docente'), (N'ES,DOCENTE')) x(v);
OPEN cn; FETCH NEXT FROM cn INTO @val;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC dbo.usp_validar_permiso_rbac_usuario_interno @idUsuario = @u8, @codigoPerfilRequerido = @val, @idCorrelacion = @corr8,
        @mensajeUsuarioResultado = @mu8 OUTPUT, @mensajeTecnicoResultado = @mt8 OUTPUT, @estadoResultado = @ok8 OUTPUT;
    IF @ok8 <> 0 OR @mt8 NOT LIKE N'DBCODE=SEC_001|%' SET @malos = CONCAT(@malos, @val, N'; ');
    FETCH NEXT FROM cn INTO @val;
END
CLOSE cn; DEALLOCATE cn;
IF @malos <> N''
BEGIN
    DECLARE @m8 NVARCHAR(1000) = CONCAT(N'TEST FAILED: DEUDA001_P2_TD115_08 el validador debe rechazar (estadoResultado=0, DBCODE=SEC_001) los nombres de perfil; se aceptaron: ', @malos);
    THROW 57932, @m8, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_TD115_08_VALIDADOR_RECHAZA_NOMBRE';
GO

IF @@TRANCOUNT <> 0 THROW 57919, 'TEST FAILED: DEUDA001_P2_TD115 dejo transacciones abiertas.', 1;
PRINT 'TEST END: test_deuda001_p2_td115_rbac_codigo';
GO
