USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P2: hallazgos de la revision independiente (I-1, I-3, I-4). Pruebas escritas ANTES de la correccion.
--   AUD_I1_01  un CAT_00x lanzado dentro de un TRY sale del CATCH como un unico DBCODE=CAT_00x al inicio del tecnico
--              (no DBCODE=SYS_001|[...MESSAGE=DBCODE=CAT_004|...] anidado). Escenario: usp_marcar_ausentes_toma_interno sin la razon SJC.
--   AUD_I1_02  un SP publico que relanza el tecnico de un interno (THROW 525xx, @mensajeErrorInterno) conserva el codigo del origen:
--              usp_validar_token_matricula_publico con un token inexistente sale con un unico DBCODE=MQR_001.
--   AUD_I3_01  la vista y los SP resuelven PERIODO/ESTADO_* igual: con los tres parametros inactivos la vista devuelve el mismo valor que
--              ufn_obtener_parametro (cadena vacia), nunca NULL.
--   AUD_I3_02  con PERIODO/ESTADO_CERRADO inactivo, un consumidor (usp_previsualizar_horario_grupo) falla cerrado con DBCODE=CAT_009.
--   AUD_I3_04  los cuatro consumidores (crear_grupo, cierre masivo, previsualizar, toggle) llevan el rechazo CAT_009.
--   AUD_I3_03  CAT_009 existe en los catalogos de usuario y tecnico.
--   AUD_I4_01  usp_resolver_revision_cancelacion no traduce el perfil por Perfil.nombre (ni lee uv_perfil): usa PERFIL/CODIGO_COORDINADOR.
-- ============================================================================
PRINT 'TEST START: test_deuda001_p2_auditoria';
GO

