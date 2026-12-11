-- ============================================================================
-- MIGRACION DOWN 146: TD-006B, numero de identificacion por tipo
--   Devuelve los tres procedimientos, la vista y el mensaje al estado de la 145, borra ufn_validar_numero_identificacion_tipo,
--   CK_TipoIdentificacion_longitud y las columnas admiteLetras, longitudMinima y longitudMaxima.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 146 DOWN: TD-006B, numero de identificacion por tipo';
GO
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_sincronizar_usuario_interno]
    (
    @idTipoIdIdentificacion UNIQUEIDENTIFIER,
    @numeroIdentificacion   NVARCHAR(20),
    @primerApellido         NVARCHAR(255),
    @segundoApellido        NVARCHAR(255),
    @primerNombre           NVARCHAR(255),
    @segundoNombre          NVARCHAR(255),
    @correo                 NVARCHAR(255),
    @password               NVARCHAR(500),
    @idCorrelacion          UNIQUEIDENTIFIER,
    @estaActivo             BIT = 1,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado        BIT OUTPUT
)
AS
-- 1. Estandarización e inicialización de variables utilizando funciones de catálogo (Sin ISNULL)
DECLARE @idCorrelacionDefecto            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
DECLARE @idTipoIdIdentificacionDefecto   UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idTipoIdIdentificacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
DECLARE @estaActivoDefecto               BIT = dbo.ufn_obtener_parametro_int(@estaActivo, 'GENERAL', 'ENTERO_UNO');

    DECLARE @numeroIdentificacionDefecto     NVARCHAR(20) = dbo.ufn_obtener_parametro_texto(dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion), 'GENERAL', 'CADENA_VACIA');
    DECLARE @primerApellidoDefecto           NVARCHAR(255) = UPPER(TRIM(dbo.ufn_obtener_parametro_texto(@primerApellido, 'GENERAL', 'CADENA_VACIA')));
    DECLARE @segundoApellidoDefecto          NVARCHAR(255) = UPPER(TRIM(dbo.ufn_obtener_parametro_texto(@segundoApellido, 'GENERAL', 'CADENA_VACIA')));
    DECLARE @primerNombreDefecto             NVARCHAR(255) = UPPER(TRIM(dbo.ufn_obtener_parametro_texto(@primerNombre, 'GENERAL', 'CADENA_VACIA')));
    DECLARE @segundoNombreDefecto            NVARCHAR(255) = UPPER(TRIM(dbo.ufn_obtener_parametro_texto(@segundoNombre, 'GENERAL', 'CADENA_VACIA')));
    DECLARE @correoDefecto                   NVARCHAR(255) = LOWER(TRIM(dbo.ufn_obtener_parametro_texto(@correo, 'GENERAL', 'CADENA_VACIA')));

