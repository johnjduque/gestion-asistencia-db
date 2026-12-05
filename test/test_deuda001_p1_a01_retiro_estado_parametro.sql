USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- ============================================================================
-- DEUDA-001 P1 / TD-CULM001-A-01: usp_retirar_estudiante_grupo debe resolver el estado de la matricula retirada con el parametro
-- MATRICULA/ESTADO_RETIRADA (como ya hacen usp_reactivar_matricula_retirada_interno y usp_consultar_materias_estudiante), no con
-- el literal codigo = 'I'. La prueba cambia el parametro, dentro de una transaccion que se revierte, a OTRO codigo de estado que
-- existe en el catalogo (el primero distinto de A e I) y exige que el retiro deje la matricula en ese estado.
-- Hoy el SP usa 'I' fijo: la matricula queda en I y la prueba falla.
-- Revierte todo al final (parametro, periodo y matricula quedan como estaban).
-- ============================================================================
PRINT 'TEST START: test_deuda001_p1_a01_retiro_estado_parametro';

DECLARE @group UNIQUEIDENTIFIER, @teacher UNIQUEIDENTIFIER, @periodo UNIQUEIDENTIFIER;
DECLARE @student UNIQUEIDENTIFIER, @eg UNIQUEIDENTIFIER, @userT UNIQUEIDENTIFIER;
DECLARE @estadoAlterno UNIQUEIDENTIFIER, @codigoAlterno NVARCHAR(10), @codigoOriginal NVARCHAR(10);

SELECT TOP 1 @group = g.id, @teacher = g.docente, @periodo = g.periodoAcademico
FROM dbo.Grupo g
WHERE (SELECT COUNT(*) FROM dbo.uv_estudiante_grupo x WHERE x.idGrupo = g.id AND x.codigoEstadoEstudiante = 'A') >= 1
ORDER BY g.id;
SELECT TOP 1 @student = eg.idEstudiante, @eg = eg.id
FROM dbo.uv_estudiante_grupo eg WHERE eg.idGrupo = @group AND eg.codigoEstadoEstudiante = 'A' ORDER BY eg.idEstudiante;
SELECT @userT = usuario FROM dbo.Docente WHERE id = @teacher;
SELECT TOP 1 @estadoAlterno = id, @codigoAlterno = codigo FROM dbo.uv_estado_estudiante_grupo WHERE codigo NOT IN ('A', 'I') ORDER BY codigo;
SET @codigoOriginal = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(10));

IF @group IS NULL OR @student IS NULL OR @userT IS NULL OR @estadoAlterno IS NULL OR @codigoAlterno IS NULL OR @periodo IS NULL
    THROW 57800, 'TEST FAILED: DEUDA001_P1_A01 fixture missing (seed data).', 1;
IF @codigoOriginal <> N'I'
    THROW 57801, 'TEST FAILED: DEUDA001_P1_A01 el parametro MATRICULA/ESTADO_RETIRADA debe valer I antes de la prueba.', 1;

DECLARE @corr UNIQUEIDENTIFIER = NEWID(), @zona NVARCHAR(100) = dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER');
DECLARE @hoyLocal DATE = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE);
CREATE TABLE #r (idCorrelacion UNIQUEIDENTIFIER, mensajeUsuarioResultado NVARCHAR(4000), mensajeTecnicoResultado NVARCHAR(4000), estadoResultado BIT);

BEGIN TRANSACTION;
BEGIN TRY
    UPDATE dbo.PeriodoAcademico SET fechaFin = DATEADD(DAY, 30, @hoyLocal) WHERE id = @periodo;
    UPDATE dbo.CatalogoParametro SET valor = @codigoAlterno WHERE grupo = 'MATRICULA' AND clave = 'ESTADO_RETIRADA';
    IF dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') <> @codigoAlterno
        THROW 57802, 'TEST FAILED: DEUDA001_P1_A01_01 no se pudo cambiar el parametro dentro de la transaccion.', 1;

    INSERT INTO #r EXEC dbo.usp_retirar_estudiante_grupo
        @idGrupo = @group, @idEstudiante = @student, @motivo = N'DEUDA001 P1 A-01 estado por parametro',
        @idCorrelacion = @corr, @idUsuarioEjecutor = @userT;
    IF NOT EXISTS (SELECT 1 FROM #r WHERE estadoResultado = 1)
        THROW 57803, 'TEST FAILED: DEUDA001_P1_A01_01 el retiro debia tener exito (RET_005).', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.EstudianteGrupo WHERE id = @eg AND estado = @estadoAlterno)
        THROW 57804, 'TEST FAILED: DEUDA001_P1_A01_01 el retiro debe dejar la matricula en el estado del parametro MATRICULA/ESTADO_RETIRADA (no en el literal I).', 1;
    PRINT 'TEST_PASS:DEUDA001_P1_A01_01_RETIRO_USA_PARAMETRO';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DECLARE @m NVARCHAR(2048) = ERROR_MESSAGE(); THROW 57899, @m, 1;
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
IF dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') <> N'I'
    THROW 57805, 'TEST FAILED: DEUDA001_P1_A01 la prueba debe revertir el parametro.', 1;
DROP TABLE #r;
PRINT 'TEST END: test_deuda001_p1_a01_retiro_estado_parametro';
GO
