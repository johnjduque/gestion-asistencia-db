-- ============================================================================
-- MIGRACION UP 123: E2E P3: indicadores de facultades (F5), destinatarios del aviso de festivos (F-09) y metricas coherentes del decano (N9)
--   * usp_consultar_indicadores_facultades (nuevo): total, activas, inactivas y con decano en una fila.
--   * usp_consultar_destinatarios_festivos_aplicados (nuevo): estudiantes y docentes de las sesiones que cancelo una recarga de festivos.
--   * EXECUTE para rol_asistencias_runtime sobre ambos.
--   * usp_consultar_kpis_decano liga personas, sesiones, faltas y cancelados a la facultad por los programas del GRUPO (como el aforo), no por
--     EstudiantePrograma.
--   Los bloques de objetos son copia literal de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente. Requiere la 122 aplicada.
--   Down: 123_e2e_p3_facultades_decano_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 123 UP: E2E P3: indicadores de facultades (F5), destinatarios del aviso de festivos (F-09) y metricas coherentes del decano (N9)';
GO
-- >>> schema/stored-procedures/usp_consultar_indicadores_facultades.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_indicadores_facultades (E2E P3 Ola 1 F5, 2026-12-10)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET de UNA fila (sin paginacion).
-- Admin -> Facultades: los cuatro indicadores de la cabecera (total, activas, inactivas y con decano titular) calculados en la BD sobre
-- uv_facultad; antes la pantalla pedia /admin/facultades completo (con los totales de programas y estudiantes de cada facultad, 8 a 9 s con
-- cientos de facultades) solo para contarlas. Sin los totales por fila, la consulta no recorre programas ni matriculas.
-- Validacion compartida (correlacion, ejecutor, RBAC AD) en usp_validar_consulta_paginada_sin_contexto_interno con pagina 1 y tamano 1;
-- THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_indicadores_facultades]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @numeroPaginaFijo        INT = 1;
    DECLARE @tamanoPaginaFijo        INT = 1;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPaginaFijo, @tamanoPagina = @tamanoPaginaFijo,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: indicadores en una fila (sumas condicionales sobre la vista de facultades)
        SELECT  total     = COUNT(*),
                activas   = COUNT(CASE WHEN CAST(f.estaActivaFacultad AS BIT) = 1 THEN 1 END),
                inactivas = COUNT(CASE WHEN CAST(f.estaActivaFacultad AS BIT) = 0 THEN 1 END),
                conDecano = COUNT(CASE WHEN f.idDecano IS NOT NULL THEN 1 END)
        FROM    dbo.uv_facultad f;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_destinatarios_festivos_aplicados.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_destinatarios_festivos_aplicados (E2E P3 Ola 4 F-09, 2026-12-10) — READ_QUERY_RESULTSET sin paginacion.
