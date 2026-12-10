USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- SEC-BASELINE-017: revoca el vinculo (emisor, sujeto) -> Usuario.id. Idempotente: revocar un vinculo ya revocado
-- responde exito sin cambios. La fila se conserva (estado = 0) para que la identidad revocada no pueda reutilizarse
-- ni reasignarse a otra cuenta sin una decision explicita. Un vinculo inexistente responde GEN_001.
-- SKILLS-BD lote 3 (2026-11-25): DECLARE en la cabecera e IF con BEGIN/END; mismo comportamiento.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): integracion externa sin usuario con perfil; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_revocar_identidad_externa]
(
    @emisor         NVARCHAR(400),
    @sujeto         NVARCHAR(256),
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @usuarioVinculado        UNIQUEIDENTIFIER = NULL;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @mutacionRealizada          BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacion,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validacion de negocio (GEN_002)
        IF @estadoResultado = 1 AND (@emisor IS NULL OR LTRIM(RTRIM(@emisor)) = N''
                                     OR @sujeto IS NULL OR LTRIM(RTRIM(@sujeto)) = N'')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'emisor/sujeto',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacion);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Escritura transaccional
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
                SAVE TRANSACTION usp_revocar_identidad_externa;
                SET @savepointCreado = 1;
            END

            SELECT TOP 1 @usuarioVinculado = usuario
            FROM dbo.IdentidadExterna WITH (UPDLOCK, HOLDLOCK)
            WHERE emisor = @emisor AND sujeto = @sujeto;

            IF @usuarioVinculado IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'IdentidadExterna',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacion);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                UPDATE dbo.IdentidadExterna
                SET estado = 0, fechaRevocacion = SYSUTCDATETIME()
                WHERE emisor = @emisor AND sujeto = @sujeto AND estado = 1;
                SET @mutacionRealizada = CASE WHEN @@ROWCOUNT > 0 THEN 1 ELSE 0 END;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005', @p_param1 = 'IdentidadExterna',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacion);
            END
        END

        -- PASO 4: Confirmar o revertir la transaccion propia
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                IF @estadoResultado = 1 OR @mutacionRealizada = 0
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
        ELSE IF @savepointCreado = 1
        BEGIN
            IF XACT_STATE() = 1 AND @estadoResultado = 0 AND @mutacionRealizada = 1
            BEGIN
                ROLLBACK TRANSACTION usp_revocar_identidad_externa;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 5: error: revertir lo propio; transaccion externa condenada => relanzar; si no, SYS_001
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
            ROLLBACK TRANSACTION usp_revocar_identidad_externa;
        END

        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacion);
        SET @estadoResultado = 0;
    END CATCH

    SELECT
        idCorrelacion           = @idCorrelacion,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
