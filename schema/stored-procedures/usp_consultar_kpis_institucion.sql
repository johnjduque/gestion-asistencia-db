USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_institucion (HU133, HU135, HU136, HU138). READ_QUERY_RESULTSET de una fila. Solo lectura.
-- Mismas definiciones que las olas 1 y 2: persona = peor clasificacion de sus matriculas activas; ausentismo ponderado por
-- matricula activa (sesionesEjecutadas = suma por matricula); retencion = (regular + riesgo) / total.
-- Cumplimiento (HU138) = sesiones vencidas con registro / sesiones vencidas. Censo (HU135/HU136): con matricula o grupo activo
-- en el periodo y registrados (H-59: el universo de su listado, activos e inactivos; estudiantes = con programa; docentes = con vinculo activo a un programa).
-- Lo que no puede calcularse es NULL; nunca un valor por defecto.
-- CIERRE-W3I: columnas nuevas AL FINAL: facultadesActivas, totalDecanos y decanosActivos (decanos de las facultades de la institucion; H-59: tambien
-- los decanos aun sin facultad, porque Personas > Decanos los lista).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas de consulta. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_institucion]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idInstitucion UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @sesiones INT = 0, @faltas INT = 0;
    DECLARE @tomasDictadas INT = 0, @horasDictadas DECIMAL(12,6) = 0, @horasFalta DECIMAL(12,6) = 0, @horasPeriodo DECIMAL(12,6) = 0;
    DECLARE @vencidas INT = 0, @conRegistro INT = 0;
    DECLARE @docentesActivos INT = 0;
    DECLARE @facultades INT;
    DECLARE @programas INT;
    DECLARE @estudiantesRegistrados INT;
    DECLARE @docentesRegistrados INT;
    DECLARE @totalDecanos INT;
    DECLARE @facultadesActivas INT;
    DECLARE @decanosActivos INT;
    DECLARE @ausentismo DECIMAL(5,2);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_institucion_administrador_interno)
        EXEC dbo.usp_resolver_institucion_administrador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idInstitucion = @idInstitucion OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_institucion_interno)
        EXEC dbo.usp_resolver_periodo_kpi_institucion_interno @idInstitucion = @idInstitucion, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @facultades = (SELECT COUNT(*) FROM dbo.uv_facultad f WHERE f.idInstitucion = @idInstitucion);
        SET @programas = (SELECT COUNT(*) FROM dbo.uv_programa p WHERE p.idInstitucion = @idInstitucion);
        SET @estudiantesRegistrados = (
            SELECT COUNT(DISTINCT ep.idEstudiante)
            FROM dbo.uv_estudiante_programa ep
            INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
            INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = ep.idEstudiante
            WHERE p.idInstitucion = @idInstitucion);
        -- H-59: la base de cada tarjeta es el universo de su listado (Personas > Estudiantes / Docentes / Decanos). Estudiantes: con vinculo a un
        -- programa (EstudiantePrograma); docentes: con vinculo activo a un programa (DocentePrograma.estado = 1, el listado por defecto); en ambos,
        -- activos e inactivos (el listado los muestra con su estado). Decanos: todos los de la institucion y los aun sin facultad (el listado los incluye).
        SET @docentesRegistrados = (
            SELECT COUNT(DISTINCT dp.idDocente)
            FROM dbo.uv_docente_programa dp
            WHERE dp.idInstitucion = @idInstitucion AND dp.estaActivoVinculacion = 1);

        SET @totalDecanos = (SELECT COUNT(DISTINCT d.id) FROM dbo.uv_decano d WHERE d.idInstitucion = @idInstitucion OR d.idInstitucion IS NULL);
        SET @facultadesActivas = (SELECT COUNT(*) FROM dbo.uv_facultad f WHERE f.idInstitucion = @idInstitucion AND f.estaActivaFacultad = 1);
        SET @decanosActivos = (SELECT COUNT(DISTINCT d.id) FROM dbo.uv_decano d WHERE (d.idInstitucion = @idInstitucion OR d.idInstitucion IS NULL) AND d.estaActivoDecano = 1);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = COUNT(CASE WHEN x.peor = 1 THEN 1 END),
                    @riesgo = COUNT(CASE WHEN x.peor = 2 THEN 1 END),
                    @perdida = COUNT(CASE WHEN x.peor = 3 THEN 1 END)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: ver usp_consultar_kpis_decano; las seis sumas juntas llevan a un plan de ~120 s, por separado ~0.1 s cada grupo.
            SELECT  @sesiones = CASE WHEN SUM(r.sesionesEjecutadas) IS NULL THEN 0 ELSE SUM(r.sesionesEjecutadas) END,
                    @faltas = CASE WHEN SUM(r.faltasSinJustaCausa) IS NULL THEN 0 ELSE SUM(r.faltasSinJustaCausa) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = CASE WHEN SUM(r.tomasDictadas) IS NULL THEN 0 ELSE SUM(r.tomasDictadas) END,
                    @horasDictadas = CASE WHEN SUM(r.horasDictadas) IS NULL THEN 0 ELSE SUM(r.horasDictadas) END,
                    @horasFalta = CASE WHEN SUM(r.horasFalta) IS NULL THEN 0 ELSE SUM(r.horasFalta) END,
                    @horasPeriodo = CASE WHEN SUM(r.horasPeriodo) IS NULL THEN 0 ELSE SUM(r.horasPeriodo) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @vencidas = COUNT(CASE WHEN c.estaVencida = 1 THEN 1 END),
                    @conRegistro = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1 THEN 1 END)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = c.idGrupo AND p.idInstitucion = @idInstitucion) AND c.idPeriodoAcademico = @idPeriodo;

            SELECT  @docentesActivos = COUNT(DISTINCT g.idDocente)
            FROM    dbo.uv_grupo g
            INNER JOIN dbo.uv_grupo_programa gp ON gp.idGrupo = g.id
            INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
            INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
            WHERE   p.idInstitucion = @idInstitucion AND gp.idPeriodoAcademico = @idPeriodo AND gp.grupoEstaHablitado = 1 AND di.estaActivoUsuario = 1;
        END

        -- CULM-001 B.2 (CONTRACT §2.9, DEC-012/DEC-024): ausentismo por horas = 100 * Sigma horasFalta / Sigma horasDictadas de las
        -- matriculas A (antes faltas / sesiones); con sesiones de igual duracion y una toma, identico.
        -- ATA D2: el denominador es Sigma horasPeriodo (horas de todas las sesiones del periodo, no solo las ya dictadas).
        SET @ausentismo = CAST(CASE WHEN @horasPeriodo = 0 THEN NULL ELSE 100.0 * @horasFalta / @horasPeriodo END AS DECIMAL(5,2));

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idInstitucion = i.id,
            nombreInstitucion = i.nombre,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalFacultades = @facultades,
            totalProgramas = @programas,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaRetencion = CAST(CASE WHEN @total = 0 THEN NULL ELSE 100.0 * (@regulares + @riesgo) / @total END AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(CASE WHEN @ausentismo IS NULL THEN NULL ELSE 100.0 - @ausentismo END AS DECIMAL(5,2)),
            sesionesVencidas = @vencidas,
            sesionesConRegistro = @conRegistro,
            porcentajeCumplimiento = CAST(CASE WHEN @vencidas = 0 THEN NULL ELSE 100.0 * @conRegistro / @vencidas END AS DECIMAL(5,2)),
            estudiantesConMatriculaActiva = @total,
            estudiantesRegistrados = @estudiantesRegistrados,
            docentesConGrupoActivo = @docentesActivos,
            docentesRegistrados = @docentesRegistrados,
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            tomasDictadas = @tomasDictadas,
            horasDictadas = @horasDictadas,
            horasFalta = @horasFalta,
            totalDecanos = @totalDecanos,
            decanosActivos = @decanosActivos,
            facultadesActivas = @facultadesActivas
        FROM dbo.uv_institucion i
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE i.id = @idInstitucion;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
