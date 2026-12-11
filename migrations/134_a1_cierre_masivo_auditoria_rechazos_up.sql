-- ============================================================================
-- MIGRACION UP 134: Auditoria de los intentos rechazados del cierre masivo de periodo (A1)
--   usp_ejecutar_cierre_masivo_periodo audita tambien los intentos rechazados (action CIERRE_MASIVO_PERIODO, result FAILURE). Down: 134_a1_cierre_masivo_auditoria_rechazos_down.sql. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 134 UP: Auditoria de los intentos rechazados del cierre masivo de periodo (A1)';
GO
-- >>> schema/stored-procedures/usp_ejecutar_cierre_masivo_periodo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_ejecutar_cierre_masivo_periodo (HU174; CULM-001 C.1, CONTRACT §2.6, SUPUESTO-C-10, DEC-041 C-10, DEC-043, N-1, N-4)
--
-- Cierre masivo del periodo. Ya NO escribe CI por conteo de faltas: CI solo nace de una revision de cancelacion aprobada.
--   Motor activo (ALERTA_INASISTENCIA/HABILITADA = true y los dos umbrales validos): el SP NO ejecuta el motor (lo hace antes el
--   caso de uso del backend, N-1) y, dentro de su transaccion y con bloqueos, se bloquea con RCN_012 si hay revisiones que esperan
--   al docente o al resolutor, o perdidas por horas sin revision, de matriculas activas del periodo; sin crear revisiones.
--   Si no (o con el motor apagado / umbrales invalidos, que no bloquean y quedan auditados): matriculas A -> F (parametro
--   MATRICULA/ESTADO_FINALIZADA), contadores de Grupo (cantidadEstudiantesCancelaronAutomaticamente = matriculas en CI al cierre,
--   SUPUESTO-C-20) y AuditoriaEvento CIERRE_MASIVO_PERIODO con motorHabilitado, umbralesValidos, perdidasSinRevision y
--   revisionesPendientes. Devuelve SIEMPRE una sola fila (tupla canonica), tambien con INSERT ... EXEC.
-- FIX-CIERRE-001: el periodo se resuelve solo por @codigoPeriodo (nombre o codigo). Sin codigo -> GEN_002; codigo que no existe -> PER_001;
-- en ambos casos no se cierra nada (antes se cerraba el periodo mas reciente).
-- FIX-CIERRE-002: solo se cierra un periodo que ya termino (uv_periodo_academico.estado = CERRADO: fecha local institucional
-- estrictamente posterior a fechaFin; el dia de fechaFin aun cuenta como vigente). Un periodo vigente o en planeacion responde PER_007 con su
-- fecha de fin, antes de abrir la transaccion y sin cerrar ni auditar nada. El cierre sigue siendo manual (administrador).
-- VAL-pendientes-john PRU-15 (decision del responsable 2026-11-18): un cierre exitoso marca PeriodoAcademico.fechaCierreUtc (periodo
-- CERRADO: sus sesiones ya no admiten tomas, lotes ni reclamos, PER_008). Un segundo cierre del mismo periodo ya no es idempotente:
-- responde PER_009 con la fecha local del primer cierre, sin escribir ni auditar. Se comprueba dentro de la transaccion,
-- con la fila de PeriodoAcademico bloqueada (UPDLOCK, HOLDLOCK, primer bloqueo), para que dos cierres concurrentes no cierren dos
-- veces. Un cierre bloqueado por RCN_012 no marca el periodo.
-- Bloqueos (orden de §2.0): RevisionCancelacion -> EstudianteGrupo (UPDLOCK, HOLDLOCK) -> lectura de uv_resumen_* sin pistas ->
-- Grupo. Transaccion propia o savepoint si hay una externa.
-- ============================================================================
-- A1 (migracion 134): los intentos rechazados tambien se auditan (PASO 6B, result FAILURE).
-- SKILLS-BD lote 9 (2026-11-26): lecturas sin bloqueo por vistas (las de UPDLOCK y los UPDATE siguen en las tablas), PASO numerados
-- y BEGIN/END en todos los IF.
CREATE OR ALTER PROCEDURE [dbo].[usp_ejecutar_cierre_masivo_periodo]
(
    @codigoPeriodo          NVARCHAR(50),
    @idActor                NVARCHAR(100),
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoPeriodoDefecto     NVARCHAR(50)     = TRIM(@codigoPeriodo);
    DECLARE @idActorDefecto           NVARCHAR(100)    = TRIM(@idActor);

    DECLARE @idPeriodoTarget               UNIQUEIDENTIFIER;
    DECLARE @estadoPeriodo                 VARCHAR(20);
    DECLARE @estadoPeriodoTerminado        VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20)); -- mismo valor que calcula uv_periodo_academico para un periodo ya terminado
    DECLARE @fechaFinPeriodo               DATE;
    DECLARE @fechaCierrePeriodoUtc         DATETIME2(7);
    DECLARE @zonaHorariaParametro          NVARCHAR(128)    = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
    DECLARE @zonaHoraria                   NVARCHAR(128)    = CASE WHEN @zonaHorariaParametro IS NULL OR @zonaHorariaParametro = N'' THEN N'SA Pacific Standard Time' ELSE @zonaHorariaParametro END;
    DECLARE @idEstadoActivo                UNIQUEIDENTIFIER;
    DECLARE @idEstadoFinalizado            UNIQUEIDENTIFIER;
    DECLARE @idEstadoCanceladoInasistencia UNIQUEIDENTIFIER;
    DECLARE @codigoActiva                  NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoFinalizada              NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10));
    DECLARE @codigoCancelada               NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @motorHabilitado               BIT = CASE WHEN LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('ALERTA_INASISTENCIA', 'HABILITADA') AS NVARCHAR(20)))) = N'true' THEN 1 ELSE 0 END;
    DECLARE @umbralesValidos               BIT = 1;
    DECLARE @umbralPerdida                 DECIMAL(5,2);
    DECLARE @motorActivo                   BIT = 0;
    DECLARE @totalEstudiantes              INT = 0;
    DECLARE @totalFinalizados              INT = 0;
    DECLARE @totalCancelados               INT = 0;
    DECLARE @totalMaterias                 INT = 0;
    DECLARE @revisionesPendientes          INT = 0;
    DECLARE @perdidasSinRevision           INT = 0;
    DECLARE @transaccionPropia             BIT = 0;
    DECLARE @savepointCreado               BIT = 0;
    DECLARE @estadoTransaccionCatch        INT;
    DECLARE @bloqueado                     BIT = 0;
    DECLARE @falloInesperado               BIT = 0;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500), @p3 NVARCHAR(500);
    DECLARE @mensajeDescartado NVARCHAR(4000);

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    -- REC3 (auditoria BD 2026-10-28): cualquier error o cancelacion del cliente revierte la transaccion completa.
    SET XACT_ABORT ON;
    BEGIN TRY
        -- Auditoria P2 (I-3): sin PERIODO/ESTADO_* la vista no distingue estados; se rechaza (falla cerrado) en vez de dejar pasar la operacion.
        IF @estadoPeriodoTerminado = ''
        BEGIN
            THROW 52801, 'DBCODE=CAT_009|PERIODO_ESTADOS_NO_CONFIGURADOS: faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO.', 1;
        END

        -- PASO 1: Validacion de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validar parametros obligatorios (idUsuarioEjecutor)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Validar perfil ADMINISTRADOR del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Buscar el periodo academico objetivo en uv_periodo_academico
        -- FIX-CIERRE-001: el periodo se resuelve SOLO por el codigo indicado (nombre o codigo numerico). Sin codigo (nulo o vacio) o con un
        -- codigo que no coincide con ningun periodo NO se cierra nada: antes caia al periodo mas reciente y lo cerraba (accion destructiva).
        IF @estadoResultado = 1
        BEGIN
            IF @codigoPeriodoDefecto IS NULL OR @codigoPeriodoDefecto = ''
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_002',
                    @p_param1 = 'codigoPeriodo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idPeriodoTarget = id, @estadoPeriodo = estado, @fechaFinPeriodo = fechaFin
                FROM [dbo].[uv_periodo_academico]
                WHERE nombre = @codigoPeriodoDefecto
                   OR CAST(codigo AS NVARCHAR(50)) = @codigoPeriodoDefecto
                ORDER BY anio DESC;

                IF @idPeriodoTarget IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'PER_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo indicado: ', @codigoPeriodoDefecto, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
                ELSE IF @estadoPeriodo IS NULL OR @estadoPeriodo <> @estadoPeriodoTerminado
                BEGIN
                    -- FIX-CIERRE-002: el periodo aun no termino (vigente o en planeacion): no se cierra ni se audita nada
                    SELECT @p1 = CONVERT(NVARCHAR(10), @fechaFinPeriodo, 103);
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'PER_007',
                        @p_param1 = @p1,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo: ', CONVERT(NVARCHAR(50), @idPeriodoTarget), ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END
        END

        -- PASO 5: Ejecucion transaccional del cierre masivo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idEstadoActivo = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoActiva ORDER BY id ASC;
            SELECT TOP 1 @idEstadoFinalizado = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoFinalizada ORDER BY id ASC;
            SELECT TOP 1 @idEstadoCanceladoInasistencia = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoCancelada ORDER BY id ASC;

            -- Umbrales: el motor solo bloquea con los dos validos (O-3)
            IF EXISTS (SELECT 1 FROM dbo.uv_tipo_alerta_inasistencia t WHERE dbo.ufn_umbral_alerta_inasistencia(t.id) IS NULL)
            BEGIN
                SET @umbralesValidos = 0;
            END
            SELECT TOP 1 @umbralPerdida = dbo.ufn_umbral_alerta_inasistencia(t.id) FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1;
            SET @motorActivo = CASE WHEN @motorHabilitado = 1 AND @umbralesValidos = 1 AND @umbralPerdida IS NOT NULL THEN 1 ELSE 0 END;

            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_cierre_masivo;
                SET @savepointCreado = 1;
            END

            -- (0) PRU-15: la fila del periodo es el primer bloqueo; un periodo ya cerrado (otro cierre lo cerro antes o en paralelo)
            --     responde PER_009 sin escribir.
            SELECT @fechaCierrePeriodoUtc = pa.fechaCierreUtc
            FROM dbo.PeriodoAcademico pa WITH (UPDLOCK, HOLDLOCK)
            WHERE pa.id = @idPeriodoTarget;

            -- (1) RevisionCancelacion y (2) EstudianteGrupo del periodo, en el orden de bloqueos de §2.0 (N-4)
            SELECT @revisionesPendientes = COUNT(1)
            FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = r.estudianteGrupo
            INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo AND g.idPeriodoAcademico = @idPeriodoTarget
            INNER JOIN dbo.uv_estado_revision_cancelacion es ON es.id = r.estado AND (es.requiereAccionDocente = 1 OR es.requiereAccionResolutor = 1)
            WHERE eg.idEstado = @idEstadoActivo;

            SELECT @totalEstudiantes = COUNT(eg.id)
            FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_grupo_registro g ON eg.grupo = g.id
            WHERE g.idPeriodoAcademico = @idPeriodoTarget;

            -- (3) Perdidas por horas sin revision (lectura sin pistas: bloqueos compartidos que no se retienen)
            IF @umbralPerdida IS NOT NULL
            BEGIN
                SELECT @perdidasSinRevision = COUNT(1)
                FROM dbo.uv_resumen_asistencia_estudiante_grupo rs
                WHERE rs.idPeriodoAcademico = @idPeriodoTarget AND rs.codigoEstadoEstudiante = @codigoActiva
                  AND rs.porcentajeInasistencia >= @umbralPerdida
                  AND NOT EXISTS (SELECT 1 FROM dbo.uv_revision_cancelacion_registro r WHERE r.idEstudianteGrupo = rs.idEstudianteGrupo);
            END

            IF @fechaCierrePeriodoUtc IS NOT NULL
            BEGIN
                SET @bloqueado = 1;
                SET @p1 = CONVERT(NVARCHAR(10), CAST((@fechaCierrePeriodoUtc AT TIME ZONE 'UTC') AT TIME ZONE @zonaHoraria AS DATE), 103);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PER_009', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo: ', CONVERT(NVARCHAR(50), @idPeriodoTarget), ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
                -- Sin escrituras: se libera con COMMIT (mismo motivo que RCN_012, C-DB-47).
                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END
            END
            ELSE IF @motorActivo = 1 AND (@revisionesPendientes + @perdidasSinRevision) > 0
            BEGIN
                SET @bloqueado = 1;
                SELECT @p1 = CONVERT(NVARCHAR(20), @revisionesPendientes + @perdidasSinRevision);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_012', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeDescartado OUTPUT;
                SELECT @p1 = CONVERT(NVARCHAR(50), @idPeriodoTarget), @p2 = CONVERT(NVARCHAR(20), @revisionesPendientes), @p3 = CONVERT(NVARCHAR(20), @perdidasSinRevision);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_012', @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                    @mensajeUsuarioResultado = @mensajeDescartado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
                -- No se escribio nada (solo bloqueos y lecturas): se libera con COMMIT y no con ROLLBACK, porque este SP debe poder
                -- ejecutarse dentro de INSERT ... EXEC (C-DB-47) y SQL Server prohibe ROLLBACK en ese contexto.
                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END
            END
            ELSE
            BEGIN
                -- (4) A -> F (incluye MANTENIDA/RECHAZADA y, con el motor apagado, cualquier perdida)
                UPDATE eg
                SET eg.estado = @idEstadoFinalizado
                FROM dbo.EstudianteGrupo eg
                INNER JOIN dbo.uv_grupo_registro g ON eg.grupo = g.id
                WHERE g.idPeriodoAcademico = @idPeriodoTarget
                  AND eg.estado = @idEstadoActivo;
                SET @totalFinalizados = @@ROWCOUNT;

                -- Contadores de Grupo ("cancelaron automaticamente" = matriculas en CI al cierre, SUPUESTO-C-20)
                UPDATE g
                SET
                    cantidadEstudiantesFinalizaron = (
                        SELECT COUNT(1) FROM dbo.uv_estudiante_grupo_registro eg
                        WHERE eg.idGrupo = g.id AND eg.idEstado = @idEstadoFinalizado
                    ),
                    cantidadEstudiantesCancelaronAutomaticamente = (
                        SELECT COUNT(1) FROM dbo.uv_estudiante_grupo_registro eg
                        WHERE eg.idGrupo = g.id AND eg.idEstado = @idEstadoCanceladoInasistencia
                    )
                FROM dbo.Grupo g
                WHERE g.periodoAcademico = @idPeriodoTarget;

                SELECT @totalCancelados = COUNT(1)
                FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo
                WHERE g.idPeriodoAcademico = @idPeriodoTarget AND eg.idEstado = @idEstadoCanceladoInasistencia;

                -- Materias consolidadas del acta (H-08): asignaturas distintas con al menos una matricula cerrada (F o CI) en el periodo
                SELECT @totalMaterias = COUNT(DISTINCT g.asignatura)
                FROM dbo.EstudianteGrupo eg INNER JOIN dbo.Grupo g ON g.id = eg.grupo
                WHERE g.periodoAcademico = @idPeriodoTarget AND eg.estado IN (@idEstadoFinalizado, @idEstadoCanceladoInasistencia);

                -- (4b) PRU-15: el periodo queda CERRADO (rechaza tomas, lotes y reclamos de sus sesiones y un segundo cierre)
                UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = SYSUTCDATETIME() WHERE id = @idPeriodoTarget;

                -- (5) Auditoría de evento
                INSERT INTO dbo.AuditoriaEvento (
                    id, occurredAt, actorId, actorType, action,
                    resourceType, resourceId, result, correlationId,
                    httpMethod, path, httpStatus, metadata
                ) VALUES (
                    NEWID(),
                    SYSDATETIMEOFFSET(),
                    CASE WHEN @idActorDefecto IS NOT NULL AND @idActorDefecto <> '' THEN @idActorDefecto ELSE 'ADMIN_SISTEMA' END,
                    CASE WHEN @idActorDefecto IS NOT NULL AND @idActorDefecto <> '' THEN 'USER' ELSE 'SYSTEM' END,
                    'CIERRE_MASIVO_PERIODO',
                    'PeriodoAcademico',
                    CAST(@idPeriodoTarget AS NVARCHAR(50)),
                    'SUCCESS',
                    @idCorrelacionDefecto,
                    'POST',
                    '/api/v1/admin/cierre-masivo',
                    200,
                    (SELECT procesados = @totalEstudiantes, finalizados = @totalFinalizados, canceladosPorInasistencia = @totalCancelados, materiasAfectadas = @totalMaterias,
                            motorHabilitado = @motorHabilitado, umbralesValidos = @umbralesValidos,
                            perdidasSinRevision = @perdidasSinRevision, revisionesPendientes = @revisionesPendientes
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                );

                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    ELSE IF XACT_STATE() = -1
                    BEGIN
                        ROLLBACK TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'CierreMasivoPeriodo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: Manejo de errores
        SET @estadoTransaccionCatch = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION sp_cierre_masivo;
        END

        -- Con una transaccion externa condenada (XACT_STATE = -1) solo el llamador puede revertirla
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        SET @falloInesperado = 1;
    END CATCH

    -- PASO 6B (A1, migracion 134): un intento rechazado (validacion, periodo vigente o ya cerrado, revisiones pendientes o error) tambien se audita,
    -- con result FAILURE (solo el cierre ejecutado quedaba auditado). El historial de cierres y el correo solo cuentan los SUCCESS. Se escribe
    -- fuera de la transaccion propia (ya liberada); con una transaccion externa condenada no se puede escribir y se omite.
    IF @estadoResultado = 0 AND @idUsuarioEjecutor IS NOT NULL AND (@transaccionPropia = 0 OR @falloInesperado = 1) AND XACT_STATE() <> -1
    BEGIN
        INSERT INTO dbo.AuditoriaEvento (
            id, occurredAt, actorId, actorType, action,
            resourceType, resourceId, result, correlationId,
            httpMethod, path, httpStatus, metadata
        ) VALUES (
            NEWID(),
            SYSDATETIMEOFFSET(),
            CASE WHEN @idActorDefecto IS NOT NULL AND @idActorDefecto <> '' THEN @idActorDefecto ELSE CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto) END,
            'USER',
            'CIERRE_MASIVO_PERIODO',
            'PeriodoAcademico',
            CAST(@idPeriodoTarget AS NVARCHAR(50)),
            'FAILURE',
            @idCorrelacionDefecto,
            'POST',
            '/api/v1/admin/cierre-masivo',
            CASE WHEN @falloInesperado = 1 THEN 500 ELSE 409 END,
            (SELECT codigoPeriodo = @codigoPeriodoDefecto, motivo = LEFT(@mensajeTecnicoResultado, 1000),
                    motorHabilitado = @motorHabilitado, perdidasSinRevision = @perdidasSinRevision, revisionesPendientes = @revisionesPendientes
             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
        );
    END

    -- PASO 7: Retorno unificado de resultados (una sola fila, N-1)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
GO
PRINT 'MIGRACION 134 UP: completada';
GO
