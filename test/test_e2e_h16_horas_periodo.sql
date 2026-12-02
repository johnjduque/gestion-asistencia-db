USE [gestionasistenciadb];
GO
-- E2E 2026-11-30, H-16 (etiqueta de horas frente al porcentaje de inasistencia). Migracion 88.
-- El porcentaje de inasistencia se calcula sobre las horas del periodo (uv_resumen_asistencia_estudiante_grupo.horasPeriodo: sesiones que
-- cuentan para el periodo, no canceladas, dictadas o por dictar). La planilla del docente rotulaba las horas sobre las dictadas porque el SP
-- no entregaba esa base. Ahora la entrega, al final del resultset.
--   E2EH16_01  usp_consultar_resumen_asistencia_grupo_docente_paginado devuelve horasPeriodo (DECIMAL) y coincide con la vista por estudiante
--   E2EH16_02  usp_consultar_resumen_asistencia_estudiante devuelve horasPeriodo y coincide con la vista por grupo
--   E2EH16_03  horasPeriodo no cambia el resto del resultset: el porcentaje sigue siendo horasFalta / horasPeriodo
-- Solo lectura; @@TRANCOUNT = 0 al terminar.
SET NOCOUNT ON;
PRINT 'TEST START: test_e2e_h16_horas_periodo';
BEGIN TRY
    -- ---- fixture: un grupo con horas del periodo y su docente titular; un estudiante matriculado en un grupo con horas del periodo
    DECLARE @idGrupo UNIQUEIDENTIFIER, @uDoc UNIQUEIDENTIFIER, @uEst UNIQUEIDENTIFIER, @corr UNIQUEIDENTIFIER = NEWID();
    SELECT TOP 1 @idGrupo = r.idGrupo, @uDoc = d.usuario
    FROM dbo.uv_resumen_asistencia_estudiante_grupo r
    INNER JOIN dbo.Grupo g ON g.id = r.idGrupo
    INNER JOIN dbo.Docente d ON d.id = g.docente
    INNER JOIN dbo.Usuario u ON u.id = d.usuario AND u.estado = 1
    WHERE r.horasPeriodo > 0
    GROUP BY r.idGrupo, d.usuario
    ORDER BY r.idGrupo;
    SELECT TOP 1 @uEst = e.usuario
    FROM dbo.uv_resumen_asistencia_estudiante_grupo r
    INNER JOIN dbo.Estudiante e ON e.id = r.idEstudiante
    INNER JOIN dbo.Usuario u ON u.id = e.usuario AND u.estado = 1
    WHERE r.horasPeriodo > 0
    ORDER BY e.usuario;
    IF @idGrupo IS NULL OR @uDoc IS NULL OR @uEst IS NULL
        THROW 59990, 'TEST FAILED: E2EH16 el fixture no encontro un grupo y un estudiante con horas del periodo.', 1;

    -- ---- E2EH16_01: docente
    IF NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID('dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado'), NULL)
                   WHERE name = 'horasPeriodo' AND system_type_name LIKE 'decimal%')
        THROW 59991, 'TEST FAILED: E2EH16_01 el resultset del docente no tiene la columna horasPeriodo (DECIMAL).', 1;
    CREATE TABLE #doc (_k INT);
    DECLARE @cols NVARCHAR(MAX) = (SELECT STRING_AGG(CAST(CONCAT(QUOTENAME(name), N' ', system_type_name, N' NULL') AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY column_ordinal)
        FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID('dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado'), NULL));
    EXEC (N'ALTER TABLE #doc ADD ' + @cols);
    ALTER TABLE #doc DROP COLUMN _k;
    INSERT #doc EXEC dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado
        @idUsuarioEjecutor = @uDoc, @idCorrelacion = @corr, @idGrupo = @idGrupo, @numeroPagina = 1, @tamanoPagina = 100, @busqueda = NULL;
    IF NOT EXISTS (SELECT 1 FROM #doc) OR NOT EXISTS (SELECT 1 FROM #doc WHERE horasPeriodo > 0)
        THROW 59992, 'TEST FAILED: E2EH16_01 la planilla del docente no devolvio filas con horasPeriodo > 0.', 1;
    IF EXISTS (SELECT 1 FROM #doc d INNER JOIN dbo.uv_resumen_asistencia_estudiante_grupo r ON r.idEstudiante = d.idEstudiante AND r.idGrupo = @idGrupo
               WHERE ISNULL(d.horasPeriodo, -1) <> ISNULL(r.horasPeriodo, -1))
        THROW 59993, 'TEST FAILED: E2EH16_01 horasPeriodo del docente no coincide con la vista.', 1;
    PRINT 'TEST_PASS:E2EH16_01_HORAS_PERIODO_DOCENTE';

    -- ---- E2EH16_03: el porcentaje sigue siendo horasFalta / horasPeriodo (la etiqueta nueva tiene la misma base que el porcentaje)
    IF EXISTS (SELECT 1 FROM #doc WHERE horasPeriodo > 0
               AND ABS(porcentajeInasistencia - dbo.ufn_calcular_porcentaje_inasistencia_horas(horasFalta, horasPeriodo)) > 0.01)
        THROW 59994, 'TEST FAILED: E2EH16_03 el porcentaje no es horasFalta / horasPeriodo.', 1;
    PRINT 'TEST_PASS:E2EH16_03_PORCENTAJE_SOBRE_HORAS_PERIODO';

    -- ---- E2EH16_02: estudiante
    IF NOT EXISTS (SELECT 1 FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID('dbo.usp_consultar_resumen_asistencia_estudiante'), NULL)
                   WHERE name = 'horasPeriodo' AND system_type_name LIKE 'decimal%')
        THROW 59995, 'TEST FAILED: E2EH16_02 el resultset del estudiante no tiene la columna horasPeriodo (DECIMAL).', 1;
    CREATE TABLE #est (_k INT);
    SET @cols = (SELECT STRING_AGG(CAST(CONCAT(QUOTENAME(name), N' ', system_type_name, N' NULL') AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY column_ordinal)
        FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID('dbo.usp_consultar_resumen_asistencia_estudiante'), NULL));
    EXEC (N'ALTER TABLE #est ADD ' + @cols);
    ALTER TABLE #est DROP COLUMN _k;
    SET @corr = NEWID();
    INSERT #est EXEC dbo.usp_consultar_resumen_asistencia_estudiante @idUsuarioEjecutor = @uEst, @idCorrelacion = @corr;
    IF NOT EXISTS (SELECT 1 FROM #est WHERE horasPeriodo > 0)
        THROW 59996, 'TEST FAILED: E2EH16_02 el resumen del estudiante no devolvio filas con horasPeriodo > 0.', 1;
    IF EXISTS (SELECT 1 FROM #est s INNER JOIN dbo.uv_resumen_asistencia_estudiante_grupo r ON r.idEstudiante = s.idEstudiante AND r.idGrupo = s.idGrupo
               WHERE ISNULL(s.horasPeriodo, -1) <> ISNULL(r.horasPeriodo, -1))
        THROW 59997, 'TEST FAILED: E2EH16_02 horasPeriodo del estudiante no coincide con la vista.', 1;
    PRINT 'TEST_PASS:E2EH16_02_HORAS_PERIODO_ESTUDIANTE';

    DROP TABLE #doc; DROP TABLE #est;
END TRY
BEGIN CATCH
    IF OBJECT_ID('tempdb..#doc') IS NOT NULL DROP TABLE #doc;
    IF OBJECT_ID('tempdb..#est') IS NOT NULL DROP TABLE #est;
    DECLARE @err NVARCHAR(2000) = CONCAT(ERROR_MESSAGE(), N' (linea ', ERROR_LINE(), N')');
    PRINT @err;
    THROW;
END CATCH
IF @@TRANCOUNT <> 0 THROW 59998, 'TEST FAILED: E2EH16_TRANCOUNT transaccion abierta.', 1;
PRINT 'TEST_PASS:E2EH16_TRANCOUNT_ZERO';
GO