-- Inicialización de respuesta desde parámetros del catálogo
SELECT
    @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
    @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
    @estadoResultado = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY

        -- PASO 1: Validación del identificador de correlación obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validaciones de reglas de negocio en sub-procedimientos
        IF @estadoResultado = 1 
        BEGIN
        EXEC dbo.usp_validar_tipo_identificacion_exista_por_id_interno
                @idTipoId = @idTipoIdIdentificacionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
    END

        IF @estadoResultado = 1 
        BEGIN
        EXEC dbo.usp_validar_unicidad_usuario_interno 
                @idTipoIdIdentificacion = @idTipoIdIdentificacionDefecto,
                @numeroIdentificacion = @numeroIdentificacionDefecto,
                @correo = @correoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
    END

        -- PASO 3: Validación de formatos y restricciones utilizando funciones UFN y mensajes del catálogo
        
        -- A. Validar Tipo de Identificación (GUID por defecto)
        IF @estadoResultado = 1 AND @idTipoIdIdentificacionDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER)
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        -- B. Validar Número de Identificación
        IF @estadoResultado = 1 AND dbo.ufn_validar_numero_identificacion(@numeroIdentificacionDefecto) = 0
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        -- C. Validar Textos Obligatorios (Nombre y Apellido)
        IF @estadoResultado = 1 AND (dbo.ufn_validar_texto(@primerNombreDefecto) = 0 OR dbo.ufn_validar_texto(@primerApellidoDefecto) = 0)
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        -- D. Validar Textos Opcionales (Segundo Nombre y Apellido)
        IF @estadoResultado = 1 AND @segundoNombreDefecto <> '' AND dbo.ufn_validar_texto(@segundoNombreDefecto) = 0
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_004',
                @p_param1 = 'segundo nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        IF @estadoResultado = 1 AND @segundoApellidoDefecto <> '' AND dbo.ufn_validar_texto(@segundoApellidoDefecto) = 0
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_004',
                @p_param1 = 'segundo apellido',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        -- E. Validar Correo Electrónico
        IF @estadoResultado = 1 AND dbo.ufn_validar_correo(@correoDefecto) = 0
        BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_005',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

        -- PASO 4: Registro final del usuario en dbo.Usuario
        IF @estadoResultado = 1 
        BEGIN
        INSERT INTO dbo.Usuario
            (
            id, tipoIdIdentificacion, numeroIdentificacion,
            primerApellido, segundoApellido, primerNombre, segundoNombre,
            correo, correoConfirmado, estado
            )
        VALUES
            (
                NEWID(), @idTipoIdIdentificacionDefecto, @numeroIdentificacionDefecto,
                @primerApellidoDefecto, @segundoApellidoDefecto,
                @primerNombreDefecto, @segundoNombreDefecto,
                @correoDefecto, 0, @estaActivoDefecto
            );

        EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'Usuario',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 1;
    END

    END TRY
    BEGIN CATCH
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_corregir_documento_usuario_interno (HU159, decision de John 2026-11-05)
--
-- Unico punto que corrige el tipo y el numero de documento de un usuario (decano, coordinador, docente o estudiante;
-- la jerarquia la valida cada fachada). Aislado a proposito: se apaga con un parametro y se puede retirar sin tocar
-- la correccion de nombres.
--   * @idTipoIdIdentificacion y @numeroIdentificacion NULL conservan el valor actual (sin cambio => no-op).
--   * IDENTIDAD.PERMITIR_CORREGIR_DOCUMENTO distinto de 1: cualquier cambio de documento se rechaza con IDE_003.
--   * Si el documento cambia, el motivo es obligatorio (1..500): IDE_001.
--   * Tipo existente, numero valido (VAL_001) y unico excluyendo al propio usuario (ERR_UNICIDAD_DOCUMENTO,
--     leido con UPDLOCK/HOLDLOCK).
-- @soloValidar = 1 valida sin escribir: las fachadas lo llaman antes de cualquier escritura para que un rechazo no
-- necesite ROLLBACK (prohibido dentro de INSERT ... EXEC). @documentoCambiado = 1 indica que el documento cambia.
-- El documento es el username del proveedor de identidad: el backend lo sincroniza despues de confirmar en DB.
-- Sin transaccion propia (corre dentro de la fachada publica).
-- SKILLS-BD lote 3 (2026-11-25): PASO n y correlacion por defecto en los mensajes; mismo comportamiento.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_corregir_documento_usuario_interno]
(
    @idUsuario               UNIQUEIDENTIFIER,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @motivo                  NVARCHAR(MAX),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT,
    @documentoCambiado       BIT OUTPUT,
    @soloValidar             BIT = 0
)
AS
    DECLARE @motivoNormalizado NVARCHAR(MAX) = NULLIF(TRIM(@motivo), N'');
    DECLARE @permitido         INT = dbo.ufn_obtener_parametro_int(NULL, 'IDENTIDAD', 'PERMITIR_CORREGIR_DOCUMENTO');
    DECLARE @idTipoActual      UNIQUEIDENTIFIER;
    DECLARE @numeroActual      NVARCHAR(20);
    DECLARE @idTipoDestino     UNIQUEIDENTIFIER;
    DECLARE @numeroDestino     NVARCHAR(20);
    DECLARE @codigoRechazo     VARCHAR(100);
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
BEGIN
    SET NOCOUNT ON;

    -- PASO 1: respuesta inicial
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1,
        @documentoCambiado = 0;

    BEGIN TRY
        -- PASO 2: documento actual con la fila bloqueada (lectura con bloqueo en la tabla) y documento destino
        SELECT @idTipoActual = u.tipoIdIdentificacion, @numeroActual = u.numeroIdentificacion
        FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
        WHERE u.id = @idUsuario;

        SET @idTipoDestino = CASE WHEN @idTipoIdIdentificacion IS NULL THEN @idTipoActual ELSE @idTipoIdIdentificacion END;
        SET @numeroDestino = CASE WHEN @numeroIdentificacion IS NULL THEN @numeroActual ELSE dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion) END;

        -- PASO 3: usuario existente (GEN_001)
        IF @idTipoActual IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001', @p_param1 = 'Usuario',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: sin cambio de documento => no-op; con cambio: permitido (IDE_003) y motivo (IDE_001)
        IF @estadoResultado = 1 AND (@idTipoDestino <> @idTipoActual OR @numeroDestino <> @numeroActual)
        BEGIN
            SET @codigoRechazo =
                CASE
                    WHEN @permitido IS NULL OR @permitido <> 1 THEN 'IDE_003'
                    WHEN @motivoNormalizado IS NULL OR LEN(@motivoNormalizado) > 500 THEN 'IDE_001'
                END;

            IF @codigoRechazo IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- PASO 5: tipo existente, numero valido (VAL_001) y unico excluyendo al propio usuario (lectura con bloqueo)
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_validar_tipo_identificacion_exista_por_id_interno
                    @idTipoId = @idTipoDestino,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1 AND dbo.ufn_validar_numero_identificacion(@numeroDestino) = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VAL_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            IF @estadoResultado = 1 AND EXISTS (
                SELECT 1 FROM dbo.Usuario WITH (UPDLOCK, HOLDLOCK)
                WHERE tipoIdIdentificacion = @idTipoDestino AND numeroIdentificacion = @numeroDestino AND id <> @idUsuario)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ERR_UNICIDAD_DOCUMENTO',
                    @p_param1 = @numeroDestino,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- PASO 6: escritura (salvo @soloValidar = 1)
            IF @estadoResultado = 1 AND @soloValidar = 0
            BEGIN
                UPDATE dbo.Usuario
                SET tipoIdIdentificacion = @idTipoDestino,
                    numeroIdentificacion = @numeroDestino
                WHERE id = @idUsuario;
            END

            SET @documentoCambiado = @estadoResultado;
        END
    END TRY
    BEGIN CATCH
        -- PASO 7: error no controlado (SYS_001). Sin transaccion propia: la revierte el llamador
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        SET @documentoCambiado = 0;
    END CATCH
