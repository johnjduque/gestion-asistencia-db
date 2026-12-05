USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_retirar_estudiante_grupo  (HU051)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con resultset canonico de 4 columnas.
-- El DOCENTE TITULAR (Grupo.docente -> Docente.usuario = ejecutor) retira a un estudiante de su grupo:
--   - la matricula activa (EstudianteGrupo estado A) pasa al estado del parametro MATRICULA/ESTADO_RETIRADA (hoy I, inactivo); no se borra nada;
--   - las asistencias del estudiante se conservan como historial;
--   - el cupo se libera solo (uv_grupo.cuposDisponibles = capacidad - matriculas activas);
--   - el motivo es obligatorio (1..500 caracteres, sin espacios extremos) y queda en dbo.AuditoriaEvento;
--   - se rechaza si el periodo del grupo ya termino (fecha local segun TIEMPO.ZONA_HORARIA_SQLSERVER).
-- Codigos: GEN_002 ejecutor nulo, RET_004 motivo, RET_001 grupo inexistente o no titular (indistinguibles),
-- RET_003 periodo terminado, RET_002 sin matricula activa, RET_005 exito.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): catalogo de estados por uv_estado_estudiante_grupo; docente/periodo por uv_docente_identidad/uv_periodo_academico; el bloqueo UPDLOCK/HOLDLOCK sigue en tabla base. Comportamiento sin cambio.
CREATE OR ALTER PROCEDURE [dbo].[usp_retirar_estudiante_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idEstudiante            UNIQUEIDENTIFIER,
    @motivo                  NVARCHAR(MAX),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstudianteDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idEstudiante, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @motivoNormalizado        NVARCHAR(MAX) = NULLIF(TRIM(@motivo), N'');
    DECLARE @zonaHoraria              NVARCHAR(100) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(100));
    DECLARE @hoyLocal                 DATE;
    DECLARE @grupoBloqueado           UNIQUEIDENTIFIER;
    DECLARE @fechaFinPeriodo          DATE;
    DECLARE @idEstudianteGrupo        UNIQUEIDENTIFIER;
    DECLARE @estadoActivo             UNIQUEIDENTIFIER = (SELECT id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = 'A');
    DECLARE @estadoInactivo           UNIQUEIDENTIFIER = (SELECT id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = UPPER(TRIM(CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(10)))));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @codigoRechazo           VARCHAR(100);

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

    -- REC4 (estilo): variables declaradas en la cabecera; las que dependen de un paso previo se asignan con SET en ese paso.
    DECLARE @estadoTransaccionCatch INT;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        SET @hoyLocal = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATE);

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
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Validar la accion y el motivo (codigo de rechazo)
        IF @estadoResultado = 1 AND (@motivoNormalizado IS NULL OR LEN(@motivoNormalizado) > 500)
        BEGIN
            SET @codigoRechazo = 'RET_004';
        END

        -- PASO 4: Bloquear grupo y matricula (lectura con UPDLOCK/HOLDLOCK en tabla base), retirar y auditar
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SET @conteoTransaccionesInicial = @@TRANCOUNT;
            IF @conteoTransaccionesInicial = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_retirar_estudiante_grupo;
                SET @savepointCreado = 1;
            END

            -- Titularidad: un grupo ajeno es indistinguible de uno inexistente (RET_001). El bloqueo (UPDLOCK/HOLDLOCK)
            -- se toma sobre la tabla base Grupo; docente y periodo se leen por sus vistas.
            SELECT @grupoBloqueado = g.id, @fechaFinPeriodo = pa.fechaFin
            FROM dbo.Grupo g WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_docente_identidad d ON d.id = g.docente
            INNER JOIN dbo.uv_periodo_academico pa ON pa.id = g.periodoAcademico
            WHERE g.id = @idGrupoDefecto AND d.idUsuario = @idUsuarioEjecutorDefecto;

            IF @grupoBloqueado IS NOT NULL
            BEGIN
                SELECT @idEstudianteGrupo = eg.id
                FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
                WHERE eg.grupo = @idGrupoDefecto AND eg.estudiante = @idEstudianteDefecto AND eg.estado = @estadoActivo;
            END

            SET @codigoRechazo =
                CASE
                    WHEN @grupoBloqueado IS NULL THEN 'RET_001'
                    WHEN @fechaFinPeriodo < @hoyLocal THEN 'RET_003'
                    WHEN @idEstudianteGrupo IS NULL THEN 'RET_002'
                END;

            IF @codigoRechazo IS NULL
            BEGIN
                UPDATE dbo.EstudianteGrupo SET estado = @estadoInactivo WHERE id = @idEstudianteGrupo;

                INSERT INTO dbo.AuditoriaEvento (
                    id, occurredAt, actorId, actorType, action,
                    resourceType, resourceId, result, correlationId,
                    httpMethod, path, httpStatus, metadata
                ) VALUES (
                    NEWID(),
                    SYSDATETIMEOFFSET(),
                    CAST(@idUsuarioEjecutorDefecto AS NVARCHAR(120)),
                    'USER',
                    'RETIRO_ESTUDIANTE_GRUPO',
                    'EstudianteGrupo',
                    CAST(@idEstudianteGrupo AS NVARCHAR(120)),
                    'SUCCESS',
                    @idCorrelacionDefecto,
                    'POST',
                    N'/api/v1/docente/grupos/{grupoId}/estudiantes/{estudianteId}/retiro',
                    200,
                    (SELECT idGrupo = CAST(@idGrupoDefecto AS NVARCHAR(36)),
                            idEstudiante = CAST(@idEstudianteDefecto AS NVARCHAR(36)),
                            motivo = @motivoNormalizado
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                );

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'RET_005',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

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
            END
        END

        -- PASO 5: Traducir el codigo de rechazo a su mensaje de catalogo
        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
    END TRY
    BEGIN CATCH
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
            ROLLBACK TRANSACTION sp_retirar_estudiante_grupo;
        END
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
    END CATCH

    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
