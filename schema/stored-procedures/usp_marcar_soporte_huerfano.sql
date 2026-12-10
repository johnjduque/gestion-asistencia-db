USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_soporte_huerfano (DEUDA-001 P1, TD-CULM001-D-04)
--
-- Marca como huerfano (ARCHIVO/ESTADO_HUERFANO) un soporte en borrador (ARCHIVO/ESTADO_BORRADOR) cuyo plazo vencio. Lo llama la tarea
-- programada del servidor DESPUES de borrar el objeto en el almacenamiento (si el borrado falla, no se llama y se reintenta).
-- Con UPDLOCK, HOLDLOCK revalida que siga vencido (sin solicitud y fechaRegistroUtc <= referencia - ARCHIVO/DIAS_DEPURACION_BORRADOR dias;
-- referencia = @fechaReferenciaUtc o, si es NULL, SYSUTCDATETIME()) y actualiza estado y fechaCambioEstadoUtc.
-- Idempotente: si ya esta huerfano, exito sin cambios. Inexistente: ARC_001. Adjuntado o aun no vencido: ARC_007, sin cambios.
-- Comando de sistema (sin ejecutor, como usp_consultar_soportes_borrador_vencidos). Resultset: MUTATION_COMMAND_RESULTSET (4 columnas).
-- Ownership transaccional: transaccion propia o SAVE TRANSACTION si el llamador ya tiene una; un rechazo no escribio nada.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_soporte_huerfano]
(
    @idArchivoSoporte    UNIQUEIDENTIFIER,
    @idCorrelacion       UNIQUEIDENTIFIER,
    @fechaReferenciaUtc  DATETIME2(7) = NULL
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idArchivoDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idArchivoSoporte, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoBorrador          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_BORRADOR') AS VARCHAR(10));
    DECLARE @estadoHuerfano          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_HUERFANO') AS VARCHAR(10));
    DECLARE @diasDepuracion          INT = TRY_CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'DIAS_DEPURACION_BORRADOR') AS INT);
    DECLARE @referenciaUtc           DATETIME2(7) = CASE WHEN @fechaReferenciaUtc IS NULL THEN SYSUTCDATETIME() ELSE @fechaReferenciaUtc END;
    DECLARE @estadoActual            VARCHAR(10);
    DECLARE @fechaRegistroUtc        DATETIME2(7);
    DECLARE @idSolicitud             UNIQUEIDENTIFIER;
    DECLARE @existe                  BIT = 0;
    DECLARE @conteoTransaccionesInicial INT;
    DECLARE @transaccionPropia       BIT = 0;
    DECLARE @savepointCreado         BIT = 0;
    DECLARE @estadoTransaccionCatch  INT;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: transaccion propia (o savepoint si el llamador ya tiene una)
        IF @estadoResultado = 1
        BEGIN
            SET @conteoTransaccionesInicial = @@TRANCOUNT;
            IF @conteoTransaccionesInicial = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_marcar_soporte_huerfano;
                SET @savepointCreado = 1;
            END

            -- PASO 3: lectura del soporte con bloqueo (revalida el estado y el plazo)
            SELECT @existe = 1,
                   @estadoActual = a.estado,
                   @fechaRegistroUtc = a.fechaRegistroUtc,
                   @idSolicitud = a.solicitudRevisionAsistencia
            FROM dbo.ArchivoSoporte a WITH (UPDLOCK, HOLDLOCK)
            WHERE a.id = @idArchivoDefecto;

            -- PASO 4: inexistente (ARC_001)
            IF @existe = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ARC_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
                SET @estadoResultado = 0;
            END
            -- PASO 5: ya huerfano: exito idempotente sin cambios; borrador vencido: se marca; otro caso: ARC_007
            ELSE IF @estadoActual = @estadoHuerfano
            BEGIN
                SET @estadoResultado = 1;
            END
            ELSE IF @estadoActual = @estadoBorrador AND @idSolicitud IS NULL
                    AND @fechaRegistroUtc <= DATEADD(DAY, -@diasDepuracion, @referenciaUtc)
            BEGIN
                UPDATE dbo.ArchivoSoporte
                SET estado = @estadoHuerfano,
                    fechaCambioEstadoUtc = SYSUTCDATETIME()
                WHERE id = @idArchivoDefecto;
            END
            ELSE
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ARC_007',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
                SET @estadoResultado = 0;
            END

            -- PASO 6: mensaje de exito
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005',
                    @p_param1 = 'ArchivoSoporte',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            END
        END

        -- PASO 7: finalizacion respetando el ownership: commit solo si el resultado es exitoso
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                IF @estadoResultado = 1
                BEGIN
                    COMMIT TRANSACTION;
                END
                ELSE
                BEGIN
                    ROLLBACK TRANSACTION;
                END
            END
            ELSE IF XACT_STATE() = -1
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        -- Con savepoint (transaccion del llamador) un rechazo no escribio nada: no hay nada que revertir.
    END TRY
    BEGIN CATCH
        -- PASO 8: reversion respetando el ownership y SYS_001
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
            ROLLBACK TRANSACTION usp_marcar_soporte_huerfano;
        END

        -- Transaccion externa condenada que no nos pertenece: propagar la excepcion original al propietario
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

    -- BLOQUE FINAL: retorno unificado (4 columnas canonicas)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
