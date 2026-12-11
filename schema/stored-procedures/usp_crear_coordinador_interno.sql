USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_crear_coordinador_interno]
-- CULM-001 / DEC-065 (5): nucleo de creacion de persona + rol Coordinador, extraido de usp_crear_coordinador para componerlo con el programa
-- (usp_crear_coordinador_con_programa). SIN control transaccional propio: DEBE invocarse dentro de la transaccion (o savepoint) del llamador.
-- No valida correlacion, RBAC, facultad ni titularidad (lo hace el llamador). Ejecuta, en orden:
--   1. Resuelve la persona con usp_resolver_persona_alta_interno (tipo y numero de documento y correo, con bloqueo; ADS_004 si son
--      personas distintas). COO_004 si ya es coordinador activo y COO_005 si es coordinador inactivo (no escribe nada); si no, reutiliza
--      a la persona o la crea con usp_sincronizar_usuario_interno.
--   2. Crea la fila Coordinador (con su facultad) si la persona no la tenia; si ya la tenia, solo completa la facultad cuando era NULL.
--   3. Si recibe @idPrograma, deja al coordinador como titular de ese programa.
-- @idCoordinador es de entrada/salida: NULL genera el identificador; al terminar con exito contiene el id del coordinador.
-- =============================================================================
-- SKILLS-BD lote 4 (2026-11-25): DECLARE en la cabecera, lecturas por uv_coordinador_identidad y uv_tipo_identificacion,
-- IF con BEGIN/END y TRY/CATCH (SYS_001; con transaccion abierta relanza); mismo comportamiento.
-- TD-093 (migracion 96, 2026-12-04): antes buscaba a la persona solo por correo o numero (sin tipo ni bloqueo) y repetir el alta de un
-- coordinador, activo o inactivo, respondia "registrado exitosamente" sin cambiar nada.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_coordinador_interno]
(
    @idCoordinador           UNIQUEIDENTIFIER OUTPUT,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @password                NVARCHAR(500),
    @idFacultad              UNIQUEIDENTIFIER,
    @idPrograma              UNIQUEIDENTIFIER = NULL,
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
    DECLARE @idCoordinadorActual  UNIQUEIDENTIFIER;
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
            @codigoRol = 'COORDINADOR',
            @validarCorreoInstitucional = 0,
            @idUsuario = @idUsuarioCreado OUTPUT,
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.1: alta nueva de la persona con usp_sincronizar_usuario_interno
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

        -- PASO 2: asignacion reactiva del rol Coordinador y adscripcion opcional al programa
        IF @estadoResultado = 1
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad WHERE idUsuario = @idUsuarioCreado)
            BEGIN
                IF @idCoordinador IS NULL
                BEGIN
                    SET @idCoordinador = NEWID();
                END

                -- HU121/HU122 (D2): el coordinador conserva su facultad aunque aun no tenga programa
                INSERT INTO dbo.Coordinador (id, usuario, facultad)
                VALUES (@idCoordinador, @idUsuarioCreado, @idFacultad);
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idCoordinador = id FROM dbo.uv_coordinador_identidad WHERE idUsuario = @idUsuarioCreado;

                UPDATE dbo.Coordinador SET facultad = @idFacultad
                WHERE id = @idCoordinador AND facultad IS NULL;
            END

            IF @idPrograma IS NOT NULL
            BEGIN
                -- E2E F-03: el programa ya tiene un coordinador activo distinto: el alta no lo desplaza (PROG_009; el cambio de coordinador es la
                -- edicion del programa). El bloqueo serializa dos altas simultaneas sobre el mismo programa. Quien llama revierte la persona y el rol.
                SELECT TOP 1 @idCoordinadorActual = p.coordinador FROM dbo.Programa p WITH (UPDLOCK, HOLDLOCK) WHERE p.id = @idPrograma;

                IF @idCoordinadorActual IS NOT NULL AND @idCoordinadorActual <> @idCoordinador
                   AND EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad ci WHERE ci.id = @idCoordinadorActual AND ci.estaActivoRolCoordinador = 1)
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'PROG_009',
                        @p_param1 = @idPrograma,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
                ELSE
                BEGIN
                    UPDATE dbo.Programa
                    SET coordinador = @idCoordinador
                    WHERE id = @idPrograma;
                END
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Coordinador',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 3: error (SYS_001). Sin transaccion propia: con una transaccion abierta se relanza el error original para que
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
