USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- E2E 2026-12-10, paquete P1 (migracion 112): integridad de administracion y decanatura, rango de periodos y paginacion.
--   P1_01  objetos: mensajes PER_013, FAC_003, FAC_004 y PROG_009 y parametros PERIODO/ANIO_MINIMO y ANIO_MAXIMO
--   P1_02  F1: una pagina que desborda el desplazamiento (INT) responde PAG_001, no un error aritmetico (validador comun y SP con validacion propia)
--   P1_03  F8: un estado de periodo fuera del catalogo es una entrada invalida (GEN_002)
--   P1_04  periodos: fecha de fin en el anio 9999 o inicio en el anio 1 -> PER_013 sin escrituras
--   P1_05  F-04: un periodo cerrado no se edita (PER_008) ni se elimina (PER_008)
--   P1_06  F-01: un decano que ya titulariza una facultad activa no se asigna a otra facultad nueva (FAC_002)
--   P1_07  F-02: el alta de un decano en una facultad con titular activo -> FAC_003 sin escrituras
--   P1_08  F-03: el alta de un coordinador en un programa con coordinador activo -> PROG_009 sin escrituras
--   P1_09  una facultad con programas activos no se inactiva (FAC_004)
--   P1_11  V2B-011: alternar el estado del plan de forma atomica (cambia, vuelve, PLA_002, sin permiso)
--   P1_10  el nombre de una facultad no se repite aunque cambien mayusculas y tildes
-- Todo corre en UNA transaccion con ROLLBACK final.
-- ============================================================================
IF OBJECT_ID('tempdb..#p1_expect') IS NOT NULL DROP PROCEDURE #p1_expect;
GO
CREATE PROCEDURE #p1_expect @label VARCHAR(100), @ok BIT
AS
BEGIN
    IF @ok IS NULL OR @ok <> 1
    BEGIN
        DECLARE @m NVARCHAR(300) = CONCAT(N'TEST FAILED: ', @label);
        THROW 59660, @m, 1;
    END
END;
GO

PRINT 'TEST START: test_e2e_p1_integridad';

DECLARE @uAdmin UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a INNER JOIN dbo.Usuario u ON u.id = a.usuario WHERE u.estado = 1 ORDER BY a.id);
DECLARE @inst UNIQUEIDENTIFIER, @uDecano UNIQUEIDENTIFIER, @facultad UNIQUEIDENTIFIER, @idDecano UNIQUEIDENTIFIER, @nombreFacultad NVARCHAR(150);
SELECT TOP 1 @uDecano = d.usuario, @idDecano = d.id, @facultad = f.id, @inst = f.institucion, @nombreFacultad = f.nombre
FROM dbo.Facultad f INNER JOIN dbo.Decano d ON d.id = f.decano
WHERE d.estado = 1 AND f.estado = 1
  AND EXISTS (SELECT 1 FROM dbo.Programa p INNER JOIN dbo.Coordinador c ON c.id = p.coordinador WHERE p.facultad = f.id AND p.estado = 1 AND c.estado = 1)
ORDER BY f.id;
DECLARE @idPrograma UNIQUEIDENTIFIER = (SELECT TOP 1 p.id FROM dbo.Programa p INNER JOIN dbo.Coordinador c ON c.id = p.coordinador
                                         WHERE p.facultad = @facultad AND p.estado = 1 AND c.estado = 1 ORDER BY p.id);
DECLARE @tipoCC UNIQUEIDENTIFIER = (SELECT TOP 1 id FROM dbo.TipoIdentificacion WHERE tipoIdentificacion = 'CC');
IF @uAdmin IS NULL OR @uDecano IS NULL OR @idPrograma IS NULL OR @tipoCC IS NULL
    THROW 59661, 'TEST FAILED: P1 faltan fixtures del seed (administrador, decano con facultad y programa con coordinador, tipo CC).', 1;

