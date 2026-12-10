-- ============================================================================
-- MIGRACION UP 121: E2E P3: indicadores de periodo cerrado (N8), nombres con guion/apostrofo (F-08), aviso de cierre (3A) y dias con tilde
--   Aplica las definiciones vigentes de los objetos listados.
--   Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 121 UP: E2E P3: indicadores de periodo cerrado (N8), nombres con guion/apostrofo (F-08), aviso de cierre (3A) y dias con tilde';
GO
-- >>> schema/functions/ufn_validar_texto.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    FUNCTION [dbo].[ufn_validar_texto] (
    @p_texto NVARCHAR(MAX)
)
RETURNS BIT
AS
BEGIN
    DECLARE @resultado BIT = 1;

    -- 1. Validaci?n de Vac?o o Nulo
    -- Si el valor es exactamente '', la funci?n devuelve 0
    IF @p_texto IS NULL OR TRIM(@p_texto) = ''
    BEGIN
        SET @resultado = 0;
    END
    -- 2. Validaci?n de caracteres permitidos (Incluye n?meros 0-9)
    -- Si encuentra algo que NO sea letras, n?meros, tildes o espacios, devuelve 0
    ELSE IF PATINDEX('%[^A-Za-zaeiouaeiouuu0-9 ''-]%', REPLACE(@p_texto, NCHAR(8217), N'''')) > 0
    BEGIN
        SET @resultado = 0;
    END
    -- E2E P3 (Ola 2 F-08 / V2B-073): el guion y el apostrofo (recto o tipografico) se admiten dentro del nombre ('Maria-Jose',
    -- 'O''Neil'), como en el cliente y el servicio web; no al inicio ni al final ni pegados a otro separador o espacio.
    ELSE IF REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'[-'']%' OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[-'']'
         OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[-''][-'' ]%' OR REPLACE(@p_texto, NCHAR(8217), N'''') LIKE N'%[ ][-'']%'
    BEGIN
        SET @resultado = 0;
    END

    RETURN @resultado;
END;
GO

GO
-- >>> schema/stored-procedures/usp_consultar_kpis_institucion.sql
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
                    @regulares = ISNULL(SUM(IIF(x.peor = 1, 1, 0)), 0),
                    @riesgo = ISNULL(SUM(IIF(x.peor = 2, 1, 0)), 0),
                    @perdida = ISNULL(SUM(IIF(x.peor = 3, 1, 0)), 0)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: ver usp_consultar_kpis_decano; las seis sumas juntas llevan a un plan de ~120 s, por separado ~0.1 s cada grupo.
            SELECT  @sesiones = ISNULL(SUM(r.sesionesEjecutadas), 0),
                    @faltas = ISNULL(SUM(r.faltasSinJustaCausa), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = ISNULL(SUM(r.tomasDictadas), 0),
                    @horasDictadas = ISNULL(SUM(r.horasDictadas), 0),
                    @horasFalta = ISNULL(SUM(r.horasFalta), 0),
                    @horasPeriodo = ISNULL(SUM(r.horasPeriodo), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @vencidas = ISNULL(SUM(IIF(c.estaVencida = 1, 1, 0)), 0),
                    @conRegistro = ISNULL(SUM(IIF(c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1, 1, 0)), 0)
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
        SET @ausentismo = CAST(IIF(@horasPeriodo = 0, NULL, 100.0 * @horasFalta / @horasPeriodo) AS DECIMAL(5,2));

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
            tasaRetencion = CAST(IIF(@total = 0, NULL, 100.0 * (@regulares + @riesgo) / @total) AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(IIF(@ausentismo IS NULL, NULL, 100.0 - @ausentismo) AS DECIMAL(5,2)),
            sesionesVencidas = @vencidas,
            sesionesConRegistro = @conRegistro,
            porcentajeCumplimiento = CAST(IIF(@vencidas = 0, NULL, 100.0 * @conRegistro / @vencidas) AS DECIMAL(5,2)),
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

GO
-- >>> schema/stored-procedures/usp_consultar_kpis_decano.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_decano (HU102, HU106, HU144). READ_QUERY_RESULTSET de una fila. Solo lectura.
-- Estudiante = persona con la peor clasificacion de sus matriculas activas de la facultad (D3).
-- Retencion = (regular + riesgo) / total (D2). Ausentismo = faltas / sesiones ejecutadas, ponderado por matricula activa (D1).
-- sesionesEjecutadas = suma por matricula activa (denominador del ausentismo). Aforo = matriculados activos / cupo de los grupos habilitados (D4).
-- Lo que no puede calcularse es NULL; nunca un valor por defecto.
-- CIERRE-W3I: columnas nuevas AL FINAL: totalCoordinadores (coordinadores activos de la facultad) y totalDocentes (docentes con vinculo
-- activo en algun programa de la facultad, contados una sola vez aunque esten en varios programas).
-- BD-7 (2026-11-22): columna AL FINAL horasPeriodo = base real del porcentaje (ATA D2): porcentajeAusentismo = 100 x horasFalta / horasPeriodo. La etiqueta
-- de la interfaz debe decir 'X h de falta sobre Y h del periodo' con horasPeriodo; horasDictadas es solo lo dictado hasta hoy.
-- E2E H-17 (2026-12-03, migracion 94): columna AL FINAL estudiantesCanceladosInasistencia = personas de la facultad con al menos una matricula
-- en estado MATRICULA/ESTADO_CANCELADA_INASISTENCIA en el periodo resuelto. No entran en 'En perdida' (esa cifra sigue contando solo matriculas activas).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas de consulta. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_decano]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idFacultad UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @sesiones INT = 0, @faltas INT = 0;
    DECLARE @tomasDictadas INT = 0, @horasDictadas DECIMAL(12,6) = 0, @horasFalta DECIMAL(12,6) = 0, @horasPeriodo DECIMAL(12,6) = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @programas INT;
    DECLARE @coordinadores INT;
    DECLARE @docentes INT;
    DECLARE @cancelados INT = 0;
    DECLARE @codigoCancelada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @ausentismo DECIMAL(5,2);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_facultad_decano_interno)
        EXEC dbo.usp_resolver_facultad_decano_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idFacultad = @idFacultad OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_facultad_interno)
        EXEC dbo.usp_resolver_periodo_kpi_facultad_interno @idFacultad = @idFacultad, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @programas = (SELECT COUNT(*) FROM dbo.uv_programa p WHERE p.idFacultad = @idFacultad);
        SET @coordinadores = (SELECT COUNT(DISTINCT c.id) FROM dbo.uv_coordinador c WHERE c.idFacultad = @idFacultad AND c.estaActivoCoordinador = 1);
        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idFacultad = @idFacultad AND dp.estaActivoDocentePrograma = 1);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = ISNULL(SUM(IIF(x.peor = 1, 1, 0)), 0),
                    @riesgo = ISNULL(SUM(IIF(x.peor = 2, 1, 0)), 0),
                    @perdida = ISNULL(SUM(IIF(x.peor = 3, 1, 0)), 0)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: las seis sumas en UNA sentencia llevan al optimizador a un plan de ~120 s con 6.3 mil matriculas (la vista recalcula las horas por fila);
            -- cada grupo por separado tarda ~0.1 s. Se parten en dos sentencias con el mismo filtro y el mismo resultado.
            SELECT  @sesiones = ISNULL(SUM(r.sesionesEjecutadas), 0),
                    @faltas = ISNULL(SUM(r.faltasSinJustaCausa), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = ISNULL(SUM(r.tomasDictadas), 0),
                    @horasDictadas = ISNULL(SUM(r.horasDictadas), 0),
                    @horasFalta = ISNULL(SUM(r.horasFalta), 0),
                    @horasPeriodo = ISNULL(SUM(r.horasPeriodo), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @grupos = COUNT(*),
                    @cupo = ISNULL(SUM(g.capacidadMaximaPermitida), 0),
                    @matriculados = ISNULL(SUM(g.estudiantesActivos), 0)
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad) AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1;

            -- E2E H-17: personas (no matriculas) con alguna matricula cancelada por inasistencia en el periodo, de los programas de la facultad
            SELECT  @cancelados = COUNT(DISTINCT egp.idEstudiante)
            FROM    dbo.uv_estudiante_grupo_programa egp
            INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma
            INNER JOIN dbo.uv_grupo g ON g.id = egp.idGrupo
            WHERE   p.idFacultad = @idFacultad AND g.idPeriodoAcademico = @idPeriodo AND egp.codigoEstadoEstudiante = @codigoCancelada;
        END

        -- CULM-001 B.2 (CONTRACT §2.9, DEC-012/DEC-024): ausentismo por horas = 100 * Sigma horasFalta / Sigma horasDictadas de las
        -- matriculas A (antes faltas / sesiones); con sesiones de igual duracion y una toma, identico.
        -- ATA D2: el denominador es Sigma horasPeriodo (horas de todas las sesiones del periodo, no solo las ya dictadas).
        SET @ausentismo = CAST(IIF(@horasPeriodo = 0, NULL, 100.0 * @horasFalta / @horasPeriodo) AS DECIMAL(5,2));

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idFacultad = f.id,
            nombreFacultad = f.nombreFacultad,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalProgramas = @programas,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaRetencion = CAST(IIF(@total = 0, NULL, 100.0 * (@regulares + @riesgo) / @total) AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(IIF(@ausentismo IS NULL, NULL, 100.0 - @ausentismo) AS DECIMAL(5,2)),
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(IIF(@cupo = 0, NULL, 100.0 * @matriculados / @cupo) AS DECIMAL(7,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            tomasDictadas = @tomasDictadas,
            horasDictadas = @horasDictadas,
            horasFalta = @horasFalta,
            totalCoordinadores = @coordinadores,
            totalDocentes = @docentes,
            horasPeriodo = @horasPeriodo,
            estudiantesCanceladosInasistencia = @cancelados
        FROM dbo.uv_facultad f
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE f.id = @idFacultad;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
-- >>> schema/stored-procedures/usp_consultar_kpis_coordinador.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_coordinador (HU065, HU070). READ_QUERY_RESULTSET (1 fila). Solo lectura: sin XACT_ABORT.
-- Ambito: el programa que coordina el ejecutor. Todas las cifras salen de las vistas de resumen (ver CONTRACT §1).
-- CIERRE-W3I: columnas nuevas AL FINAL para que el tablero no cuente en el cliente: totalDocentes (vinculos activos del programa,
-- sin repetir al docente), gruposActivos / cupoTotal / matriculadosActivos / tasaAforo (grupos habilitados del programa en el periodo
-- resuelto) y estudiantesRegistrados (padron del programa: estudiantes con EstudiantePrograma, sin filtrar por matricula).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas OPTION (RECOMPILE). Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_coordinador]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @programadas INT = 0, @vencidas INT = 0, @ejecutadas INT = 0, @sinRegistro INT = 0, @sinProcedencia INT = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @docentes INT;
    DECLARE @estudiantesRegistrados INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idPrograma = @idPrograma AND dp.estaActivoDocentePrograma = 1);
        SET @estudiantesRegistrados = (SELECT COUNT(DISTINCT ep.idEstudiante) FROM dbo.uv_estudiante_programa ep WHERE ep.idPrograma = @idPrograma);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = ISNULL(SUM(IIF(x.peor = 1, 1, 0)), 0),
                    @riesgo = ISNULL(SUM(IIF(x.peor = 2, 1, 0)), 0),
                    @perdida = ISNULL(SUM(IIF(x.peor = 3, 1, 0)), 0)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
                    WHERE   r.idPrograma = @idPrograma AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (RECOMPILE); -- @idPrograma/@idPeriodo se resuelven en los pasos 1 y 2: sin RECOMPILE el plan cacheado queda mal (~130 s con 5000 estudiantes)

            SELECT  @programadas = COUNT(*),
                    @vencidas = ISNULL(SUM(IIF(c.estaVencida = 1, 1, 0)), 0),
                    @ejecutadas = ISNULL(SUM(IIF(c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1, 1, 0)), 0),
                    @sinRegistro = ISNULL(SUM(IIF(c.estaVencida = 1 AND c.tieneRegistroAsistencia = 0, 1, 0)), 0),
                    @sinProcedencia = ISNULL(SUM(IIF(c.procedenciaIndeterminada = 1, 1, 0)), 0)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = c.idGrupo AND gp.idPrograma = @idPrograma) AND c.idPeriodoAcademico = @idPeriodo
            OPTION (RECOMPILE);

            SELECT  @grupos = COUNT(*),
                    @cupo = ISNULL(SUM(g.capacidadMaximaPermitida), 0),
                    @matriculados = ISNULL(SUM(g.estudiantesActivos), 0)
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = g.id AND gp.idPrograma = @idPrograma)
                    AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1
            OPTION (RECOMPILE);
        END

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idPrograma = p.id,
            nombrePrograma = p.nombrePrograma,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaPermanencia = CAST(IIF(@total = 0, NULL, 100.0 * (@regulares + @riesgo) / @total) AS DECIMAL(5,2)),
            sesionesProgramadas = @programadas,
            sesionesVencidas = @vencidas,
            sesionesEjecutadas = @ejecutadas,
            sesionesVencidasSinRegistro = @sinRegistro,
            sesionesSinProcedenciaTemporal = @sinProcedencia,
            porcentajeCumplimiento = CAST(IIF(@vencidas = 0, NULL, 100.0 * @ejecutadas / @vencidas) AS DECIMAL(5,2)),
            porcentajeProgresoCalendario = CAST(IIF(@programadas = 0, NULL, 100.0 * @vencidas / @programadas) AS DECIMAL(5,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            totalDocentes = @docentes,
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(IIF(@cupo = 0, NULL, 100.0 * @matriculados / @cupo) AS DECIMAL(7,2)),
            estudiantesRegistrados = @estudiantesRegistrados
        FROM dbo.uv_programa p
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE p.id = @idPrograma;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_pendientes_aviso_falta.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_pendientes_aviso_falta (ATA D1, ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS C; HU175)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando de sistema (sin usuario, como usp_cerrar_tomas_vencidas). Resultset:
-- idSesion, idGrupo, fechaHoraFinUtc de las sesiones que el job debe avisar en esta pasada (orden fechaHoraFin, id).
-- Una sesion esta pendiente cuando: no esta cancelada, tiene procedencia temporal confirmada, tiene al menos una toma y todas estan
-- cerradas, su ventana de registro ya cerro (ventanaCierreUtc <= ahora), no cerro hace mas de AVISO_FALTA_SESION/HORAS_MAXIMAS_ATRASO
-- horas (evita correos masivos al desplegar o recargar datos) y no tiene fila en AvisoFaltaSesion.
-- Lote: @tamanoLote o, si es NULL, AVISO_FALTA_SESION/LOTE. Con AVISO_FALTA_SESION/HABILITADO = false devuelve 0 filas.
-- ============================================================================
-- SKILLS-BD lote 8 (2026-11-26): PASO n, IF con BEGIN/END, sin ISNULL (IIF/IF equivalentes), avisos por uv_aviso_falta_sesion (antes, la tabla) y TRY/CATCH de lectura que relanza. Mismo resultado.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_pendientes_aviso_falta]
(
    @idCorrelacion UNIQUEIDENTIFIER,
    @tamanoLote    INT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @habilitado NVARCHAR(20) = LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('AVISO_FALTA_SESION', 'HABILITADO') AS NVARCHAR(20))));
    DECLARE @lote INT = IIF(@tamanoLote IS NULL, dbo.ufn_obtener_parametro_int(NULL, 'AVISO_FALTA_SESION', 'LOTE'), @tamanoLote);
    DECLARE @horasAtraso INT = dbo.ufn_obtener_parametro_int(NULL, 'AVISO_FALTA_SESION', 'HORAS_MAXIMAS_ATRASO');
    DECLARE @margenMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'AVISO_CIERRE_MINUTOS') -- E2E P3 decision 3A: parametro propio (antes MARGEN_RETARDO_MINUTOS, que es del margen de registro);
    DECLARE @ahora DATETIME2(7) = SYSUTCDATETIME();
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Sin margen configurado se usa 0
        IF @margenMinutos IS NULL
        BEGIN
            SET @margenMinutos = 0;
        END

        -- PASO 2: Deshabilitado o parametros invalidos: lote 0 (sin filas)
        IF @habilitado IS NULL OR @habilitado <> N'true' OR @lote IS NULL OR @lote < 1 OR @horasAtraso IS NULL OR @horasAtraso < 0
        BEGIN
            SET @lote = 0;
        END

        -- PASO 3: Sesiones cerradas, dentro del atraso maximo y aun sin aviso
        SELECT TOP (@lote)
            idSesion        = se.idSesion,
            idGrupo         = se.idGrupo,
            fechaHoraFinUtc = se.fechaHoraFin
        FROM dbo.uv_sesion_estado se
        WHERE se.estaCancelada = 0
          AND se.procedenciaTemporal IS NOT NULL
          AND se.totalTomas >= 1
          AND se.tieneTomaAbierta = 0
          -- Prefiltro por la fecha de fin (sargable): ventanaCierreUtc = fin + margen, asi que fin <= ahora y fin >= ahora - atraso - margen
          AND se.fechaHoraFin <= @ahora
          AND se.fechaHoraFin >= DATEADD(MINUTE, -(@horasAtraso * 60 + IIF(@margenMinutos < 0, 0, @margenMinutos)), @ahora)
          -- E2E P3 decision 3A: la espera del aviso es AVISO_CIERRE_MINUTOS tras el fin (no la ventana de registro MARGEN_RETARDO_MINUTOS)
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) <= @ahora
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) >= DATEADD(HOUR, -@horasAtraso, @ahora)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_aviso_falta_sesion a WHERE a.sesion = se.idSesion)
        ORDER BY se.fechaHoraFin ASC, se.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_pendientes_aviso_sin_toma.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_pendientes_aviso_sin_toma (NOTOMA-001)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando de sistema (sin usuario, como usp_consultar_sesiones_pendientes_aviso_falta). Resultset:
