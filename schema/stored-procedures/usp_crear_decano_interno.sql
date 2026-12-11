USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_crear_decano_interno]
-- CULM-001 / DEC-065 (5): nucleo de creacion de persona + rol Decano, extraido de usp_crear_decano para componerlo con la facultad
-- (usp_crear_decano_con_facultad). SIN control transaccional propio: DEBE invocarse dentro de la transaccion (o savepoint) del llamador.
-- No valida correlacion, RBAC ni ambito (lo hace el llamador). Ejecuta, en orden:
--   1. Resuelve la persona con usp_resolver_persona_alta_interno (tipo y numero de documento y correo, con bloqueo; ADS_004 si son
--      personas distintas). DEC_020 si ya es decano activo y DEC_021 si es decano inactivo (no escribe nada).
--   2. Reutiliza esa persona o la crea con usp_sincronizar_usuario_interno.
--   3. Crea la fila Decano si la persona no la tenia y, si recibe @idFacultad, la deja como titular de esa facultad.
-- @idDecano es de entrada/salida: NULL genera el identificador; al terminar con exito contiene el id del decano.
-- =============================================================================
-- SKILLS-BD lote 4 (2026-11-25): DECLARE en la cabecera, lecturas por uv_decano_rol y uv_tipo_identificacion, IF con
-- BEGIN/END y TRY/CATCH (SYS_001; con transaccion abierta relanza); mismo comportamiento.
-- TD-093 (migracion 96, 2026-12-04): antes buscaba a la persona solo por correo o numero (sin tipo ni bloqueo) y podia hacer decano a
-- otra persona con el mismo numero; un decano inactivo se "registraba" sin reactivarse.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_decano_interno]
(
    @idDecano                UNIQUEIDENTIFIER OUTPUT,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @password                NVARCHAR(500),
    @idFacultad              UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER = NULL,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioCreado      UNIQUEIDENTIFIER;
    DECLARE @idTipoIdCC           UNIQUEIDENTIFIER;
    DECLARE @idDecanoActual       UNIQUEIDENTIFIER;
BEGIN
    SET NOCOUNT ON;

    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1 (TD-093): persona por tipo y numero de documento y por correo, con bloqueo (ADS_004 si son personas distintas)
        SET @idTipoIdCC = @idTipoIdIdentificacion;
        EXEC dbo.usp_resolver_persona_alta_interno
            @idTipoIdIdentificacion = @idTipoIdCC OUTPUT,
            @numeroIdentificacion = @numeroIdentificacion,
            @correo = @correo,
            @codigoRol = 'DECANO',
            @validarCorreoInstitucional = 0,
            @idUsuario = @idUsuarioCreado OUTPUT,
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: alta nueva de la persona con usp_sincronizar_usuario_interno
        IF @estadoResultado = 1 AND @idUsuarioCreado IS NULL
        BEGIN
            EXEC dbo.usp_sincronizar_usuario_interno
                @idTipoIdIdentificacion = @idTipoIdCC,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @correo = @correo,
                @password = @password,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 1
            BEGIN
                SELECT TOP 1 @idUsuarioCreado = id
                FROM [dbo].[uv_usuario]
                WHERE correo = LOWER(TRIM(@correo));
            END
        END

        -- PASO 3: asignacion reactiva del rol Decano y adscripcion a la facultad
        IF @estadoResultado = 1
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.uv_decano_rol WHERE idUsuario = @idUsuarioCreado)
            BEGIN
                IF @idDecano IS NULL
                BEGIN
                    SET @idDecano = NEWID();
                END

                INSERT INTO dbo.Decano (id, usuario)
                VALUES (@idDecano, @idUsuarioCreado);
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idDecano = id FROM dbo.uv_decano_rol WHERE idUsuario = @idUsuarioCreado;
            END

            IF @idFacultad IS NOT NULL
            BEGIN
                -- E2E F-02: la facultad ya tiene un titular activo distinto: el alta no lo desplaza (FAC_003; el cambio de titular es la edicion
                -- de la facultad). El bloqueo serializa dos altas simultaneas sobre la misma facultad. Quien llama revierte la persona y el rol.
                SELECT TOP 1 @idDecanoActual = f.decano FROM dbo.Facultad f WITH (UPDLOCK, HOLDLOCK) WHERE f.id = @idFacultad;

                IF @idDecanoActual IS NOT NULL AND @idDecanoActual <> @idDecano
                   AND EXISTS (SELECT 1 FROM dbo.uv_decano_rol d WHERE d.id = @idDecanoActual AND d.estaActivoRolDecano = 1)
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'FAC_003',
                        @p_param1 = @idFacultad,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
                ELSE
                BEGIN
                    UPDATE dbo.Facultad
                    SET decano = @idDecano
                    WHERE id = @idFacultad;
                END
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Decano',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 4: error (SYS_001). Sin transaccion propia: con una transaccion abierta se relanza el error original para que
        -- su duenio la revierta (antes del lote 4 el error salia sin capturar)
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        IF XACT_STATE() <> 0
        BEGIN
            THROW;
        END
    END CATCH
END;
GO
