-- ============================================================================
-- MIGRACION UP 93: E2E Medias 2 (H-16 y H-25).
--   H-16: usp_consultar_alertas_estudiante entrega, para una alerta de nivel menor con la matricula ya en perdida (porcentaje vigente >=
--     umbral de perdida de uv_resumen_asistencia_estudiante_grupo), el codigoMensajeUsuario del tipo que crea la revision, de modo que el
--     texto deja de decir "si llegas al 20 %" estando por encima. Mismas columnas, orden y firma; el backend usa el porcentaje vigente.
--   H-25: la matricula retirada (parametro MATRICULA/ESTADO_RETIRADA) se llama "Retirado" en EstadoEstudianteGrupo (antes "Inactivo"),
--     que es lo que muestra el padron del docente. Idempotente (CREATE OR ALTER y UPDATE condicionado).
--   Cada bloque de objeto es copia literal del archivo de schema/. Down: 93_e2e_medias2_alertas_padron_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 93 UP: alertas de perdida y nombre de la matricula retirada (H-16, H-25)';
GO
-- >>> schema/stored-procedures/usp_consultar_alertas_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_alertas_estudiante (CULM-001 C.1, HU026C/HU013; CONTRACT §2.5.3, SUPUESTO-C-13, N-3)
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla). RBAC ESTUDIANTE: solo sus alertas (todas sus matriculas,
-- tambien CI). @idGrupo sin matricula propia -> SEC_002. @soloVigentes = 1 -> alertas vigentes de matriculas activas (contador del
-- menu); @soloNoLeidas -> fechaLecturaUtc IS NULL. Columnas de uv_alerta_inasistencia sin ids de usuario ni de docente, mas
-- porcentajeActual, umbralPerdidaActual y totalRegistros. Nunca columnas de la revision. Orden estaLeida ASC, fechaCruceUtc DESC.
-- ============================================================================
-- E2E H-16 (2026-12-03, migracion 93): codigoMensajeUsuario sigue la regla anterior (mismas columnas y orden).
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, matricula del estudiante por
-- uv_estudiante_grupo_registro/uv_estudiante_identidad (antes, las tablas) y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_alertas_estudiante]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20,
    @soloNoLeidas      BIT = 0,
    @soloVigentes      BIT = 0,
    @idGrupo           UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: Validar perfil ESTUDIANTE del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ESTUDIANTE', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: Grupo del propio estudiante (SEC_002)
        IF @estadoResultado = 1 AND @idGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_estudiante_identidad e ON e.id = eg.idEstudiante WHERE eg.idGrupo = @idGrupo AND e.idUsuario = @idUsuarioDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SEC_002', @p_param1 = 'Grupo del estudiante',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 6: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: Consulta paginada de las alertas del estudiante
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            id = a.id, idEstudianteGrupo = a.idEstudianteGrupo, idEstudiante = a.idEstudiante, nombreCompletoEstudiante = a.nombreCompletoEstudiante,
            idGrupo = a.idGrupo, codigoGrupo = a.codigoGrupo, nombreGrupo = a.nombreGrupo, idAsignatura = a.idAsignatura, nombreAsignatura = a.nombreAsignatura,
            idPeriodoAcademico = a.idPeriodoAcademico, codigoEstadoMatricula = a.codigoEstadoMatricula,
            idTipo = a.idTipo, codigoTipo = a.codigoTipo, nombreTipo = a.nombreTipo, nivel = a.nivel,
            -- E2E H-16 (migracion 93): una alerta de nivel menor con la matricula YA en perdida (porcentaje vigente >= umbral de perdida de la
            -- misma vista) lleva el codigo de mensaje del tipo que crea la revision, para no decir "si llegas al 20 %" estando por encima.
            codigoMensajeUsuario = IIF(tp.nivel IS NOT NULL AND a.nivel < tp.nivel AND r.porcentajeInasistencia >= r.umbralPerdida, tp.codigoMensajeUsuario, a.codigoMensajeUsuario),
            idEstado = a.idEstado, codigoEstado = a.codigoEstado, estaVigente = a.estaVigente,
            porcentajeCruce = a.porcentajeCruce, umbralCruce = a.umbralCruce, horasFaltaCruce = a.horasFaltaCruce, horasDictadasCruce = a.horasDictadasCruce,
            fechaCruceUtc = a.fechaCruceUtc, porcentajeUltimaEvaluacion = a.porcentajeUltimaEvaluacion, fechaUltimaEvaluacionUtc = a.fechaUltimaEvaluacionUtc,
            fechaLecturaUtc = a.fechaLecturaUtc, estaLeida = a.estaLeida,
            porcentajeActual = r.porcentajeInasistencia,
            umbralPerdidaActual = r.umbralPerdida,
            totalRegistros = COUNT(1) OVER(),
            -- CIERRE-W3I: nivel de permanencia vigente (REGULAR/RIESGO/PERDIDA) con la unica regla y los umbrales del catalogo
            codigoPermanenciaActual = r.codigoPermanencia
        FROM dbo.uv_alerta_inasistencia a
        LEFT JOIN dbo.uv_resumen_asistencia_estudiante_grupo r ON r.idEstudianteGrupo = a.idEstudianteGrupo
        OUTER APPLY (SELECT TOP 1 t.nivel, t.codigoMensajeUsuario FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1 ORDER BY t.nivel) tp
        WHERE a.idUsuarioEstudiante = @idUsuarioDefecto
          AND (@idGrupo IS NULL OR a.idGrupo = @idGrupo)
          AND (@soloNoLeidas IS NULL OR @soloNoLeidas = 0 OR a.fechaLecturaUtc IS NULL)
          AND (@soloVigentes IS NULL OR @soloVigentes = 0 OR (a.estaVigente = 1 AND a.codigoEstadoMatricula = @codigoInscrita))
        ORDER BY a.estaLeida ASC, a.fechaCruceUtc DESC, a.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> EstadoEstudianteGrupo: nombre de la matricula retirada
UPDATE dbo.EstadoEstudianteGrupo
SET nombre = N'Retirado'
WHERE codigo = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50))
  AND nombre <> N'Retirado';
GO