-- I1_01 ---------------------------------------------------------------------
DECLARE @orig NVARCHAR(MAX) = (SELECT valor FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA' AND clave = 'CODIGO_RAZON_SIN_JUSTA_CAUSA');
DECLARE @mu NVARCHAR(4000), @mt NVARCHAR(4000), @ok BIT, @tot INT, @c UNIQUEIDENTIFIER = NEWID(), @i1 UNIQUEIDENTIFIER = NEWID(), @i2 UNIQUEIDENTIFIER = NEWID(), @i3 UNIQUEIDENTIFIER = NEWID();
IF @orig IS NULL THROW 57960, 'TEST FAILED: DEUDA001_P2_AUD_I1_01 fixture: falta ASISTENCIA/CODIGO_RAZON_SIN_JUSTA_CAUSA.', 1;
UPDATE dbo.CatalogoParametro SET valor = N'ZZ_NO_EXISTE' WHERE grupo = 'ASISTENCIA' AND clave = 'CODIGO_RAZON_SIN_JUSTA_CAUSA';
BEGIN TRY
    EXEC dbo.usp_marcar_ausentes_toma_interno @idToma = @i1, @idSesion = @i2, @idGrupo = @i3, @fechaRegistroUtc = '2020-01-01',
        @idCorrelacion = @c, @totalMarcados = @tot OUTPUT, @mensajeUsuarioResultado = @mu OUTPUT, @mensajeTecnicoResultado = @mt OUTPUT, @estadoResultado = @ok OUTPUT;
END TRY
BEGIN CATCH
    SET @mt = CONCAT(N'ERROR_THROWN: ', ERROR_MESSAGE()); SET @ok = NULL;
END CATCH
UPDATE dbo.CatalogoParametro SET valor = @orig WHERE grupo = 'ASISTENCIA' AND clave = 'CODIGO_RAZON_SIN_JUSTA_CAUSA';
IF @ok IS NULL OR @ok <> 0 OR @mt NOT LIKE N'DBCODE=CAT_004|%' OR (LEN(@mt) - LEN(REPLACE(@mt, N'DBCODE=', N''))) / LEN(N'DBCODE=') <> 1
BEGIN
    DECLARE @m1 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_AUD_I1_01 el tecnico debe empezar por DBCODE=CAT_004| y contener DBCODE= una sola vez; recibido: ', LEFT(@mt, 300));
    THROW 57961, @m1, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I1_01_CAT_SIN_PREFIJO_ANIDADO';
GO

-- I1_02 ---------------------------------------------------------------------
-- usp_cerrar_toma_interno relanza (THROW 52521) el tecnico de usp_marcar_ausentes_toma_interno, que ya trae DBCODE=CAT_004|.
DECLARE @orig2 NVARCHAR(MAX) = (SELECT valor FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA' AND clave = 'CODIGO_RAZON_SIN_JUSTA_CAUSA');
DECLARE @g2 UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.Grupo ORDER BY id), @s2 UNIQUEIDENTIFIER = NEWID(), @t2 UNIQUEIDENTIFIER = NEWID(), @c2 UNIQUEIDENTIFIER = NEWID();
DECLARE @tot2 INT, @f2 DATETIME2(0), @mu2 NVARCHAR(4000), @mt2 NVARCHAR(4000), @ok2 BIT;
IF @g2 IS NULL OR @orig2 IS NULL THROW 57962, 'TEST FAILED: DEUDA001_P2_AUD_I1_02 fixture: faltan un grupo y el parametro de razon SJC.', 1;
BEGIN TRANSACTION;
DECLARE @num2 INT = 1 + (SELECT ISNULL(MAX(numero), 0) FROM dbo.Sesion WHERE grupo = @g2);
INSERT dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
VALUES (@s2, N'QA P2 auditoria', @num2, LEFT(REPLACE(CONVERT(VARCHAR(36), NEWID()), '-', ''), 8), 1, @g2, DATEADD(HOUR, -1, SYSUTCDATETIME()), DATEADD(HOUR, 1, SYSUTCDATETIME()), N'UTC_OWNER');
UPDATE dbo.CatalogoParametro SET valor = N'ZZ_NO_EXISTE' WHERE grupo = 'ASISTENCIA' AND clave = 'CODIGO_RAZON_SIN_JUSTA_CAUSA';
EXEC dbo.usp_cerrar_toma_interno @idToma = @t2, @idSesion = @s2, @idGrupo = @g2, @marcarAusentes = 1, @idCorrelacion = @c2,
    @totalAusentesMarcados = @tot2 OUTPUT, @fechaCierreUtc = @f2 OUTPUT, @mensajeUsuarioResultado = @mu2 OUTPUT, @mensajeTecnicoResultado = @mt2 OUTPUT, @estadoResultado = @ok2 OUTPUT;
ROLLBACK TRANSACTION;
IF @ok2 IS NULL OR @ok2 <> 0 OR @mt2 NOT LIKE N'DBCODE=CAT_004|%' OR (LEN(@mt2) - LEN(REPLACE(@mt2, N'DBCODE=', N''))) / LEN(N'DBCODE=') <> 1
BEGIN
    DECLARE @m2 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_AUD_I1_02 el relanzo del tecnico de un interno debe conservar un unico DBCODE=CAT_004 al inicio; recibido: ', LEFT(@mt2, 300));
    THROW 57963, @m2, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I1_02_RELANZO_CONSERVA_CODIGO_DEL_INTERNO';
GO

-- I3_01 ---------------------------------------------------------------------
BEGIN TRANSACTION;
UPDATE dbo.CatalogoParametro SET estaActivo = 0 WHERE grupo = 'PERIODO' AND clave IN ('ESTADO_PLANEACION', 'ESTADO_ACTIVO', 'ESTADO_CERRADO');
DECLARE @malos INT = (SELECT COUNT(*) FROM dbo.uv_periodo_academico p
                      WHERE p.estado IS NULL
                         OR p.estado NOT IN (CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
                                             CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
                                             CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20))));
DECLARE @total INT = (SELECT COUNT(*) FROM dbo.uv_periodo_academico);
ROLLBACK TRANSACTION;
IF @total = 0 THROW 57964, 'TEST FAILED: DEUDA001_P2_AUD_I3_01 fixture: no hay periodos academicos.', 1;
IF @malos > 0
BEGIN
    DECLARE @m3 NVARCHAR(500) = CONCAT(N'TEST FAILED: DEUDA001_P2_AUD_I3_01 con los parametros PERIODO/ESTADO_* inactivos la vista no coincide con ufn_obtener_parametro en ', @malos, N' de ', @total, N' periodos (estado NULL).');
    THROW 57965, @m3, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I3_01_VISTA_Y_SP_RESUELVEN_IGUAL';
GO