DECLARE @hash NVARCHAR(500) = N'HashBackend_QaE2eP1Integridad1234567890';
DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @ok BIT, @err NVARCHAR(4000), @n INT, @nUsuarios INT, @nFacultades INT, @nPeriodos INT;
DECLARE @idPeriodo UNIQUEIDENTIFIER = NEWID(), @idNuevo UNIQUEIDENTIFIER = NEWID(), @idPlanInexistente UNIQUEIDENTIFIER = NEWID(), @nombreMayusculas NVARCHAR(150);

CREATE TABLE #p1_res (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);
CREATE TABLE #p1_per (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT, idPeriodo UNIQUEIDENTIFIER);

BEGIN TRANSACTION;
BEGIN TRY
    -- ---------------------------------------------------------------- P1_01 objetos
    SET @ok = CASE WHEN (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('PER_013', 'FAC_003', 'FAC_004', 'PROG_009')) = 4
              AND (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('PER_013', 'FAC_003', 'FAC_004', 'PROG_009')) = 4
              AND (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave IN ('ANIO_MINIMO', 'ANIO_MAXIMO')) = 2 THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_01_OBJETOS', @ok;
    PRINT 'TEST_PASS:P1_01_OBJETOS';

    -- ---------------------------------------------------------------- P1_02 F1: desbordamiento del desplazamiento
    SET @err = NULL;
    BEGIN TRY
        EXEC dbo.usp_consultar_periodos_academicos_paginado @idUsuarioEjecutor = @uAdmin, @idCorrelacion = @corr, @numeroPagina = 2147483647, @tamanoPagina = 50;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_MESSAGE();
    END CATCH
    SET @ok = CASE WHEN @err LIKE N'DBCODE=PAG_001|%' THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_02_DESBORDE_VALIDADOR_COMUN', @ok;
    SET @err = NULL;
    BEGIN TRY
        EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @numeroPagina = 2147483647, @tamanoPagina = 100, @idCorrelacion = @corr;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_MESSAGE();
    END CATCH
    SET @ok = CASE WHEN @err LIKE N'DBCODE=PAG_001|%' THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_02_DESBORDE_SP_CON_VALIDACION_PROPIA', @ok;
    PRINT 'TEST_PASS:P1_02_DESBORDE_PAG_001';

    -- ---------------------------------------------------------------- P1_03 F8: estado fuera del catalogo
    SET @err = NULL;
    BEGIN TRY
        EXEC dbo.usp_consultar_periodos_academicos_consulta_paginado @idUsuario = @uAdmin, @estado = 'OTRO', @numeroPagina = 1, @tamanoPagina = 20, @idCorrelacion = @corr;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_MESSAGE();
    END CATCH
    SET @ok = CASE WHEN @err LIKE N'DBCODE=GEN_002|%' THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_03_ESTADO_INVALIDO', @ok;
    PRINT 'TEST_PASS:P1_03_ESTADO_INVALIDO';

    -- ---------------------------------------------------------------- P1_04 rango de anios del periodo
    SELECT @nPeriodos = COUNT(*) FROM dbo.PeriodoAcademico;
    DELETE FROM #p1_per;
    INSERT #p1_per EXEC dbo.usp_crear_periodo_academico @idPeriodo = @idPeriodo, @nombre = N'QA-P1-9999', @fechaInicio = '9999-12-01', @fechaFin = '9999-12-31',
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_per WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PER_013|%')
                  AND (SELECT COUNT(*) FROM dbo.PeriodoAcademico) = @nPeriodos THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_04_ANIO_9999', @ok;
    DELETE FROM #p1_per;
    INSERT #p1_per EXEC dbo.usp_crear_periodo_academico @idPeriodo = @idPeriodo, @nombre = N'QA-P1-0001', @fechaInicio = '0001-01-10', @fechaFin = '0001-05-01',
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_per WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PER_013|%')
                  AND (SELECT COUNT(*) FROM dbo.PeriodoAcademico) = @nPeriodos THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_04_ANIO_0001', @ok;
    PRINT 'TEST_PASS:P1_04_RANGO_ANIOS_PERIODO';

    -- ---------------------------------------------------------------- P1_05 F-04: periodo cerrado
    DELETE FROM #p1_per;
    INSERT #p1_per EXEC dbo.usp_crear_periodo_academico @idPeriodo = @idPeriodo, @nombre = N'QA-P1-2099-1', @fechaInicio = '2099-01-10', @fechaFin = '2099-05-01',
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_per WHERE estadoResultado = 1) AND EXISTS (SELECT 1 FROM dbo.PeriodoAcademico WHERE id = @idPeriodo) THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_05_PERIODO_CREADO', @ok;
    UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = SYSUTCDATETIME() WHERE id = @idPeriodo;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_actualizar_periodo_academico @idPeriodo = @idPeriodo, @nombre = N'QA-P1-2099-1B', @fechaInicio = '2099-01-10', @fechaFin = '2099-05-01',
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PER_008|%')
                  AND (SELECT nombre FROM dbo.PeriodoAcademico WHERE id = @idPeriodo) = N'QA-P1-2099-1' THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_05_ACTUALIZAR_CERRADO', @ok;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_eliminar_periodo_academico @idPeriodo = @idPeriodo, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PER_008|%')
                  AND EXISTS (SELECT 1 FROM dbo.PeriodoAcademico WHERE id = @idPeriodo) THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_05_ELIMINAR_CERRADO', @ok;
    PRINT 'TEST_PASS:P1_05_PERIODO_CERRADO_INMUTABLE';

    -- ---------------------------------------------------------------- P1_06 F-01: el decano ya titulariza otra facultad activa
    SELECT @nFacultades = COUNT(*) FROM dbo.Facultad;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_crear_facultad @id = @idNuevo, @nombre = N'QA P1 Facultad Nueva', @idInstitucion = @inst, @idDecano = @idDecano,
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=FAC_002|%')
                  AND (SELECT COUNT(*) FROM dbo.Facultad) = @nFacultades THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_06_DECANO_DE_DOS_FACULTADES', @ok;
    PRINT 'TEST_PASS:P1_06_FAC_002_ALTA_FACULTAD';

    -- ---------------------------------------------------------------- P1_07 F-02: alta de decano en facultad con titular activo
    SELECT @nUsuarios = COUNT(*) FROM dbo.Usuario;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_crear_decano @idDecano = NULL, @numeroIdentificacion = 919400001, @primerNombre = N'Nuevo', @segundoNombre = N'',
        @primerApellido = N'Decano', @segundoApellido = N'P1', @correo = N'decano.nuevo.qa.p1@uco.edu.co', @idFacultad = @facultad, @nombreFacultad = NULL,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=FAC_003|%')
                  AND (SELECT decano FROM dbo.Facultad WHERE id = @facultad) = @idDecano
                  AND (SELECT COUNT(*) FROM dbo.Usuario) = @nUsuarios THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_07_ALTA_DECANO_EN_FACULTAD_CON_TITULAR', @ok;
    PRINT 'TEST_PASS:P1_07_FAC_003';

    -- ---------------------------------------------------------------- P1_08 F-03: alta de coordinador en programa con coordinador activo
    DECLARE @idCoordActual UNIQUEIDENTIFIER = (SELECT coordinador FROM dbo.Programa WHERE id = @idPrograma);
    SELECT @nUsuarios = COUNT(*) FROM dbo.Usuario;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_crear_coordinador @idCoordinador = NULL, @numeroIdentificacion = 919400002, @primerNombre = N'Nuevo', @segundoNombre = N'',
        @primerApellido = N'Coord', @segundoApellido = N'P1', @correo = N'coord.nuevo.qa.p1@uco.edu.co', @idPrograma = @idPrograma, @idFacultad = @facultad,
        @password = @hash, @idCorrelacion = @corr, @idUsuarioEjecutor = @uDecano, @idTipoIdIdentificacion = @tipoCC;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PROG_009|%')
                  AND (SELECT coordinador FROM dbo.Programa WHERE id = @idPrograma) = @idCoordActual
                  AND (SELECT COUNT(*) FROM dbo.Usuario) = @nUsuarios THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_08_ALTA_COORDINADOR_EN_PROGRAMA_CON_COORDINADOR', @ok;
    PRINT 'TEST_PASS:P1_08_PROG_009';

    -- ---------------------------------------------------------------- P1_09 no se inactiva una facultad con programas activos
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_cambiar_estado_facultad @id = @facultad, @estaActiva = 0, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=FAC_004|%')
                  AND (SELECT estado FROM dbo.Facultad WHERE id = @facultad) = 1 THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_09_INACTIVAR_FACULTAD_CON_PROGRAMAS', @ok;
    PRINT 'TEST_PASS:P1_09_FAC_004';

    -- ---------------------------------------------------------------- P1_10 nombre de facultad sin distinguir mayusculas ni tildes
    SELECT @nFacultades = COUNT(*) FROM dbo.Facultad;
    DELETE FROM #p1_res;
    SET @nombreMayusculas = UPPER(@nombreFacultad) COLLATE Latin1_General_100_CI_AI;
    INSERT #p1_res EXEC dbo.usp_crear_facultad @id = @idNuevo, @nombre = @nombreMayusculas, @idInstitucion = @inst, @idDecano = NULL,
        @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0) AND (SELECT COUNT(*) FROM dbo.Facultad) = @nFacultades THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_10_NOMBRE_FACULTAD_SIN_MAYUSCULAS_NI_TILDES', @ok;
    PRINT 'TEST_PASS:P1_10_NOMBRE_FACULTAD_UNICO';

    -- ---------------------------------------------------------------- P1_11 V2B-011: alternar el estado del plan de forma atomica
    DECLARE @idPlan UNIQUEIDENTIFIER, @uCoord UNIQUEIDENTIFIER, @estadoPlan BIT;
    SELECT TOP 1 @idPlan = pe.id, @uCoord = c.usuario, @estadoPlan = pe.estado
    FROM dbo.PlanEstudio pe INNER JOIN dbo.Programa p ON p.id = pe.programa INNER JOIN dbo.Coordinador c ON c.id = p.coordinador
    WHERE c.estado = 1 AND p.estado = 1 ORDER BY pe.id;
    IF @idPlan IS NULL THROW 59663, 'TEST FAILED: P1 sin plan de estudio con coordinador activo en el seed.', 1;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_alternar_estado_plan_estudio @idPlanEstudio = @idPlan, @idCorrelacion = @corr, @idUsuarioEjecutor = @uCoord;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 1) AND (SELECT estado FROM dbo.PlanEstudio WHERE id = @idPlan) <> @estadoPlan THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_11_ALTERNAR_CAMBIA', @ok;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_alternar_estado_plan_estudio @idPlanEstudio = @idPlan, @idCorrelacion = @corr, @idUsuarioEjecutor = @uCoord;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 1) AND (SELECT estado FROM dbo.PlanEstudio WHERE id = @idPlan) = @estadoPlan THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_11_ALTERNAR_VUELVE', @ok;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_alternar_estado_plan_estudio @idPlanEstudio = @idPlanInexistente, @idCorrelacion = @corr, @idUsuarioEjecutor = @uCoord;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PLA_002|%') THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_11_ALTERNAR_PLAN_INEXISTENTE', @ok;
    DELETE FROM #p1_res;
    INSERT #p1_res EXEC dbo.usp_alternar_estado_plan_estudio @idPlanEstudio = @idPlan, @idCorrelacion = @corr, @idUsuarioEjecutor = @uAdmin;
    SET @ok = CASE WHEN EXISTS (SELECT 1 FROM #p1_res WHERE estadoResultado = 0) AND (SELECT estado FROM dbo.PlanEstudio WHERE id = @idPlan) = @estadoPlan THEN 1 ELSE 0 END;
    EXEC #p1_expect 'P1_11_ALTERNAR_SIN_PERMISO', @ok;
    PRINT 'TEST_PASS:P1_11_ALTERNAR_ESTADO_PLAN';

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

IF @@TRANCOUNT <> 0 THROW 59662, 'TEST FAILED: P1 transaccion abierta.', 1;
PRINT 'TEST_PASS:P1_TRANCOUNT_ZERO';
PRINT 'TEST END: test_e2e_p1_integridad';
GO
