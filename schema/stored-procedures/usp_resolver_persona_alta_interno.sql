USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_resolver_persona_alta_interno]
-- TD-093 (migracion 96): resuelve y valida la persona de un alta de decano o coordinador como usp_admitir_estudiante. No escribe.
-- Lo usan las fachadas (usp_crear_decano, usp_crear_decano_con_facultad, usp_crear_coordinador, usp_crear_coordinador_con_programa) ANTES
-- de abrir su transaccion, para rechazar sin ROLLBACK (aptas para INSERT ... EXEC, DEC-036), y los nucleos usp_crear_decano_interno y
-- usp_crear_coordinador_interno DENTRO de la transaccion del llamador, donde el bloqueo (UPDLOCK, HOLDLOCK) se mantiene hasta escribir.
--   1. @idTipoIdIdentificacion es de entrada/salida: NULL toma el tipo IDENTIDAD.TIPO_IDENTIFICACION_DEFECTO (o el primero).
--   2. Lee con bloqueo la persona por tipo y numero de documento y la persona por correo.
--   3. ADS_004 si documento y correo son de personas distintas o solo uno de los dos existe.
--   4. Persona existente con el rol @codigoRol: DECANO -> DEC_020 (activo) o DEC_021 (inactivo); COORDINADOR -> COO_004 o COO_005.
--   4B. Persona nueva: el numero cumple la regla de su tipo (ERR_NUMERO_IDENTIFICACION_INVALIDO, TD-006B).
--   5. Persona nueva y @validarCorreoInstitucional = 1: correo institucional (VCE_008, usp_validar_correo_institucional_personal_interno).
--   @idUsuario sale con la persona existente (mismo documento y correo) o NULL si es un alta nueva.
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_resolver_persona_alta_interno]
(
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER OUTPUT,
    @numeroIdentificacion    NVARCHAR(20),
    @correo                  NVARCHAR(100),
    @codigoRol               VARCHAR(20),
    @validarCorreoInstitucional BIT,
    @idUsuario               UNIQUEIDENTIFIER OUTPUT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto  UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codTipoDocDefecto     NVARCHAR(50) = dbo.ufn_obtener_parametro_texto(NULL, 'IDENTIDAD', 'TIPO_IDENTIFICACION_DEFECTO');
    DECLARE @correoNormalizado     NVARCHAR(100) = LOWER(TRIM(@correo));
    DECLARE @idUsuarioPorDocumento UNIQUEIDENTIFIER;
    DECLARE @idUsuarioPorCorreo    UNIQUEIDENTIFIER;
    DECLARE @codigoRechazoRol      VARCHAR(20);
BEGIN
    SET NOCOUNT ON;
    -- TD-006: el numero de identificacion es texto; se normaliza (recortar y mayusculas) antes de buscar o comparar
    SET @numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion);

    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;
    SET @idUsuario = NULL;

    -- PASO 1: tipo de documento por defecto
    IF @idTipoIdIdentificacion IS NULL
    BEGIN
        SELECT TOP 1 @idTipoIdIdentificacion = id FROM dbo.uv_tipo_identificacion WHERE tipoIdentificacion = @codTipoDocDefecto ORDER BY id ASC;
        IF @idTipoIdIdentificacion IS NULL
        BEGIN
            SELECT TOP 1 @idTipoIdIdentificacion = id FROM dbo.uv_tipo_identificacion ORDER BY id ASC;
        END
    END

    -- PASO 2: lectura bloqueada por documento (tipo y numero) y por correo
    SELECT TOP 1 @idUsuarioPorDocumento = u.id
    FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
    WHERE u.tipoIdIdentificacion = @idTipoIdIdentificacion AND u.numeroIdentificacion = @numeroIdentificacion;

    SELECT TOP 1 @idUsuarioPorCorreo = u.id
    FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
    WHERE u.correo = @correoNormalizado;

    -- PASO 3: documento y correo deben ser de la misma persona (ambos inexistentes o ambos del mismo usuario)
    IF (@idUsuarioPorDocumento IS NULL AND @idUsuarioPorCorreo IS NOT NULL)
       OR (@idUsuarioPorDocumento IS NOT NULL AND @idUsuarioPorCorreo IS NULL)
       OR (@idUsuarioPorDocumento IS NOT NULL AND @idUsuarioPorDocumento <> @idUsuarioPorCorreo)
    BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'ADS_004',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END
    ELSE
    BEGIN
        SET @idUsuario = @idUsuarioPorDocumento;
    END

    -- PASO 4: la persona ya tiene el rol (activo o inactivo); el alta no lo reactiva
    IF @estadoResultado = 1 AND @idUsuario IS NOT NULL
    BEGIN
        IF @codigoRol = 'DECANO'
        BEGIN
            SELECT TOP 1 @codigoRechazoRol = CASE WHEN d.estaActivoRolDecano = 1 THEN 'DEC_020' ELSE 'DEC_021' END
            FROM dbo.uv_decano_rol d WHERE d.idUsuario = @idUsuario;
        END
        ELSE IF @codigoRol = 'COORDINADOR'
        BEGIN
            SELECT TOP 1 @codigoRechazoRol = CASE WHEN c.estaActivoRolCoordinador = 1 THEN 'COO_004' ELSE 'COO_005' END
            FROM dbo.uv_coordinador_identidad c WHERE c.idUsuario = @idUsuario;
        END

        IF @codigoRechazoRol IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazoRol,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
    END

    -- PASO 4B (TD-006B, migracion 146): una persona nueva trae un numero que cumple la regla de su tipo (ERR_NUMERO_IDENTIFICACION_INVALIDO);
    -- una persona que ya existe conserva su documento
    IF @estadoResultado = 1 AND @idUsuario IS NULL
       AND dbo.ufn_validar_numero_identificacion_tipo(@idTipoIdIdentificacion, @numeroIdentificacion) = 0
    BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

    -- PASO 5 (DEC-073): una persona nueva usa el correo institucional (VCE_008); una persona que ya existe conserva el suyo
    IF @estadoResultado = 1 AND @idUsuario IS NULL AND @validarCorreoInstitucional = 1
    BEGIN
        EXEC dbo.usp_validar_correo_institucional_personal_interno
            @correo = @correo,
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
    END
END;
GO
