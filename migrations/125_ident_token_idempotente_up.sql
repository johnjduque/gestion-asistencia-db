-- ============================================================================
-- MIGRACION UP 125: TD-126, la emision del token de verificacion de correo es idempotente por hash
--   usp_emitir_token_verificacion_correo (CREATE OR ALTER, misma firma): repetir el mismo hash vigente del usuario no revoca ni inserta;
--   un hash ya usado, revocado o vencido se rechaza con VCE_002.
--   Down: 125_ident_token_idempotente_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 125 UP: emision de token de verificacion idempotente por hash';
GO
-- >>> schema/stored-procedures/usp_emitir_token_verificacion_correo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- IDENT-001: emite el token de verificacion de correo (solo se recibe y guarda su SHA-256). Lo invoca el canal de
-- correo al entregar el aviso. Revoca el token activo previo del usuario y la vigencia es ahora + TTL_HORAS (parametro).
-- Tecnico (sin ejecutor): la credencial es la identidad del proceso de entrega. Resultset canonico de 4 columnas.
-- SKILLS-BD lote 12 (2026-11-26): DECLARE del CATCH a la cabecera, PASO en el CATCH y usuario por uv_usuario (antes, la tabla).
-- El UPDATE con UPDLOCK, HOLDLOCK y el INSERT siguen en la tabla. Mismo resultado.
-- TD-126 (2026-12-10): la emision es idempotente por hash. El backend deriva el token de forma determinista del aviso del outbox
-- (HMAC), asi que un reintento tras un reinicio presenta el mismo hash: si ya hay un token vigente de ese usuario con ese hash no se
-- revoca ni se inserta nada (el enlace ya entregado sigue valiendo); si el hash existe pero ya no esta vigente (usado, revocado o vencido)
-- se rechaza con VCE_002 (el aviso es obsoleto).
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): notificaciones y correo: lo invoca el backend sin usuario con perfil; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_emitir_token_verificacion_correo]
(
    @idUsuario     UNIQUEIDENTIFIER,
    @tokenHash     VARBINARY(32),
    @idCorrelacion UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

    DECLARE @estadoUsuario     BIT;
    DECLARE @correoConfirmado  BIT;
    DECLARE @ttlHoras          INT;
    DECLARE @ahoraUtc          DATETIME2(0);
    DECLARE @estadoTransaccionCatch INT;
    DECLARE @hashRegistrado    BIT = 0;
    DECLARE @hashVigente       BIT = 0;
    DECLARE @sinEscrituras     BIT = 0;   -- rechazo VCE_002 sin escribir: se cierra con COMMIT (un ROLLBACK total no es valido dentro de INSERT-EXEC)
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- AUD-BD M-6: un error no capturado condena la transaccion; el CATCH ya maneja XACT_STATE() = -1 (THROW si no es propia)
    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: parametros obligatorios
        IF @estadoResultado = 1 AND (@idUsuario IS NULL OR @tokenHash IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuario/tokenHash',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: el usuario debe existir, estar activo y no tener el correo verificado
        IF @estadoResultado = 1
        BEGIN
            SELECT @estadoUsuario = u.estaActivoUsuario, @correoConfirmado = u.correoConfirmado
            FROM dbo.uv_usuario u
            WHERE u.id = @idUsuario;

            IF @estadoUsuario IS NULL OR @estadoUsuario = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VCE_007',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @correoConfirmado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VCE_005',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: transaccion (propia o savepoint) y emision atomica: revoca el activo previo e inserta el nuevo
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
                SAVE TRANSACTION sp_ident_emitir_token;
                SET @savepointCreado = 1;
            END

            SET @ttlHoras = dbo.ufn_obtener_parametro_int(NULL, 'VERIFICACION_CORREO', 'TTL_HORAS');
            SET @ahoraUtc = SYSUTCDATETIME();

            -- TD-126: el mismo hash ya registrado es una re-emision del mismo aviso (idempotente) o un aviso obsoleto.
            SELECT @hashRegistrado = 1,
                   @hashVigente = CASE WHEN t.usuario = @idUsuario AND t.fechaUsoUtc IS NULL AND t.fechaRevocacionUtc IS NULL
                                            AND t.fechaExpiracionUtc > @ahoraUtc THEN 1 ELSE 0 END
            FROM dbo.TokenVerificacionCorreo t WITH (UPDLOCK, HOLDLOCK)
            WHERE t.tokenHash = @tokenHash;

            IF @hashRegistrado = 1 AND @hashVigente = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VCE_002',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
                SET @sinEscrituras = 1;
            END
            ELSE
            BEGIN
                IF @hashRegistrado = 0
                BEGIN
                    UPDATE t
                    SET t.fechaRevocacionUtc = @ahoraUtc
                    FROM dbo.TokenVerificacionCorreo t WITH (UPDLOCK, HOLDLOCK)
                    WHERE t.usuario = @idUsuario AND t.fechaUsoUtc IS NULL AND t.fechaRevocacionUtc IS NULL;

                    INSERT INTO dbo.TokenVerificacionCorreo (id, usuario, tokenHash, fechaEmisionUtc, fechaExpiracionUtc, fechaUsoUtc, fechaRevocacionUtc)
                    VALUES (NEWID(), @idUsuario, @tokenHash, @ahoraUtc, DATEADD(HOUR, @ttlHoras, @ahoraUtc), NULL, NULL);
                END

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004', @p_param1 = 'Token de verificacion de correo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

        -- PASO 5: cierre respetando ownership
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                IF @estadoResultado = 1 OR @sinEscrituras = 1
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
            IF XACT_STATE() = 1 AND @estadoResultado = 0 AND @sinEscrituras = 0
            BEGIN
                ROLLBACK TRANSACTION sp_ident_emitir_token;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 6: error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_ident_emitir_token;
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

PRINT 'MIGRACION 125 UP: completada';
GO
