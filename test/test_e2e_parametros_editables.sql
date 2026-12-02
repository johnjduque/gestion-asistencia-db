USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;

-- E2E 2026-11-30 (migracion 83): los parametros de negocio nuevos de las correcciones E2E se editan desde el componente de
-- Parametros del administrador (HU168, lista blanca dbo.CatalogoParametroEdicion):
--   SESION/DURACION_MAXIMA_HORAS (H-21) [1, 12]; MATRICULA_QR/PIN_MAX_FALLOS (H-41) [3, 10];
--   MATRICULA_QR/PIN_VENTANA_MINUTOS (H-41) [5, 60]; ASISTENCIA_QR/TOLERANCIA_SEGUNDOS (H-10) [0, 30] y menor que
--   ASISTENCIA_QR/ROTACION_SEGUNDOS (regla cruzada estricta PRM_007 en las dos direcciones).
-- Todo dentro de una transaccion que se revierte.
PRINT 'TEST START: test_e2e_parametros_editables (migracion 83)';

-- E2EP_01 (estatico): filas editables con rango, presentacion y regla cruzada
IF (SELECT COUNT(*) FROM dbo.CatalogoParametroEdicion e INNER JOIN dbo.CatalogoParametro p ON p.id = e.parametro
    INNER JOIN (VALUES ('SESION', 'DURACION_MAXIMA_HORAS', CONVERT(DECIMAL(19,4), 1), CONVERT(DECIMAL(19,4), 12)),
                       ('MATRICULA_QR', 'PIN_MAX_FALLOS', 3, 10),
                       ('MATRICULA_QR', 'PIN_VENTANA_MINUTOS', 5, 60),
                       ('ASISTENCIA_QR', 'TOLERANCIA_SEGUNDOS', 0, 30)) v (grupo, clave, minimo, maximo)
        ON v.grupo = p.grupo AND v.clave = p.clave
    WHERE e.esEditable = 1 AND e.valorMinimo = v.minimo AND e.valorMaximo = v.maximo AND e.valoresPermitidos IS NULL
      AND e.etiqueta IS NOT NULL AND e.descripcion IS NOT NULL AND e.unidad IS NOT NULL AND e.categoriaVisual IS NOT NULL) <> 4
    THROW 59830, 'TEST FAILED E2EP_01: SESION/DURACION_MAXIMA_HORAS [1,12], MATRICULA_QR/PIN_MAX_FALLOS [3,10], PIN_VENTANA_MINUTOS [5,60] y ASISTENCIA_QR/TOLERANCIA_SEGUNDOS [0,30] deben ser editables con presentacion.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametroEdicion e INNER JOIN dbo.CatalogoParametro p ON p.id = e.parametro
               INNER JOIN dbo.CatalogoParametro m ON m.id = e.parametroDebeSerMenorQue
               WHERE p.grupo = 'ASISTENCIA_QR' AND p.clave = 'TOLERANCIA_SEGUNDOS' AND m.grupo = 'ASISTENCIA_QR' AND m.clave = 'ROTACION_SEGUNDOS')
    THROW 59831, 'TEST FAILED E2EP_01: ASISTENCIA_QR/TOLERANCIA_SEGUNDOS debe ser menor que ASISTENCIA_QR/ROTACION_SEGUNDOS (parametroDebeSerMenorQue).', 1;
PRINT 'TEST_PASS:E2EP_01_LISTA_BLANCA';
GO

