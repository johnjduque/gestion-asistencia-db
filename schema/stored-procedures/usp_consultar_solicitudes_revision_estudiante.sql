USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_solicitudes_revision_estudiante  (HU010/HU011, consulta)
--
-- Clasificacion (DB-GP-001C):
--   NON_GOLDEN_PATH_EXTENSION   no forma parte de docs/contracts/DB_BASELINE_CONTRACT.md
--
-- Resultset: READ_QUERY_RESULTSET (filas de datos + totalRegistros), paginado en servidor.
-- Los parametros invalidos se propagan con THROW (como usp_consultar_grupos_paginado).
--
-- Alcance (ownership en persistencia): SOLO solicitudes cuya cadena
-- SolicitudRevisionAsistencia -> Asistencia -> EstudianteGrupo -> Estudiante tiene Estudiante.usuario = ejecutor.
-- Otro estudiante, un docente o un coordinador => 0 filas. Une tablas base; no usa SESSION_CONTEXT ni uv_auth_*.
-- Resultset con las MISMAS columnas y tipos que usp_consultar_solicitudes_revision_docente (R2, LB-004D):
-- idEstudiante/nombreEstudiante son los del propio ejecutor. El soporte vinculado se resuelve con el
-- parametro ARCHIVO.ESTADO_ADJUNTO (sin literales quemados), igual que el detalle HU035/HU036.
--
-- Semantica temporal: fechaSolicitud es DATE de calendario (semantica v1, no es un instante).
-- fechaHoraInicioSesion es el DATETIME2(7) de dbo.Sesion TAL CUAL y procedenciaTemporalSesion indica
-- si es UTC verificable (UTC_V2/UTC_GENERADOR/UTC_OWNER) o INDETERMINADA (NULL, historica): el
-- consumidor decide segun esa procedencia (contrato UTC v2); la DB no afirma UTC cuando no lo sabe.
-- fechaRegistroSoporteUtc es un instante UTC DATETIME2(7) generado con SYSUTCDATETIME().
-- Datos personales minimos: solo el nombre del propio estudiante, sin correo.
--
-- CULM-001 D.2 (CONTRACT §3.2, HU015/TD-060): un reclamo puede tener varios soportes. Las columnas de soporte siguen siendo las del PRIMER
-- soporte adjuntado y se agregan AL FINAL codigoCategoria, nombreCategoria (NULL si el reclamo es anterior a la categoria persistida) y
-- soportesJson: arreglo JSON [{idArchivo, nombreOriginal, tipoContenido, tamanioBytes}] ordenado por adjuncion ('[]' sin soportes).
-- PC (puntos de control, reclamo por toma): AL FINAL idToma, numeroToma y fechaPuntoControlUtc de la toma reclamada (NULL en un
-- reclamo de la sesion completa) y codigoResultadoAprobacion (AN = estuvo presente, EX = ausencia justificada; NULL si no aprobado).
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): DECLARE en la cabecera, PASO n, lecturas por vistas uv_* (antes, las tablas), CASE en lugar de
-- ISNULL: (OUTER APPLY + CASE equivalentes) y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_solicitudes_revision_estudiante]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @codigoEstado       NVARCHAR(5) = NULL,
    @numeroPagina       INT         = 1,
    @tamanoPagina       INT         = 10
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    -- Paginacion protegida (minimo 1, maximo 100)
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 10 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @estadoFiltro NVARCHAR(5) = NULLIF(TRIM(@codigoEstado), '');
    DECLARE @estadoAdjunto VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_ADJUNTO') AS VARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validar usuario ejecutor (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 3: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Pagina de solicitudes del propio estudiante
        SELECT
            idSolicitudRevisionAsistencia = sra.id,
            nombreSolicitud               = sra.nombre,
            fechaSolicitud                = sra.fecha,
            codigoEstado                  = est.codigo,
            nombreEstado                  = est.nombre,
            justificacionSolicitud        = CAST(sra.justificacionSolicitud AS NVARCHAR(MAX)),
            justificacionRespuesta        = CAST(sra.justificacionRespuesta AS NVARCHAR(MAX)),
            idEstudiante                  = estu.id,
            nombreEstudiante              = CAST(CONCAT_WS(N' ',
                                                NULLIF(TRIM(usu.primerNombre), N''),
                                                NULLIF(TRIM(usu.segundoNombre), N''),
                                                NULLIF(TRIM(usu.primerApellido), N''),
                                                NULLIF(TRIM(usu.segundoApellido), N'')) AS NVARCHAR(400)),
            idSesion                      = ses.id,
            numeroSesion                  = ses.numero,
            fechaHoraInicioSesion         = ses.fechaHoraInicio,
            procedenciaTemporalSesion     = ses.procedenciaTemporal,
            idGrupo                       = gru.id,
            codigoGrupo                   = gru.codigo,
            nombreGrupo                   = gru.nombre,
            idAsignatura                  = asg.id,
            codigoAsignatura              = asg.codigo,
            nombreAsignatura              = asg.nombre,
            idArchivoSoporte              = arc.id,
            nombreSoporte                 = arc.nombreOriginal,
            tipoContenidoSoporte          = arc.tipoContenido,
            tamanioSoporteBytes           = arc.tamanioBytes,
            fechaRegistroSoporteUtc       = arc.fechaRegistroUtc,
            totalRegistros                = COUNT(*) OVER(),
            codigoCategoria               = cat.codigo,
            nombreCategoria               = cat.nombre,
            soportesJson                  = CASE WHEN sj.soportes IS NULL THEN N'[]' ELSE sj.soportes END,
            idToma                        = sra.idToma,
            numeroToma                    = pct.numero,
            fechaPuntoControlUtc          = pct.fechaPuntoControlUtc,
            codigoResultadoAprobacion     = rcr.codigo
        FROM dbo.uv_solicitud_revision_asistencia_registro sra
        INNER JOIN dbo.uv_estado est                   ON est.id = sra.idEstado
        INNER JOIN dbo.uv_asistencia_registro asi      ON asi.id = sra.idAsistencia
        INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = asi.idEstudianteGrupo
        INNER JOIN dbo.uv_estudiante_identidad estu    ON estu.id = eg.idEstudiante
        INNER JOIN dbo.uv_usuario usu                  ON usu.id = estu.idUsuario
        INNER JOIN dbo.uv_sesion_registro ses          ON ses.id = asi.idSesion
        INNER JOIN dbo.uv_grupo_registro gru           ON gru.id = ses.idGrupo
        INNER JOIN dbo.uv_asignatura asg               ON asg.id = gru.idAsignatura
        OUTER APPLY (SELECT TOP 1 a.id, a.nombreOriginal, a.tipoContenido, a.tamanioBytes, a.fechaRegistroUtc
                     FROM dbo.uv_archivo_soporte_registro a
                     WHERE a.idSolicitudRevisionAsistencia = sra.id AND a.estado = @estadoAdjunto
                     ORDER BY a.fechaAdjuncionUtc, a.id) arc
        -- Soportes adjuntos en JSON (NULL sin soportes: el resultado devuelve '[]')
        OUTER APPLY (SELECT soportes = (SELECT s.idArchivo AS idArchivo, s.nombreOriginal AS nombreOriginal, s.tipoContenido AS tipoContenido,
                                               s.tamanioBytes AS tamanioBytes
                                        FROM dbo.uv_soporte_reclamo s WHERE s.idSolicitud = sra.id ORDER BY s.orden FOR JSON PATH)) sj
        LEFT  JOIN dbo.uv_categoria_justificacion cat ON cat.id = sra.idCategoriaJustificacion
        LEFT  JOIN dbo.uv_toma_punto_control pct  ON pct.idToma = sra.idToma AND pct.idSesion = asi.idSesion
        LEFT  JOIN dbo.uv_razon_causa rcr         ON rcr.id = sra.idRazonCausaResolucion
        WHERE estu.idUsuario = @idUsuarioDefecto
          AND (@estadoFiltro IS NULL OR est.codigo = @estadoFiltro)
        ORDER BY sra.fecha DESC, sra.nombre ASC, sra.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
