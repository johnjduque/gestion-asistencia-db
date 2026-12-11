USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU121: edita nombres, apellidos y correo de un coordinador de la facultad del decano ejecutor.
-- Fachada transaccional: valida RBAC y titularidad, y delega la escritura en usp_actualizar_datos_usuario_interno.
-- HU159 (decision de John 2026-11-05): tambien corrige el tipo y el numero de documento, opcionales (NULL conserva el
-- actual), con usp_corregir_documento_usuario_interno; si el documento cambia, el motivo es obligatorio y se audita
-- CORREGIR_DOCUMENTO_COORDINADOR con los valores anteriores y nuevos.
-- Devuelve idUsuario para que el backend sincronice la cuenta de identidad (y el username si cambio el documento).
-- SKILLS-BD lote 4 (2026-11-25): correlacion por defecto (@idCorrelacionDefecto) en mensajes y llamadas, DECLARE del
-- CATCH en la cabecera e IF con BEGIN/END; el resultset devuelve el idCorrelacion recibido, como antes.
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_coordinador]
(
    @idCoordinador      UNIQUEIDENTIFIER,
    @primerNombre       NVARCHAR(50),
    @segundoNombre      NVARCHAR(50) = NULL,
    @primerApellido     NVARCHAR(50),
    @segundoApellido    NVARCHAR(50) = NULL,
    @correo             NVARCHAR(100),
    @idFacultad         UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idUsuarioEjecutor  UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20) = NULL,
    @motivo                 NVARCHAR(500) = NULL
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @idUsuarioCoordinador    UNIQUEIDENTIFIER = NULL;
    DECLARE @identidadAnterior       NVARCHAR(MAX) = NULL;
    DECLARE @documentoCambiado       BIT = 0;

    -- Control de ownership transaccional (ver docs/procedimiento-transacciones)
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    -- Solo se hace ROLLBACK si hubo escritura. Un rechazo de negocio antes de escribir no necesita rollback,
    -- y SQL Server prohibe ROLLBACK dentro de INSERT ... EXEC (3915), que es como se consume este SP en las pruebas.
    DECLARE @mutacionRealizada          BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete del nucleo interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: correlacion y ejecutor presentes
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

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

        -- PASO 2: RBAC (perfil DECANO) y titularidad sobre la facultad indicada
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutor,
                @codigoPerfilRequerido = 'DE',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutor,
                @idEntidadPadre = @idFacultad,
                @tipoEntidadPadre = 'FACULTAD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: el coordinador existe y es de esa facultad (GEN_001 en ambos casos)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_coordinador_de_facultad_interno
                @idCoordinador = @idCoordinador,
                @idFacultad = @idFacultad,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: escritura dentro de una transaccion (propia o savepoint si el llamador ya tiene una)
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
                SAVE TRANSACTION usp_actualizar_coordinador;
                SET @savepointCreado = 1;
            END

            SELECT TOP 1 @idUsuarioCoordinador = idUsuario
            FROM dbo.uv_coordinador_identidad
            WHERE id = @idCoordinador;

            -- Documento: se valida antes de escribir (un rechazo no necesita ROLLBACK)
            SET @identidadAnterior = dbo.ufn_obtener_identidad_usuario_json(@idUsuarioCoordinador);
            EXEC dbo.usp_corregir_documento_usuario_interno
                @idUsuario = @idUsuarioCoordinador,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @numeroIdentificacion = @numeroIdentificacion,
                @motivo = @motivo,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @documentoCambiado = @documentoCambiado OUTPUT,
                @soloValidar = 1;

            -- DEC-073: un correo nuevo debe ser institucional (VCE_008); el correo ya guardado no se revalida
            IF @estadoResultado = 1 AND NULLIF(TRIM(@correo), N'') IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE id = @idUsuarioCoordinador AND correo = LOWER(TRIM(@correo)))
            BEGIN
                EXEC dbo.usp_validar_correo_institucional_personal_interno
                    @correo = @correo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_actualizar_datos_usuario_interno
                    @idUsuario = @idUsuarioCoordinador,
                    @primerNombre = @primerNombre,
                    @segundoNombre = @segundoNombre,
                    @primerApellido = @primerApellido,
                    @segundoApellido = @segundoApellido,
                    @correo = @correo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1 AND @documentoCambiado = 1
            BEGIN
                EXEC dbo.usp_corregir_documento_usuario_interno
                    @idUsuario = @idUsuarioCoordinador,
                    @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                    @numeroIdentificacion = @numeroIdentificacion,
                    @motivo = @motivo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @documentoCambiado = @documentoCambiado OUTPUT;

                IF @estadoResultado = 1
                BEGIN
                    EXEC dbo.usp_registrar_auditoria_identidad_interno
                        @idUsuario = @idUsuarioCoordinador,
                        @identidadAnterior = @identidadAnterior,
                        @motivo = @motivo,
                        @accion = 'CORREGIR_DOCUMENTO_COORDINADOR',
                        @tipoRecurso = 'Coordinador',
                        @idRecurso = @idCoordinador,
                        @ruta = N'/api/v1/decano/coordinadores/{id}',
                        @idUsuarioEjecutor = @idUsuarioEjecutor,
                        @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                        @estadoResultado = @estadoInterno OUTPUT;
                END

                IF @estadoInterno = 0
                BEGIN
                    SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                    THROW 52532, @mensajeErrorInterno, 1;
                END
            END

            IF @estadoResultado = 1
            BEGIN
                SET @mutacionRealizada = 1;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005',
                    @p_param1 = 'Coordinador',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

        -- PASO 5: cierre de la transaccion respetando el ownership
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
                ROLLBACK TRANSACTION usp_actualizar_coordinador;
            END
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
            ROLLBACK TRANSACTION usp_actualizar_coordinador;
        END

        -- Transaccion externa condenada que no nos pertenece: se propaga la excepcion al propietario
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

    -- Resultado unificado
    SELECT
        idCorrelacion           = @idCorrelacion,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idUsuario               = CASE WHEN @estadoResultado = 1 THEN @idUsuarioCoordinador ELSE NULL END;
END;
GO