-- idSesion, idGrupo, fechaHoraFinUtc de las sesiones que el job debe avisar a la coordinacion en esta pasada (orden fechaHoraFin, id).
-- Una sesion esta pendiente cuando: no esta cancelada (una solicitud rechazada ya queda cancelada), tiene procedencia temporal confirmada,
-- no tiene una solicitud en espera de aprobacion, el docente titular del grupo tiene el usuario activo, el grupo tiene al menos un estudiante
-- activo (matricula MATRICULA/ESTADO_INSCRITA con usuario activo), NO tiene ninguna toma (todo registro de asistencia cuelga de una toma), su ventana de registro ya cerro
-- (ventanaCierreUtc <= ahora), no cerro hace mas de AVISO_SESION_SIN_TOMA/HORAS_MAXIMAS_ATRASO horas (evita correos masivos al desplegar o
-- recargar datos) y no tiene fila en AvisoSesionSinToma.
-- Los grupos sin estudiantes activos y los de docente inactivo NO se seleccionan y NO se marcan: si el grupo recibe estudiantes o el docente se
-- reactiva dentro de HORAS_MAXIMAS_ATRASO, la sesion se avisa en una pasada posterior (la exclusion no oculta el problema con una marca).
-- Lote: @tamanoLote o, si es NULL, AVISO_SESION_SIN_TOMA/LOTE. Con AVISO_SESION_SIN_TOMA/HABILITADO = false devuelve 0 filas.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_pendientes_aviso_sin_toma]
(
    @idCorrelacion UNIQUEIDENTIFIER,
    @tamanoLote    INT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @habilitado NVARCHAR(20) = LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('AVISO_SESION_SIN_TOMA', 'HABILITADO') AS NVARCHAR(20))));
    DECLARE @lote INT = IIF(@tamanoLote IS NULL, dbo.ufn_obtener_parametro_int(NULL, 'AVISO_SESION_SIN_TOMA', 'LOTE'), @tamanoLote);
    DECLARE @horasAtraso INT = dbo.ufn_obtener_parametro_int(NULL, 'AVISO_SESION_SIN_TOMA', 'HORAS_MAXIMAS_ATRASO');
    DECLARE @margenMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'AVISO_CIERRE_MINUTOS') -- E2E P3 decision 3A: parametro propio (antes MARGEN_RETARDO_MINUTOS, que es del margen de registro);
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @ahora DATETIME2(7) = SYSUTCDATETIME();
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Margen (0 por defecto) y lote (0 si el aviso esta deshabilitado o los parametros no son validos)
        SET @margenMinutos = IIF(@margenMinutos IS NULL, 0, @margenMinutos);
        IF @habilitado IS NULL OR @habilitado <> N'true' OR @lote IS NULL OR @lote < 1 OR @horasAtraso IS NULL OR @horasAtraso < 0
        BEGIN
            SET @lote = 0;
        END

        -- PASO 2: Sesiones sin tomas cuya ventana cerro dentro del atraso maximo y sin aviso
        SELECT TOP (@lote)
            idSesion        = se.idSesion,
            idGrupo         = se.idGrupo,
            fechaHoraFinUtc = se.fechaHoraFin
        FROM dbo.uv_sesion_estado se
        WHERE se.estaCancelada = 0
          AND se.procedenciaTemporal IS NOT NULL
          AND (se.pendienteAprobacion IS NULL OR se.pendienteAprobacion = 0)
          AND se.totalTomas = 0
          -- Prefiltro por la fecha de fin (sargable): ventanaCierreUtc = fin + margen, asi que fin <= ahora y fin >= ahora - atraso - margen
          AND se.fechaHoraFin <= @ahora
          AND se.fechaHoraFin >= DATEADD(MINUTE, -(@horasAtraso * 60 + IIF(@margenMinutos < 0, 0, @margenMinutos)), @ahora)
          -- E2E P3 decision 3A: la espera del aviso es AVISO_CIERRE_MINUTOS tras el fin (no la ventana de registro MARGEN_RETARDO_MINUTOS)
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) <= @ahora
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) >= DATEADD(HOUR, -@horasAtraso, @ahora)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_aviso_sesion_sin_toma a WHERE a.idSesion = se.idSesion)
          AND EXISTS (SELECT 1 FROM dbo.uv_grupo g
                      INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente AND di.estaActivoUsuario = 1
                      WHERE g.id = se.idGrupo)
          AND EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo eg
                      INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante AND ei.estaActivoUsuario = 1
                      WHERE eg.idGrupo = se.idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva)
        ORDER BY se.fechaHoraFin ASC, se.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 3: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

GO
-- E2E P3 decision 3A: parametro propio del aviso de cierre de toma (mismo valor inicial que el margen: 0); no pisa el valor administrado
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES ('ASISTENCIA', 'AVISO_CIERRE_MINUTOS', N'0', 'INT', N'0')) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
-- E2E P3 (Ola 4 detalle): nombres de los dias con tilde (el codigo no cambia)
UPDATE dbo.Dia SET nombre = N'Mi' + NCHAR(233) + N'rcoles' WHERE codigo = 'MI' AND nombre = 'Miercoles';
UPDATE dbo.Dia SET nombre = N'S' + NCHAR(225) + N'bado' WHERE codigo = 'SA' AND nombre = 'Sabado';
GO
PRINT 'MIGRACION 121 UP: completada';
GO