END;
GO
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
UPDATE dbo.CatalogoMensajeUsuario
SET contenido = N'El número de identificación debe tener entre 4 y 20 caracteres, solo letras y números, sin espacios.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
UPDATE dbo.CatalogoMensajeTecnico
SET contenido = N'Backend (VALIDATION_ERROR, UsuarioErrorCode): El numero de identificacion debe tener entre 4 y 20 caracteres, solo letras y numeros, sin espacios.', fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'ERR_NUMERO_IDENTIFICACION_INVALIDO';
GO
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_tipo_identificacion]
AS
SELECT  id,
		tipoIdentificacion,
		nombre
FROM	TipoIdentificacion
GO
EXEC sys.sp_refreshview @viewname = N'dbo.uv_usuario';
GO
DROP FUNCTION IF EXISTS dbo.ufn_validar_numero_identificacion_tipo;
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_TipoIdentificacion_longitud')
BEGIN
    ALTER TABLE dbo.TipoIdentificacion DROP CONSTRAINT CK_TipoIdentificacion_longitud;
END
GO
IF COL_LENGTH('dbo.TipoIdentificacion', 'admiteLetras') IS NOT NULL
BEGIN
    ALTER TABLE dbo.TipoIdentificacion DROP COLUMN admiteLetras, longitudMinima, longitudMaxima;
END
GO
PRINT 'MIGRACION 146 DOWN: OK';
GO