-- I3_02 ---------------------------------------------------------------------
-- Un SP publico con XACT_ABORT ON no se puede leer con INSERT ... EXEC cuando falla, asi que se usa un consumidor de lectura (relanza el error):
-- usp_previsualizar_horario_grupo. Los otros tres consumidores llevan el mismo bloque PASO 0 con CAT_009 (los verifica I3_04 sobre su definicion).
DECLARE @msg4 NVARCHAR(4000) = NULL, @c4 UNIQUEIDENTIFIER = NEWID();
DECLARE @admin4 UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a JOIN dbo.Usuario u ON u.id = a.usuario AND u.estado = 1 ORDER BY a.usuario);
IF @admin4 IS NULL THROW 57966, 'TEST FAILED: DEUDA001_P2_AUD_I3_02 fixture: falta un administrador activo.', 1;
UPDATE dbo.CatalogoParametro SET estaActivo = 0 WHERE grupo = 'PERIODO' AND clave = 'ESTADO_CERRADO';
BEGIN TRY
    EXEC dbo.usp_previsualizar_horario_grupo @horariosJSON = N'[]', @idCorrelacion = @c4, @idUsuarioEjecutor = @admin4;
END TRY
BEGIN CATCH
    SET @msg4 = ERROR_MESSAGE();
END CATCH
UPDATE dbo.CatalogoParametro SET estaActivo = 1 WHERE grupo = 'PERIODO' AND clave = 'ESTADO_CERRADO';
IF @msg4 IS NULL OR @msg4 NOT LIKE N'DBCODE=CAT_009|%'
BEGIN
    DECLARE @m5 NVARCHAR(2000) = CONCAT(N'TEST FAILED: DEUDA001_P2_AUD_I3_02 sin PERIODO/ESTADO_CERRADO la previsualizacion debe rechazar con DBCODE=CAT_009; recibido: ', LEFT(COALESCE(@msg4, N'sin error'), 300));
    THROW 57967, @m5, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I3_02_CONSUMIDOR_FALLA_CERRADO';
GO

-- I3_04 ---------------------------------------------------------------------
DECLARE @sinCheck NVARCHAR(500) = (SELECT STRING_AGG(o.name, N', ') FROM sys.sql_modules m INNER JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.name IN (N'usp_crear_grupo', N'usp_ejecutar_cierre_masivo_periodo', N'usp_previsualizar_horario_grupo', N'usp_toggle_estado_asignatura')
      AND m.definition NOT LIKE N'%DBCODE=CAT_009|%');
IF @sinCheck IS NOT NULL
BEGIN
    DECLARE @m6 NVARCHAR(1000) = CONCAT(N'TEST FAILED: DEUDA001_P2_AUD_I3_04 consumidores de PERIODO/ESTADO_* sin el rechazo CAT_009: ', @sinCheck);
    THROW 57971, @m6, 1;
END
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I3_04_LOS_CUATRO_CONSUMIDORES_FALLAN_CERRADO';
GO

-- I3_03 ---------------------------------------------------------------------
IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'CAT_009') OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'CAT_009')
    THROW 57968, 'TEST FAILED: DEUDA001_P2_AUD_I3_03 falta CAT_009 en los catalogos de mensajes.', 1;
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I3_03_CAT_009_SEMBRADO';
GO

-- I4_01 ---------------------------------------------------------------------
DECLARE @def NVARCHAR(MAX) = OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_resolver_revision_cancelacion'));
SET @def = (SELECT STRING_AGG(CASE WHEN CHARINDEX(N'--', l.value) > 0 THEN LEFT(l.value, CHARINDEX(N'--', l.value) - 1) ELSE l.value END, CHAR(10))
            FROM STRING_SPLIT(REPLACE(@def, CHAR(13), N''), CHAR(10)) l);
IF @def LIKE N'%uv_perfil%' OR @def LIKE N'%pf.nombre%' OR @def NOT LIKE N'%CODIGO_COORDINADOR%'
    THROW 57969, 'TEST FAILED: DEUDA001_P2_AUD_I4_01 usp_resolver_revision_cancelacion no debe traducir el perfil por Perfil.nombre; debe usar PERFIL/CODIGO_COORDINADOR.', 1;
PRINT 'TEST_PASS:DEUDA001_P2_AUD_I4_01_RESOLVER_SIN_DEPENDENCIA_DEL_NOMBRE';
GO

IF @@TRANCOUNT <> 0 THROW 57970, 'TEST FAILED: DEUDA001_P2_AUD dejo transacciones abiertas.', 1;
PRINT 'TEST END: test_deuda001_p2_auditoria';
GO