-- Destinatarios del aviso de las sesiones que una recarga de festivos (usp_aplicar_festivos_periodo) acaba de cancelar: una fila por
-- (persona, sesion cancelada por un dia festivo en ESA llamada). La llamada se identifica por su correlacion (SesionCancelacion.idCorrelacion
-- la guarda la aplicacion), asi que la consulta usa el mismo @idCorrelacion que la recarga. Estudiantes: matriculas activas
-- (MATRICULA/ESTADO_INSCRITA) del grupo de cada sesion; docentes: el titular del grupo. Solo grupos de periodos de la institucion del
-- ADMINISTRADOR ejecutor (usp_resolver_institucion_gestor_periodo_interno). Las fallas se propagan con THROW 51000. El correo es de uso
-- interno del NotificacionPort (no se expone por HTTP).
-- Columnas: rolDestinatario ('ESTUDIANTE' | 'DOCENTE'), idUsuario, nombreCompleto, correo, idSesion, idGrupo, nombreAsignatura,
-- nombreGrupo ('G01 de <asignatura>'), nombreDocente, fechaHoraInicio, fechaHoraFin (UTC), motivoCancelacion (con el prefijo).
-- Orden: rol, nombre, inicio.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_destinatarios_festivos_aplicados]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto  UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoMatriculaActiva NVARCHAR(10)     = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @idInstitucion         UNIQUEIDENTIFIER;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 3: Institucion del administrador ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_resolver_institucion_gestor_periodo_interno
                @idUsuario = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto,
                @idInstitucion = @idInstitucion OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Rechazo: THROW 51000 con el mensaje tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 5: Estudiantes activos y docentes de las sesiones canceladas por festivo en esta llamada
        WITH cancelaciones AS (
            SELECT  sc.idSesion AS idSesion, s.idGrupo AS idGrupo, s.fechaHoraInicio, s.fechaHoraFin, sc.motivo
            FROM    dbo.uv_sesion_cancelacion sc
            INNER JOIN dbo.uv_sesion s ON s.id = sc.idSesion
            INNER JOIN dbo.uv_grupo gr ON gr.id = s.idGrupo
            INNER JOIN dbo.uv_periodo_academico pa ON pa.id = gr.idPeriodoAcademico
            WHERE   sc.idCorrelacion = @idCorrelacionDefecto AND sc.idDiaFestivo IS NOT NULL AND pa.idInstitucion = @idInstitucion
        )
        SELECT  rolDestinatario  = CAST(x.rolDestinatario AS VARCHAR(12)),
                idUsuario        = x.idUsuario,
                nombreCompleto   = CAST(x.nombreCompleto AS NVARCHAR(400)),
                correo           = x.correo,
                idSesion         = x.idSesion,
                idGrupo          = x.idGrupo,
                nombreAsignatura = x.nombreAsignatura,
                nombreGrupo      = CAST(CONCAT(N'G', FORMAT(x.codigoGrupo, '00'), N' de ', x.nombreAsignatura) AS NVARCHAR(300)),
                nombreDocente    = CAST(x.nombreDocente AS NVARCHAR(400)),
                fechaHoraInicio  = x.fechaHoraInicio,
                fechaHoraFin     = x.fechaHoraFin,
                motivoCancelacion = x.motivo
        FROM (
            SELECT  rolDestinatario = 'ESTUDIANTE', ei.idUsuario, ei.nombreCompleto, u.correo, c.idSesion, c.idGrupo,
                    g.nombreAsignatura, g.codigo AS codigoGrupo, dg.nombreCompleto AS nombreDocente, c.fechaHoraInicio, c.fechaHoraFin, c.motivo
            FROM    cancelaciones c
            INNER JOIN dbo.uv_grupo g ON g.id = c.idGrupo
            INNER JOIN dbo.uv_docente_identidad dg ON dg.id = g.idDocente
            INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = c.idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva
            INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
            INNER JOIN dbo.uv_usuario u ON u.id = ei.idUsuario
            UNION ALL
            SELECT  'DOCENTE', di.idUsuario, di.nombreCompleto, u.correo, c.idSesion, c.idGrupo,
                    g.nombreAsignatura, g.codigo, di.nombreCompleto, c.fechaHoraInicio, c.fechaHoraFin, c.motivo
            FROM    cancelaciones c
            INNER JOIN dbo.uv_grupo g ON g.id = c.idGrupo
            INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
            INNER JOIN dbo.uv_usuario u ON u.id = di.idUsuario
        ) x
        ORDER BY x.rolDestinatario, x.nombreCompleto, x.fechaHoraInicio, x.idSesion;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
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
-- E2E P3 N9: las personas, sesiones y faltas se ligan a la facultad por los programas del GRUPO (como el aforo), no por EstudiantePrograma: una matricula
-- activa de un estudiante sin vinculo al programa contaba en el aforo (3/30) pero no en 'estudiantes con matricula activa' (0).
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
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: las seis sumas en UNA sentencia llevan al optimizador a un plan de ~120 s con 6.3 mil matriculas (la vista recalcula las horas por fila);
            -- cada grupo por separado tarda ~0.1 s. Se parten en dos sentencias con el mismo filtro y el mismo resultado.
            SELECT  @sesiones = ISNULL(SUM(r.sesionesEjecutadas), 0),
                    @faltas = ISNULL(SUM(r.faltasSinJustaCausa), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = ISNULL(SUM(r.tomasDictadas), 0),
                    @horasDictadas = ISNULL(SUM(r.horasDictadas), 0),
                    @horasFalta = ISNULL(SUM(r.horasFalta), 0),
                    @horasPeriodo = ISNULL(SUM(r.horasPeriodo), 0)
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @grupos = COUNT(*),
                    @cupo = ISNULL(SUM(g.capacidadMaximaPermitida), 0),
                    @matriculados = ISNULL(SUM(g.estudiantesActivos), 0)
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad) AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1;

            -- E2E H-17: personas (no matriculas) con alguna matricula cancelada por inasistencia en el periodo, de los programas de la facultad
            SELECT  @cancelados = COUNT(DISTINCT eg.idEstudiante)
            FROM    dbo.uv_estudiante_grupo eg
            INNER JOIN dbo.uv_grupo g ON g.id = eg.idGrupo
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad)
              AND   g.idPeriodoAcademico = @idPeriodo AND eg.codigoEstadoEstudiante = @codigoCancelada;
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
-- >>> schema/security/rol_asistencias_runtime_e2e_p3.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E P3 (2026-12-10): indicadores de facultades y destinatarios del aviso de festivos del administrador.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_indicadores_facultades', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_indicadores_facultades] TO [rol_asistencias_runtime];
GO

IF OBJECT_ID(N'dbo.usp_consultar_destinatarios_festivos_aplicados', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_destinatarios_festivos_aplicados] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 123 UP: completada';
GO