DECLARE @admin UNIQUEIDENTIFIER = (SELECT TOP 1 a.usuario FROM dbo.Administrador a JOIN dbo.uv_usuario u ON u.id = a.usuario WHERE u.estaActivoUsuario = 1 ORDER BY a.id);
DECLARE @pDur UNIQUEIDENTIFIER = (SELECT id FROM dbo.CatalogoParametro WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS');
DECLARE @pFal UNIQUEIDENTIFIER = (SELECT id FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave = 'PIN_MAX_FALLOS');
DECLARE @pVen UNIQUEIDENTIFIER = (SELECT id FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave = 'PIN_VENTANA_MINUTOS');
DECLARE @pTol UNIQUEIDENTIFIER = (SELECT id FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS');
DECLARE @pRot UNIQUEIDENTIFIER = (SELECT id FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'ROTACION_SEGUNDOS');
DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @f DATETIME, @err NVARCHAR(4000);
CREATE TABLE #e2ep (idCorrelacion UNIQUEIDENTIFIER NULL, mensajeUsuarioResultado NVARCHAR(4000) NULL, mensajeTecnicoResultado NVARCHAR(4000) NULL,
    estadoResultado BIT NOT NULL, idParametro UNIQUEIDENTIFIER NULL, grupo VARCHAR(100) NULL, clave VARCHAR(100) NULL,
    valorAnterior NVARCHAR(4000) NULL, valorNuevo NVARCHAR(4000) NULL, fechaModificacion DATETIME NULL);

BEGIN TRANSACTION;
BEGIN TRY
    IF @admin IS NULL OR @pDur IS NULL OR @pFal IS NULL OR @pVen IS NULL OR @pTol IS NULL OR @pRot IS NULL
        THROW 59832, 'TEST FAILED E2EP_02: faltan el administrador activo o alguno de los parametros (desplegar schema/ de la rama).', 1;

    -- E2EP_02: el administrador edita los tres parametros nuevos dentro del rango; fuera del rango responde PRM_005 sin escribir
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pDur;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pDur, @valor = N'13', @fechaModificacionEsperada = @f, @motivo = N'Fuera de rango de prueba', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pDur, @valor = N'0', @fechaModificacionEsperada = @f, @motivo = N'Fuera de rango de prueba', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    IF (SELECT COUNT(*) FROM #e2ep WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PRM[_]005|%') <> 2
       OR (SELECT valor FROM dbo.CatalogoParametro WHERE id = @pDur) <> N'6'
        THROW 59833, 'TEST FAILED E2EP_02: DURACION_MAXIMA_HORAS 13 y 0 deben responder PRM_005 sin escribir.', 1;
    TRUNCATE TABLE #e2ep;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pDur, @valor = N'8', @fechaModificacionEsperada = @f, @motivo = N'Ajuste de prueba E2E', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pFal;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pFal, @valor = N'7', @fechaModificacionEsperada = @f, @motivo = N'Ajuste de prueba E2E', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pVen;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pVen, @valor = N'30', @fechaModificacionEsperada = @f, @motivo = N'Ajuste de prueba E2E', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    IF (SELECT COUNT(*) FROM #e2ep WHERE estadoResultado = 1) <> 3
       OR (SELECT valor FROM dbo.CatalogoParametro WHERE id = @pDur) <> N'8'
       OR (SELECT valor FROM dbo.CatalogoParametro WHERE id = @pFal) <> N'7'
       OR (SELECT valor FROM dbo.CatalogoParametro WHERE id = @pVen) <> N'30'
        THROW 59834, 'TEST FAILED E2EP_02: el administrador debe poder editar DURACION_MAXIMA_HORAS, PIN_MAX_FALLOS y PIN_VENTANA_MINUTOS dentro del rango.', 1;
    TRUNCATE TABLE #e2ep;
    PRINT 'TEST_PASS:E2EP_02_EDICION_Y_RANGO';

    -- E2EP_03: la tolerancia no llega a la rotacion (PRM_007 en las dos direcciones) y tiene tope 30
    UPDATE dbo.CatalogoParametro SET valor = N'20' WHERE id = @pRot;
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pTol;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pTol, @valor = N'20', @fechaModificacionEsperada = @f, @motivo = N'Regla cruzada de prueba', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pTol, @valor = N'31', @fechaModificacionEsperada = @f, @motivo = N'Fuera de rango de prueba', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pRot;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pRot, @valor = N'15', @fechaModificacionEsperada = @f, @motivo = N'Ajuste de prueba E2E', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    UPDATE dbo.CatalogoParametro SET valor = N'25' WHERE id = @pTol;
    SELECT @f = fechaModificacion FROM dbo.CatalogoParametro WHERE id = @pRot;
    INSERT INTO #e2ep EXEC dbo.usp_actualizar_parametro @idParametro = @pRot, @valor = N'25', @fechaModificacionEsperada = @f, @motivo = N'Regla cruzada de prueba', @idCorrelacion = @corr, @idUsuarioEjecutor = @admin;
    IF (SELECT COUNT(*) FROM #e2ep WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PRM[_]007|%') <> 2
       OR NOT EXISTS (SELECT 1 FROM #e2ep WHERE estadoResultado = 0 AND mensajeTecnicoResultado LIKE N'DBCODE=PRM[_]005|%')
       OR (SELECT COUNT(*) FROM #e2ep WHERE estadoResultado = 1) <> 1
       OR (SELECT valor FROM dbo.CatalogoParametro WHERE id = @pRot) <> N'15'
        THROW 59835, 'TEST FAILED E2EP_03: TOLERANCIA >= ROTACION (y la inversa) deben responder PRM_007 y TOLERANCIA 31 PRM_005, sin escribir.', 1;
    TRUNCATE TABLE #e2ep;
    PRINT 'TEST_PASS:E2EP_03_TOLERANCIA_MENOR_QUE_ROTACION';
END TRY
BEGIN CATCH
    SET @err = ERROR_MESSAGE();
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
DROP TABLE IF EXISTS #e2ep;
IF @err IS NOT NULL THROW 59836, @err, 1;
IF @@TRANCOUNT = 0 PRINT 'TEST_PASS:E2EP_TRANCOUNT_ZERO';
GO
