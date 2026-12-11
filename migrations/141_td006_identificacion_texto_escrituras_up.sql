-- ============================================================================
-- MIGRACION UP 141: TD-006, procedimientos de escritura con el numero de identificacion en texto
--   TD-006: el numero de identificacion pasa a texto (NVARCHAR(20)); lleva a la BD 19 procedimientos con el parametro en texto.
--   Misma firma salvo el tipo de @numeroIdentificacion. Requiere la migracion 140.
--   Down: 141_td006_identificacion_texto_escrituras_down.sql. Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 141 UP: TD-006, procedimientos de escritura con el numero de identificacion en texto';
GO
-- >>> schema/stored-procedures/usp_actualizar_coordinador.sql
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
-- >>> schema/stored-procedures/usp_actualizar_docente_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU092: edita los nombres/apellidos de la persona vinculada al programa. MEJORAS-SERGIO-2026-11-18 (migracion 56): se retiro
-- el tipo de vinculacion (el sistema ya no lo administra).
-- Solo se actualizan los parametros no nulos (''/vacio en un segundo nombre o apellido lo limpia). El correo NO se
-- edita aqui (exige sincronizar Keycloak: IAM-001). HU159 (decision de John 2026-11-05): (c) el tipo y el numero de
-- documento, opcionales, con usp_corregir_documento_usuario_interno; si cambia, el motivo es obligatorio y se audita
-- CORREGIR_DOCUMENTO_DOCENTE con los valores anteriores y nuevos. Los nombres afectan a la persona en todos sus
-- programas. RBAC COORDINADOR + titularidad PROGRAMA + existencia del vinculo se validan DENTRO del SP, y las
-- validaciones de lectura ocurren antes de abrir la transaccion.
-- SKILLS-BD lote 5 (2026-11-26): DECLARE del CATCH en la cabecera e IF con BEGIN/END; mismo comportamiento.
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_docente_programa]
(
    @idDocente          UNIQUEIDENTIFIER,
    @idPrograma         UNIQUEIDENTIFIER,
    @primerNombre       NVARCHAR(50)     = NULL,
    @segundoNombre      NVARCHAR(50)     = NULL,
    @primerApellido     NVARCHAR(50)     = NULL,
    @segundoApellido    NVARCHAR(50)     = NULL,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idUsuarioEjecutor  UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20) = NULL,
    @motivo                 NVARCHAR(500) = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDocenteDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDocente, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @pn  NVARCHAR(50) = TRIM(@primerNombre);
    DECLARE @sn  NVARCHAR(50) = TRIM(@segundoNombre);
    DECLARE @pa  NVARCHAR(50) = TRIM(@primerApellido);
    DECLARE @sa  NVARCHAR(50) = TRIM(@segundoApellido);
    DECLARE @idUsuarioDocente UNIQUEIDENTIFIER;
    DECLARE @identidadAnterior NVARCHAR(MAX);
    DECLARE @documentoCambiado BIT = 0;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete del nucleo interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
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

        -- PASO 3: Validar perfil del ejecutor (RBAC COORDINADOR)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Validar titularidad del ejecutor sobre PROGRAMA
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @idEntidadPadre = @idProgramaDefecto,
                @tipoEntidadPadre = 'PROGRAMA', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: Al menos un campo a actualizar
        IF @estadoResultado = 1 AND @pn IS NULL AND @sn IS NULL AND @pa IS NULL AND @sa IS NULL
           AND @idTipoIdIdentificacion IS NULL AND @numeroIdentificacion IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'campo a actualizar',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: Existencia del vinculo (docente, programa)
        IF @estadoResultado = 1
        BEGIN
            SELECT @idUsuarioDocente = idUsuario FROM dbo.uv_docente_programa WHERE idDocente = @idDocenteDefecto AND idPrograma = @idProgramaDefecto;
            IF @idUsuarioDocente IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'DOC_008',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 8: Nombres: obligatorios no vacios si vienen; opcionales pueden limpiarse con ''
        IF @estadoResultado = 1
           AND ((@pn IS NOT NULL AND dbo.ufn_validar_texto(@pn) = 0) OR (@pa IS NOT NULL AND dbo.ufn_validar_texto(@pa) = 0))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 9: Validacion de negocio (VAL_004)
        IF @estadoResultado = 1
           AND ((@sn IS NOT NULL AND @sn <> '' AND dbo.ufn_validar_texto(@sn) = 0) OR (@sa IS NOT NULL AND @sa <> '' AND dbo.ufn_validar_texto(@sa) = 0))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_004',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 9b: Documento (HU159): se valida antes de abrir la transaccion
        IF @estadoResultado = 1
        BEGIN
            SET @identidadAnterior = dbo.ufn_obtener_identidad_usuario_json(@idUsuarioDocente);
            EXEC dbo.usp_corregir_documento_usuario_interno
                @idUsuario = @idUsuarioDocente,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @numeroIdentificacion = @numeroIdentificacion,
                @motivo = @motivo,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @documentoCambiado = @documentoCambiado OUTPUT,
                @soloValidar = 1;
        END

        -- PASO 10: Escrituras en una sola transaccion con ownership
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
                SAVE TRANSACTION usp_actualizar_docente_programa;
                SET @savepointCreado = 1;
            END

            IF @pn IS NOT NULL OR @sn IS NOT NULL OR @pa IS NOT NULL OR @sa IS NOT NULL
            BEGIN
                EXEC dbo.usp_actualizar_nombres_usuario_interno
                    @idUsuario = @idUsuarioDocente, @primerNombre = @pn, @segundoNombre = @sn,
                    @primerApellido = @pa, @segundoApellido = @sa, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                    @estadoResultado = @estadoInterno OUTPUT;
                IF @estadoInterno = 0
                BEGIN
                    SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                    THROW 52529, @mensajeErrorInterno, 1;
                END
            END

            IF @documentoCambiado = 1
            BEGIN
                EXEC dbo.usp_corregir_documento_usuario_interno
                    @idUsuario = @idUsuarioDocente,
                    @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                    @numeroIdentificacion = @numeroIdentificacion,
                    @motivo = @motivo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @documentoCambiado = @documentoCambiado OUTPUT;

                EXEC dbo.usp_registrar_auditoria_identidad_interno
                    @idUsuario = @idUsuarioDocente,
                    @identidadAnterior = @identidadAnterior,
                    @motivo = @motivo,
                    @accion = 'CORREGIR_DOCUMENTO_DOCENTE',
                    @tipoRecurso = 'Docente',
                    @idRecurso = @idDocenteDefecto,
                    @ruta = N'/api/v1/coordinador/docentes/{idDocente}',
                    @idUsuarioEjecutor = @idUsuarioEjecutorDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                    @estadoResultado = @estadoInterno OUTPUT;
                IF @estadoInterno = 0
                BEGIN
                    SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                    THROW 52530, @mensajeErrorInterno, 1;
                END
            END

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_005', @p_param1 = 'Docente',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);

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
            ROLLBACK TRANSACTION usp_actualizar_docente_programa;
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
-- >>> schema/stored-procedures/usp_admitir_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_admitir_estudiante (CULM-001 D.4, HU156; CONTRACT §5.2, SUPUESTO-D-07, SUPUESTO-D-11)
--
-- El ADMINISTRADOR crea (o reutiliza) un estudiante y lo vincula a un programa de SU institucion, sin matricularlo en grupos.
-- Orden: correlacion -> ejecutor (GEN_002) -> RBAC ADMINISTRADOR -> programa activo de su institucion (ADS_003) -> lectura bloqueada
-- (UPDLOCK, HOLDLOCK) de Usuario por documento y por correo -> documento y correo de personas distintas (ADS_004) -> en alta nueva:
-- correo institucional (ADS_005) -> ya admitido en el programa (ADS_002) -> escrituras: Usuario
-- (usp_sincronizar_usuario_interno, solo si no existe), Estudiante (usp_sincronizar_estudiante_interno, solo si no existe) y
-- EstudiantePrograma. Todos los rechazos de negocio ocurren ANTES de escribir; un error del motor revierte lo escrito (transaccion
-- propia o savepoint). Persona existente (mismo documento y correo): no se revalida el dominio ni se pide contrasena (D5).
-- El vinculo se inserta aqui y no con usp_registrar_estudiante_en_programa_interno: ese nucleo resuelve la institucion del
-- estudiante desde uv_estudiante, que exige un programa, asi que fallaria para un estudiante sin programa.
-- @password es un parametro obsoleto que se ignora (SEG-11): la clave la gestiona la identidad externa y Usuario ya no la guarda.
-- Resultset: MUTATION_COMMAND_RESULTSET (4 columnas canonicas) + idUsuario, idEstudiante, esUsuarioNuevo, esEstudianteNuevo
-- (nulos si falla, salvo ADS_002 que devuelve la persona ya admitida para que el backend repare su cuenta de identidad).
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO n, IF con BEGIN/END y lecturas sin bloqueo de administrador, estudiante, vinculo y usuario por
-- vistas uv_* (antes, las tablas); las lecturas con UPDLOCK de Usuario y las escrituras siguen en las tablas.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_admitir_estudiante]
(
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50) = NULL,
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50) = NULL,
    @correo                  NVARCHAR(255),
    @password                NVARCHAR(500) = NULL,
    @idPrograma              UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @correoNormalizado        NVARCHAR(255) = LOWER(TRIM(@correo));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @idInstitucion           UNIQUEIDENTIFIER;
    DECLARE @idUsuarioPorDocumento   UNIQUEIDENTIFIER;
    DECLARE @idUsuarioPorCorreo      UNIQUEIDENTIFIER;
    DECLARE @idUsuarioResultado      UNIQUEIDENTIFIER;
    DECLARE @idEstudianteResultado   UNIQUEIDENTIFIER;
    DECLARE @esUsuarioNuevo          BIT = 0;
    DECLARE @esEstudianteNuevo       BIT = 0;
    DECLARE @dominioInstitucional    NVARCHAR(255);
    DECLARE @devolverPersona         BIT = 0;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @escrituraRealizada         BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    -- TD-006: el numero de identificacion es texto; se normaliza (recortar y mayusculas) antes de buscar o comparar
    SET @numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion);
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor obligatorio (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: RBAC ADMINISTRADOR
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

        -- PASO 4: programa activo de la institucion del administrador (ADS_003; indistinguible de uno inexistente)
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idInstitucion = a.idInstitucion
            FROM dbo.uv_administrador_registro a
            WHERE a.idUsuario = @idUsuarioEjecutorDefecto
            ORDER BY a.id;

            IF @idInstitucion IS NULL
               OR NOT EXISTS (SELECT 1 FROM dbo.uv_programa p
                              WHERE p.id = @idProgramaDefecto AND p.idInstitucion = @idInstitucion AND p.estaActivoPrograma = 1)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ADS_003',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 5: transaccion (propia o savepoint) y lectura bloqueada de la persona por documento y por correo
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
                SAVE TRANSACTION sp_admitir_estudiante;
                SET @savepointCreado = 1;
            END

            SELECT TOP 1 @idUsuarioPorDocumento = u.id
            FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
            WHERE u.tipoIdIdentificacion = @idTipoIdIdentificacion AND u.numeroIdentificacion = @numeroIdentificacion;

            SELECT TOP 1 @idUsuarioPorCorreo = u.id
            FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
            WHERE u.correo = @correoNormalizado;

            -- ADS_004: documento y correo deben ser de la misma persona (ambos inexistentes o ambos del mismo usuario)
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
                SET @idUsuarioResultado = @idUsuarioPorDocumento;
            END

            -- PASO 5.1: alta nueva, correo institucional (ADS_005); la clave la gestiona la identidad externa (SEG-11)
            IF @estadoResultado = 1 AND @idUsuarioResultado IS NULL
            BEGIN
                SET @dominioInstitucional = dbo.ufn_obtener_parametro('REGISTRO', 'DOMINIO_CORREO_ESTUDIANTE');
                IF dbo.ufn_correo_cumple_dominio_institucional(@correoNormalizado, @dominioInstitucional) = 0
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'ADS_005', @p_param1 = @dominioInstitucional,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END

            -- PASO 5.2: persona existente, estudiante y vinculo previos (ADS_002 si ya esta admitida en el programa)
            IF @estadoResultado = 1 AND @idUsuarioResultado IS NOT NULL
            BEGIN
                SELECT TOP 1 @idEstudianteResultado = e.id FROM dbo.uv_estudiante_identidad e WHERE e.idUsuario = @idUsuarioResultado;
                IF @idEstudianteResultado IS NOT NULL
                   AND EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa_registro ep
                               WHERE ep.idEstudiante = @idEstudianteResultado AND ep.idPrograma = @idProgramaDefecto)
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'ADS_002',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                    SET @devolverPersona = 1;
                END
            END

            -- PASO 6: escrituras
            IF @estadoResultado = 1 AND @idUsuarioResultado IS NULL
            BEGIN
                SET @escrituraRealizada = 1;
                EXEC dbo.usp_sincronizar_usuario_interno
                    @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                    @numeroIdentificacion = @numeroIdentificacion,
                    @primerApellido = @primerApellido,
                    @segundoApellido = @segundoApellido,
                    @primerNombre = @primerNombre,
                    @segundoNombre = @segundoNombre,
                    @correo = @correoNormalizado,
                    @password = @password,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
                IF @estadoResultado = 1
                BEGIN
                    SELECT TOP 1 @idUsuarioResultado = u.id FROM dbo.uv_usuario u WHERE u.correo = @correoNormalizado;
                    SET @esUsuarioNuevo = 1;
                END
            END

            IF @estadoResultado = 1 AND @idEstudianteResultado IS NULL
            BEGIN
                SET @escrituraRealizada = 1;
                EXEC dbo.usp_sincronizar_estudiante_interno
                    @idUsuario = @idUsuarioResultado,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
                IF @estadoResultado = 1
                BEGIN
                    SELECT TOP 1 @idEstudianteResultado = e.id FROM dbo.uv_estudiante_identidad e WHERE e.idUsuario = @idUsuarioResultado;
                    SET @esEstudianteNuevo = 1;
                END
            END

            IF @estadoResultado = 1
            BEGIN
                SET @escrituraRealizada = 1;
                INSERT INTO dbo.EstudiantePrograma (id, estudiante, programa)
                VALUES (NEWID(), @idEstudianteResultado, @idProgramaDefecto);

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ADS_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- PASO 7: cierre respetando el ownership (rollback solo si hubo escrituras y el resultado es fallido)
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1
                BEGIN
                    IF @estadoResultado = 1 OR @escrituraRealizada = 0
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
                IF XACT_STATE() = 1 AND @estadoResultado = 0 AND @escrituraRealizada = 1
                BEGIN
                    ROLLBACK TRANSACTION sp_admitir_estudiante;
                END
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 8: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_admitir_estudiante;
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
        SET @devolverPersona = 0;
        SET @esUsuarioNuevo = 0;
        SET @esEstudianteNuevo = 0;
    END CATCH

    -- PASO 9: retorno unificado de resultados
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idUsuario               = CASE WHEN @estadoResultado = 1 OR @devolverPersona = 1 THEN @idUsuarioResultado ELSE NULL END,
        idEstudiante            = CASE WHEN @estadoResultado = 1 OR @devolverPersona = 1 THEN @idEstudianteResultado ELSE NULL END,
        esUsuarioNuevo          = CASE WHEN @estadoResultado = 1 OR @devolverPersona = 1 THEN @esUsuarioNuevo ELSE NULL END,
        esEstudianteNuevo       = CASE WHEN @estadoResultado = 1 OR @devolverPersona = 1 THEN @esEstudianteNuevo ELSE NULL END;
END;
GO
-- >>> schema/stored-procedures/usp_corregir_documento_usuario_interno.sql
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
-- >>> schema/stored-procedures/usp_corregir_identidad_usuario.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_corregir_identidad_usuario (HU159, decision de John 2026-11-05)
--
-- Correccion de los datos de identidad (tipo y numero de documento, nombres y apellidos) por jerarquia. No toca el
-- correo, la contrasena ni el estado. @tipoUsuario elige el registro y quien puede corregirlo:
--   * ESTUDIANTE (@idRegistro = Estudiante.id): los perfiles de IDENTIDAD/PERFILES_CORRECCION_ESTUDIANTE (CULM-001 D.4). El
--     coordinador de un programa al que pertenece el estudiante (EstudiantePrograma -> Programa.coordinador) o el administrador de
--     la institucion de uno de sus programas. Uno fuera de ese ambito (aunque este en un grupo del coordinador) es
--     indistinguible de uno inexistente: GEN_001.
--   * DECANO (@idRegistro = Decano.id): los perfiles de IDENTIDAD/PERFILES_CORRECCION_DECANO; el administrador de la institucion
--     de sus facultades.
--   (Coordinador y docente se corrigen en sus SP de edicion: usp_actualizar_coordinador y
--   usp_actualizar_docente_programa. El administrador no se corrige por la app.)
--   * El motivo es obligatorio (1..500 caracteres, sin espacios extremos): IDE_001.
--   * La correccion la hace el nucleo comun usp_corregir_identidad_usuario_interno: nombres (VAL_003, VAL_004),
--     documento (usp_corregir_documento_usuario_interno: IDE_003 si esta apagado, VAL_001, ERR_UNICIDAD_DOCUMENTO) y
--     auditoria CORREGIR_IDENTIDAD_<TIPO> con el motivo y los valores anteriores y nuevos (visible en HU172).
--     El documento es el username del proveedor de identidad: el backend lo sincroniza despues de confirmar en DB.
-- Resultset: MUTATION_COMMAND_RESULTSET (4 columnas canonicas) + idUsuario, correo y numeroIdentificacion
-- (nulos si falla) para la sincronizacion de la cuenta de identidad.
-- Codigos: GEN_002 ejecutor nulo, IDE_001 motivo, GEN_001 registro fuera del ambito, IDE_002 exito.
-- SKILLS-BD lote 3 (2026-11-25): el ambito se lee en vistas uv_* (la fila del usuario sigue bloqueada en la tabla), IF con
-- BEGIN/END y los datos devueltos salen de uv_usuario; mismo comportamiento.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_corregir_identidad_usuario]
(
    @tipoUsuario             VARCHAR(20),
    @idRegistro              UNIQUEIDENTIFIER,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50) = NULL,
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50) = NULL,
    @motivo                  NVARCHAR(MAX),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idRegistroDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idRegistro, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @esDecano                 BIT = CASE WHEN @tipoUsuario = 'DECANO' THEN 1 ELSE 0 END;
    -- Perfiles que pueden corregir cada tipo de registro, desde parametros (CULM-001 D.4, OBS-6): lista separada por comas;
    -- NULL => tipo no soportado, lo rechaza el paso 3. El ambito de cada perfil se evalua por datos, sin nombrar perfiles.
    DECLARE @perfilRequerido          VARCHAR(200) = NULLIF(TRIM(CASE @tipoUsuario
                                          WHEN 'ESTUDIANTE' THEN dbo.ufn_obtener_parametro('IDENTIDAD', 'PERFILES_CORRECCION_ESTUDIANTE')
                                          WHEN 'DECANO' THEN dbo.ufn_obtener_parametro('IDENTIDAD', 'PERFILES_CORRECCION_DECANO') END), '');
    DECLARE @tipoRecurso              VARCHAR(120) = CASE WHEN @esDecano = 1 THEN 'Decano' ELSE 'Estudiante' END;
    DECLARE @accionAuditoria          VARCHAR(120) = CASE WHEN @esDecano = 1 THEN 'CORREGIR_IDENTIDAD_DECANO' ELSE 'CORREGIR_IDENTIDAD_ESTUDIANTE' END;
    DECLARE @rutaAuditoria            NVARCHAR(240) = CASE WHEN @esDecano = 1 THEN N'/api/v1/admin/decanos/{id}/identidad' ELSE N'/api/v1/coordinador/estudiantes/{idEstudiante}/identidad' END;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @motivoNormalizado        NVARCHAR(MAX) = NULLIF(TRIM(@motivo), N'');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @codigoRechazo           VARCHAR(100);

    DECLARE @idUsuarioRegistro       UNIQUEIDENTIFIER;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    -- Solo se hace ROLLBACK si hubo escritura: un rechazo de negocio antes de escribir no lo necesita, y SQL Server
    -- prohibe ROLLBACK dentro de INSERT ... EXEC (3915), que es como se consume este SP en las pruebas.
    DECLARE @mutacionRealizada          BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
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

        -- PASO 3: tipo soportado (un perfil vacio pasaria el RBAC) y RBAC por Perfil.codigo (IDENTIDAD/PERFILES_CORRECCION_*: CD,AD para un
        -- estudiante, AD para un decano)
        IF @estadoResultado = 1 AND @perfilRequerido IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001', @p_param1 = 'tipoUsuario',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = @perfilRequerido,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Motivo obligatorio (IDE_001)
        IF @estadoResultado = 1 AND (@motivoNormalizado IS NULL OR LEN(@motivoNormalizado) > 500)
        BEGIN
            SET @codigoRechazo = 'IDE_001';
        END

        -- PASO 5: Ambito y escritura dentro de una transaccion (propia o savepoint si el llamador ya tiene una)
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
                SAVE TRANSACTION sp_corregir_identidad_usuario;
                SET @savepointCreado = 1;
            END

            -- Ambito por jerarquia: la fila del usuario se lee con bloqueo en la tabla; el ambito, en las vistas uv_*.
            SELECT @idUsuarioRegistro = u.id
            FROM dbo.Usuario u WITH (UPDLOCK, HOLDLOCK)
            WHERE (@esDecano = 0 AND (EXISTS (
                      -- Ambito del coordinador: estudiante de un programa que el ejecutor coordina
                      SELECT 1
                      FROM dbo.uv_estudiante_identidad e
                      INNER JOIN dbo.uv_estudiante_programa ep ON ep.idEstudiante = e.id
                      INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                      INNER JOIN dbo.uv_coordinador_identidad c ON c.id = p.idCoordinador
                      WHERE e.id = @idRegistroDefecto AND e.idUsuario = u.id AND c.idUsuario = @idUsuarioEjecutorDefecto)
                  OR EXISTS (
                      -- Ambito del administrador: estudiante de un programa de la institucion del ejecutor
                      SELECT 1
                      FROM dbo.uv_estudiante_identidad e
                      INNER JOIN dbo.uv_estudiante_programa ep ON ep.idEstudiante = e.id
                      INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                      INNER JOIN dbo.uv_administrador a ON a.idInstitucion = p.idInstitucion
                      WHERE e.id = @idRegistroDefecto AND e.idUsuario = u.id AND a.idUsuario = @idUsuarioEjecutorDefecto)))
               OR (@esDecano = 1 AND EXISTS (
                      SELECT 1
                      FROM dbo.uv_decano_identidad d
                      INNER JOIN dbo.uv_administrador a ON a.idUsuario = @idUsuarioEjecutorDefecto
                      WHERE d.id = @idRegistroDefecto AND d.idUsuario = u.id
                        AND NOT EXISTS (SELECT 1 FROM dbo.uv_facultad f WHERE f.idDecano = d.id AND f.idInstitucion <> a.idInstitucion)));

            IF @idUsuarioRegistro IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = @tipoRecurso,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            IF @estadoResultado = 1
            BEGIN
                -- Los rechazos del nucleo ocurren antes de escribir; un error del motor condena la transaccion (XACT_ABORT).
                EXEC dbo.usp_corregir_identidad_usuario_interno
                    @idUsuario = @idUsuarioRegistro,
                    @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                    @numeroIdentificacion = @numeroIdentificacion,
                    @primerNombre = @primerNombre,
                    @segundoNombre = @segundoNombre,
                    @primerApellido = @primerApellido,
                    @segundoApellido = @segundoApellido,
                    @motivo = @motivoNormalizado,
                    @accionAuditoria = @accionAuditoria,
                    @tipoRecurso = @tipoRecurso,
                    @idRecurso = @idRegistroDefecto,
                    @rutaAuditoria = @rutaAuditoria,
                    @idUsuarioEjecutor = @idUsuarioEjecutorDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
                SET @mutacionRealizada = @estadoResultado;
            END

            -- Cierre de la transaccion respetando el ownership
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
                    ROLLBACK TRANSACTION sp_corregir_identidad_usuario;
                END
            END
        END

        -- PASO 6: Traducir el codigo de rechazo a su mensaje de catalogo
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
            ROLLBACK TRANSACTION sp_corregir_identidad_usuario;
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

    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idUsuario               = CASE WHEN @estadoResultado = 1 THEN @idUsuarioRegistro ELSE NULL END,
        correo                  = (SELECT u.correo FROM dbo.uv_usuario u WHERE @estadoResultado = 1 AND u.id = @idUsuarioRegistro),
        numeroIdentificacion    = (SELECT u.numeroIdentificacion FROM dbo.uv_usuario u
                                   WHERE @estadoResultado = 1 AND u.id = @idUsuarioRegistro);
END;
GO
-- >>> schema/stored-procedures/usp_corregir_identidad_usuario_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_corregir_identidad_usuario_interno (HU159, decision de John 2026-11-05)
--
-- Nucleo comun de la correccion de identidad (nombres, apellidos y documento) de un usuario cuya jerarquia ya valido
-- la fachada (decano por el administrador, estudiante por el coordinador de su programa):
--   0. valida el documento sin escribir (un rechazo no necesita ROLLBACK);
--   1. instantanea de los valores anteriores (ufn_obtener_identidad_usuario_json);
--   2. nombres y apellidos con usp_actualizar_datos_usuario_interno (el correo se conserva);
--   3. documento con usp_corregir_documento_usuario_interno (aislado; apagable por parametro);
--   4. auditoria con el motivo y los valores anteriores y nuevos (usp_registrar_auditoria_identidad_interno).
-- El motivo lo valida la fachada (obligatorio siempre en este flujo). Sin transaccion propia.
-- SKILLS-BD lote 3 (2026-11-25): PASO n, TRY/CATCH (SYS_001; con transaccion abierta relanza el error para que el duenio la
-- revierta, como antes), lectura del correo desde uv_usuario_autenticacion y correlacion por defecto; mismo comportamiento.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_corregir_identidad_usuario_interno]
(
    @idUsuario               UNIQUEIDENTIFIER,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @motivo                  NVARCHAR(500),
    @accionAuditoria         VARCHAR(120),
    @tipoRecurso             VARCHAR(120),
    @idRecurso               UNIQUEIDENTIFIER,
    @rutaAuditoria           NVARCHAR(240),
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @identidadAnterior       NVARCHAR(MAX) = dbo.ufn_obtener_identidad_usuario_json(@idUsuario);
    DECLARE @correoActual            NVARCHAR(100) = (SELECT u.correo FROM dbo.uv_usuario_autenticacion u WHERE u.idUsuario = @idUsuario);
    DECLARE @documentoCambiado       BIT = 0;
    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete del nucleo interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
BEGIN
    SET NOCOUNT ON;

    -- PASO 1: respuesta inicial
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;

    BEGIN TRY
        -- PASO 2: validar el documento sin escribir (un rechazo no necesita ROLLBACK)
        EXEC dbo.usp_corregir_documento_usuario_interno
            @idUsuario = @idUsuario,
            @idTipoIdIdentificacion = @idTipoIdIdentificacion,
            @numeroIdentificacion = @numeroIdentificacion,
            @motivo = @motivo,
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT,
            @documentoCambiado = @documentoCambiado OUTPUT,
            @soloValidar = 1;

        -- PASO 3: nombres y apellidos (el correo se conserva)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_actualizar_datos_usuario_interno
                @idUsuario = @idUsuario,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correoActual,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: documento
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_corregir_documento_usuario_interno
                @idUsuario = @idUsuario,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @numeroIdentificacion = @numeroIdentificacion,
                @motivo = @motivo,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @documentoCambiado = @documentoCambiado OUTPUT;
        END

        -- PASO 5: auditoria con el motivo y los valores anteriores y nuevos; su fallo aborta (THROW 52531)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_registrar_auditoria_identidad_interno
                @idUsuario = @idUsuario,
                @identidadAnterior = @identidadAnterior,
                @motivo = @motivo,
                @accion = @accionAuditoria,
                @tipoRecurso = @tipoRecurso,
                @idRecurso = @idRecurso,
                @ruta = @rutaAuditoria,
                @idUsuarioEjecutor = @idUsuarioEjecutor,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                @estadoResultado = @estadoInterno OUTPUT;
            IF @estadoInterno = 0
            BEGIN
                SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                THROW 52531, @mensajeErrorInterno, 1;
            END

            -- PASO 6: exito (IDE_002)
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'IDE_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END
    END TRY
    BEGIN CATCH
        -- PASO 7: error (SYS_001). Sin transaccion propia: con una transaccion abierta se relanza el error original para que
        -- su duenio la revierta (antes del lote 3 el error salia sin capturar)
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
-- >>> schema/stored-procedures/usp_crear_coordinador.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del CATCH a la cabecera, PASO en el CATCH e IF con BEGIN/END.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_coordinador]
(
    @idCoordinador           UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @idPrograma              UNIQUEIDENTIFIER = NULL,
    @idFacultad              UNIQUEIDENTIFIER,
    @password                NVARCHAR(500),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idCoordinadorDefecto     UNIQUEIDENTIFIER = @idCoordinador;
    DECLARE @idProgramaDefecto        UNIQUEIDENTIFIER = @idPrograma;
    DECLARE @idFacultadDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idFacultad, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');


    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    -- Control de ownership transaccional (ver docs/procedimiento-transacciones)
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Validación de presencia del identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de presencia del ejecutor y perfil RBAC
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

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'DE',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

        END

        -- PASO 2: Validar programa académico consultando uv_programa (cuando se suministra @idPrograma)
        IF @estadoResultado = 1 AND @idProgramaDefecto IS NOT NULL
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM [dbo].[uv_programa] WHERE id = @idProgramaDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'PROG_001',
                    @p_param1 = 'Programa',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2B: Validar existencia de la facultad indicada consultando uv_facultad
        IF @estadoResultado = 1
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM [dbo].[uv_facultad] WHERE id = @idFacultadDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001',
                    @p_param1 = 'Facultad',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2C: Validar que el Programa pertenezca a la Facultad indicada (cuando se suministra @idPrograma)
        IF @estadoResultado = 1 AND @idProgramaDefecto IS NOT NULL
        BEGIN
            IF NOT EXISTS (
                SELECT 1 FROM [dbo].[uv_programa]
                WHERE id = @idProgramaDefecto AND idFacultad = @idFacultadDefecto
            )
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ERR_PROGRAMA_FACULTAD_INCONSISTENTE',
                    @p_param1 = @idProgramaDefecto,
                    @p_param2 = @idFacultadDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2D: Validar titularidad jerárquica sobre la Facultad ya existente y coherente
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idFacultadDefecto,
                @tipoEntidadPadre = 'FACULTAD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2E (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (COO_004 o COO_005) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'COORDINADOR',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2F (E2E F-03): el programa indicado ya tiene un coordinador activo distinto: PROG_009 antes de abrir la transaccion (sin escrituras
        --          ni reversion, apto para INSERT ... EXEC). usp_crear_coordinador_interno repite la comprobacion bajo bloqueo para altas simultaneas.
        IF @estadoResultado = 1 AND @idProgramaDefecto IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.Programa p
                       INNER JOIN dbo.uv_coordinador_identidad ci ON ci.id = p.coordinador
                       WHERE p.id = @idProgramaDefecto AND ci.estaActivoRolCoordinador = 1
                         AND (@idPersonaExistente IS NULL OR ci.idUsuario <> @idPersonaExistente))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_009',
                @p_param1 = @idProgramaDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: apertura de transaccion (o savepoint) y delegacion de persona + rol Coordinador al nucleo usp_crear_coordinador_interno (DEC-065 (5))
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
                SAVE TRANSACTION usp_crear_coordinador;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_coordinador_interno
                @idCoordinador = @idCoordinadorDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = @idFacultadDefecto,
                @idPrograma = @idProgramaDefecto,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: Finalización de la transacción respetando ownership (ver docs/procedimiento-transacciones)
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
        ELSE IF @savepointCreado = 1
        BEGIN
            IF XACT_STATE() = 1 AND @estadoResultado = 0
            BEGIN
                ROLLBACK TRANSACTION usp_crear_coordinador;
            END
            -- XACT_STATE() = -1 con transacción externa: no es propietaria, no se toca (ver PASO 10 del contrato)
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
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
            ROLLBACK TRANSACTION usp_crear_coordinador;
        END

        -- Transacción externa quedó doomed y no nos pertenece: propagar la excepción original al propietario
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

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_crear_coordinador_con_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_crear_coordinador_con_programa (CULM-001 / DEC-065 (5); HU076, HU121)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la tupla canonica (idCorrelacion, mensajeUsuarioResultado,
-- mensajeTecnicoResultado, estadoResultado) + idCoordinador, idPrograma, nombrePrograma (NULL si estadoResultado = 0).
--
-- El decano registra, en UNA transaccion, a la persona coordinadora y el programa academico que coordinara en su facultad. Las validaciones
-- que no escriben se resuelven ANTES de abrir la transaccion; el resto de la escritura es todo o nada:
--   * RBAC DECANO (SEC_001), ejecutor obligatorio (GEN_002), facultad obligatoria (GEN_002);
--   * titularidad del decano sobre @idFacultad (SEC_002), como usp_crear_programa_academico y usp_crear_coordinador;
--   * facultad existente y activa (GEN_001);
--   * programa: nombre (GEN_002), unico en la facultad (PROG_003), tipo (PROG_004), modalidad y jornada (PROG_006). Son las reglas de
--     usp_validar_programa_academico_interno, que se invoca sin coordinador y cuyo unico rechazo esperado (PROG_005, aun no existe) se descarta;
--   Luego, dentro de la transaccion: usp_crear_coordinador_interno (persona + rol, con la facultad) y usp_insertar_programa_academico_interno
--   (que revalida el programa ya con el coordinador: PROG_005 si ya tiene otro programa). Cualquier error revierte persona, rol y programa.
-- Transaccion propia o SAVE TRANSACTION cuando el llamador ya tiene una.
-- ============================================================================
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_coordinador_con_programa]
(
    @idCoordinador          UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20),
    @primerNombre           NVARCHAR(50),
    @segundoNombre          NVARCHAR(50),
    @primerApellido         NVARCHAR(50),
    @segundoApellido        NVARCHAR(50),
    @correo                 NVARCHAR(100),
    @password               NVARCHAR(500),
    @nombrePrograma         NVARCHAR(100),
    @idTipoPrograma         UNIQUEIDENTIFIER,
    @idModalidad            UNIQUEIDENTIFIER = NULL,
    @idJornada              UNIQUEIDENTIFIER = NULL,
    @idFacultad             UNIQUEIDENTIFIER,
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor      UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idCoordinadorDefecto     UNIQUEIDENTIFIER = @idCoordinador;
    DECLARE @idProgramaNuevo          UNIQUEIDENTIFIER = NEWID();
    DECLARE @nombreProgramaDef        NVARCHAR(100)    = TRIM(@nombrePrograma);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;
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

        -- PASO 2: ejecutor obligatorio y perfil DECANO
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

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'DE',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: facultad obligatoria y titularidad del decano sobre ella
        IF @estadoResultado = 1 AND @idFacultad IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idFacultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idFacultad,
                @tipoEntidadPadre = 'FACULTAD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_facultad f WHERE f.id = @idFacultad AND f.estaActivaFacultad = 1)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = 'Facultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: reglas del programa (nombre, unicidad, tipo, modalidad, jornada) ANTES de crear la persona. Sin coordinador el validador termina
        -- siempre en PROG_005; ese unico rechazo es el esperado y se descarta, cualquier otro es el error real.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_programa_academico_interno
                @idPrograma = NULL,
                @idFacultad = @idFacultad,
                @nombre = @nombreProgramaDef,
                @idTipoPrograma = @idTipoPrograma,
                @idCoordinador = NULL,
                @idModalidad = @idModalidad,
                @idJornada = @idJornada,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 0 AND @mensajeTecnicoResultado LIKE N'DBCODE=PROG[_]005|%'
            BEGIN
                SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
                SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
                SET @estadoResultado = 1;
            END
        END

        -- PASO 4.5 (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (COO_004 o COO_005) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'COORDINADOR',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: transaccion unica (propia o savepoint): persona + rol Coordinador (con la facultad) y despues el programa con ese coordinador
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION svp_crear_coord_programa;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_coordinador_interno
                @idCoordinador = @idCoordinadorDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = @idFacultad,
                @idPrograma = NULL,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_insertar_programa_academico_interno
                    @idPrograma = @idProgramaNuevo,
                    @idFacultad = @idFacultad,
                    @nombre = @nombreProgramaDef,
                    @idTipoPrograma = @idTipoPrograma,
                    @idCoordinador = @idCoordinadorDefecto,
                    @idModalidad = @idModalidad,
                    @idJornada = @idJornada,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Coordinador y programa',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' IdCoordinador: ', @idCoordinadorDefecto, ' IdPrograma: ', @idProgramaNuevo, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- Cierre respetando el ownership: un fallo tras abrir la transaccion revierte persona, rol y programa
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1
                BEGIN
                    IF @estadoResultado = 1
                        COMMIT TRANSACTION;
                    ELSE
                        ROLLBACK TRANSACTION;
                END
                ELSE IF XACT_STATE() = -1
                    ROLLBACK TRANSACTION;
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND XACT_STATE() = 1 AND @estadoResultado = 0
                ROLLBACK TRANSACTION svp_crear_coord_programa;
        END
    END TRY
    BEGIN CATCH
        SET @estadoTransaccionCatch = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
                ROLLBACK TRANSACTION;
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
            ROLLBACK TRANSACTION svp_crear_coord_programa;

        -- Transaccion externa condenada que no nos pertenece: se propaga al propietario
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
            THROW;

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
        estadoResultado         = @estadoResultado,
        idCoordinador           = CASE WHEN @estadoResultado = 1 THEN @idCoordinadorDefecto ELSE NULL END,
        idPrograma              = CASE WHEN @estadoResultado = 1 THEN @idProgramaNuevo ELSE NULL END,
        nombrePrograma          = CASE WHEN @estadoResultado = 1 THEN @nombreProgramaDef ELSE NULL END;
END;
GO
-- >>> schema/stored-procedures/usp_crear_coordinador_interno.sql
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
-- >>> schema/stored-procedures/usp_crear_decano.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 D.9-a (F-ADM-024): DEC_020 si la persona ya es decano activo (sobre la firma con @idTipoIdIdentificacion de D.5).
-- FIX-CIERRE-001: la facultad se resuelve por id o por nombre exacto (sin LIKE); una facultad indicada que no existe -> FAC_001 sin crear nada;
-- sin facultad (id y nombre nulos o vacios) se crea el decano sin facultad (HU178).
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del cuerpo a la cabecera, PASO en el CATCH, IF con BEGIN/END, IIF en lugar de COALESCE y
-- estado del rol por uv_decano_rol (antes, la tabla).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_decano]
(
    @idDecano               UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @idFacultad              UNIQUEIDENTIFIER = NULL,
    @nombreFacultad          NVARCHAR(150)    = NULL,
    @password                NVARCHAR(500),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idDecanoDefecto          UNIQUEIDENTIFIER = @idDecano;
    DECLARE @idFacultadDefecto        UNIQUEIDENTIFIER = @idFacultad;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreFacultadDef        NVARCHAR(150)    = TRIM(@nombreFacultad);


    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    -- Control de ownership transaccional (ver docs/procedimiento-transacciones)
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @facultadIndicada           NVARCHAR(150);
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Validación de presencia del identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de perfil RBAC del usuario ejecutor si es suministrado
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

        -- PASO 2 (FIX-CIERRE-001): la facultad destino se resuelve solo por identificador o por nombre EXACTO (sin distinguir mayusculas ni
        -- espacios extremos). Antes el nombre coincidia por LIKE '%x%' y se tomaba la primera facultad alfabetica. Si se indica una facultad
        -- (id o nombre) y no existe -> FAC_001 y no se crea nada; si no se indica ninguna, el decano se crea sin facultad (HU178). Se decide
        -- ANTES de abrir la transaccion: el rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC.
        IF @estadoResultado = 1 AND @idFacultadDefecto IS NULL AND @nombreFacultadDef IS NOT NULL AND @nombreFacultadDef <> ''
        BEGIN
            SELECT TOP 1 @idFacultadDefecto = id
            FROM [dbo].[uv_facultad]
            WHERE LOWER(TRIM(nombreFacultad)) = LOWER(@nombreFacultadDef)
            ORDER BY id ASC;
        END

        IF @estadoResultado = 1
           AND (@idFacultad IS NOT NULL OR (@nombreFacultadDef IS NOT NULL AND @nombreFacultadDef <> ''))
           AND (@idFacultadDefecto IS NULL OR NOT EXISTS (SELECT 1 FROM [dbo].[uv_facultad] WHERE id = @idFacultadDefecto))
        BEGIN
            SET @facultadIndicada = IIF(@idFacultad IS NULL, @nombreFacultadDef, CONVERT(NVARCHAR(36), @idFacultad));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_001',
                @p_param1 = @facultadIndicada,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2.5 (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (DEC_020 o DEC_021) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'DECANO',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.6 (E2E F-02): la facultad indicada ya tiene un titular activo distinto: FAC_003 antes de abrir la transaccion (sin escrituras ni
        --          reversion, apto para INSERT ... EXEC). usp_crear_decano_interno repite la comprobacion bajo bloqueo para las altas simultaneas.
        IF @estadoResultado = 1 AND @idFacultadDefecto IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.Facultad f
                       INNER JOIN dbo.uv_decano_rol d ON d.id = f.decano
                       WHERE f.id = @idFacultadDefecto AND d.estaActivoRolDecano = 1
                         AND (@idPersonaExistente IS NULL OR d.idUsuario <> @idPersonaExistente))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_003',
                @p_param1 = @idFacultadDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: apertura de transaccion (o savepoint) y delegacion de persona + rol Decano al nucleo usp_crear_decano_interno (DEC-065 (5))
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
                SAVE TRANSACTION usp_crear_decano;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_decano_interno
                @idDecano = @idDecanoDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = @idFacultadDefecto,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: Finalización de la transacción respetando ownership (ver docs/procedimiento-transacciones)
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
        ELSE IF @savepointCreado = 1
        BEGIN
            IF XACT_STATE() = 1 AND @estadoResultado = 0
            BEGIN
                ROLLBACK TRANSACTION usp_crear_decano;
            END
            -- XACT_STATE() = -1 con transacción externa: no es propietaria, no se toca (ver PASO 10 del contrato)
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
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
            ROLLBACK TRANSACTION usp_crear_decano;
        END

        -- Transacción externa quedó doomed y no nos pertenece: propagar la excepción original al propietario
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

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_crear_decano_con_facultad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_crear_decano_con_facultad (CULM-001 / DEC-065 (5); HU116, F-ADM-024)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la tupla canonica (idCorrelacion, mensajeUsuarioResultado,
-- mensajeTecnicoResultado, estadoResultado) + idDecano, idFacultad, nombreFacultad (NULL si estadoResultado = 0).
--
-- El administrador registra, en UNA transaccion, a la persona decano y la facultad que titulara. Las validaciones de la facultad y del decano
-- (que no escriben) se resuelven ANTES de abrir la transaccion; el resto de la escritura es todo o nada:
--   * RBAC ADMINISTRADOR (SEC_001), igual que usp_crear_decano y usp_crear_facultad; ejecutor obligatorio (GEN_002);
--   * nombre de la facultad de 3 a 50 caracteres (GEN_002) y unico (GEN_003), como usp_crear_facultad;
--   * institucion existente (GEN_001); si se omite, la primera activa (misma regla de usp_crear_facultad);
--   * la persona no puede ser ya decano activo (DEC_020).
--   Luego, dentro de la transaccion: usp_crear_decano_interno (persona + rol) y usp_crear_facultad_interno (con ese decano). Cualquier error
--   revierte persona, rol y facultad: no queda ninguna persona huerfana.
-- @codigoFacultad se acepta por compatibilidad con el formulario; dbo.Facultad no tiene columna de codigo, de modo que no se persiste.
-- Transaccion propia o SAVE TRANSACTION cuando el llamador ya tiene una.
-- ============================================================================
-- SKILLS-BD lote 4 (2026-11-25): rol de decano por uv_decano_rol (antes, la tabla) e IF con BEGIN/END; mismo comportamiento.
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_decano_con_facultad]
(
    @idDecano               UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20),
    @primerNombre           NVARCHAR(50),
    @segundoNombre          NVARCHAR(50),
    @primerApellido         NVARCHAR(50),
    @segundoApellido        NVARCHAR(50),
    @correo                 NVARCHAR(100),
    @password               NVARCHAR(500),
    @nombreFacultad         NVARCHAR(150),
    @codigoFacultad         NVARCHAR(20)     = NULL,
    @idInstitucion          UNIQUEIDENTIFIER,
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor      UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucionDefecto     UNIQUEIDENTIFIER = @idInstitucion;
    DECLARE @idDecanoDefecto          UNIQUEIDENTIFIER = @idDecano;
    DECLARE @idFacultadNueva          UNIQUEIDENTIFIER = NEWID();
    DECLARE @nombreFacultadDef        NVARCHAR(150)    = TRIM(@nombreFacultad);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;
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

        -- PASO 2: ejecutor obligatorio y perfil ADMINISTRADOR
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

        -- PASO 3: institucion por defecto (primera activa), igual que usp_crear_facultad
        IF @estadoResultado = 1 AND @idInstitucionDefecto IS NULL
        BEGIN
            SELECT TOP 1 @idInstitucionDefecto = id
            FROM dbo.uv_institucion
            WHERE estaActivaInstitucion = 1
            ORDER BY id ASC;
        END

        -- PASO 4: validaciones de la facultad (mismos codigos que usp_crear_facultad), ANTES de crear la persona
        IF @estadoResultado = 1 AND (@nombreFacultadDef IS NULL OR LEN(@nombreFacultadDef) < 3 OR LEN(@nombreFacultadDef) > 50)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Nombre de Facultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Longitud invalida (3-50). Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE nombreFacultad = @nombreFacultadDef COLLATE Latin1_General_100_CI_AI)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003',
                @p_param1 = 'Facultad',
                @p_param2 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Conflicto de unicidad para nombre: ', @nombreFacultadDef, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@idInstitucionDefecto IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_institucion WHERE id = @idInstitucionDefecto))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = 'Institucion',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5 (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (DEC_020 o DEC_021) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'DECANO',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 6: transaccion unica (propia o savepoint): persona + rol Decano y despues la facultad con ese decano
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION svp_crear_decano_facultad;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_decano_interno
                @idDecano = @idDecanoDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = NULL,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_crear_facultad_interno
                    @id = @idFacultadNueva,
                    @nombre = @nombreFacultadDef,
                    @idInstitucion = @idInstitucionDefecto,
                    @idDecano = @idDecanoDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Decano y facultad',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' IdDecano: ', @idDecanoDefecto, ' IdFacultad: ', @idFacultadNueva, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- Cierre respetando el ownership: un fallo tras abrir la transaccion revierte persona, rol y facultad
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
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND XACT_STATE() = 1 AND @estadoResultado = 0
            BEGIN
                ROLLBACK TRANSACTION svp_crear_decano_facultad;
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
            ROLLBACK TRANSACTION svp_crear_decano_facultad;
        END

        -- Transaccion externa condenada que no nos pertenece: se propaga al propietario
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
        estadoResultado         = @estadoResultado,
        idDecano                = IIF(@estadoResultado = 1, @idDecanoDefecto, NULL),
        idFacultad              = IIF(@estadoResultado = 1, @idFacultadNueva, NULL),
        nombreFacultad          = IIF(@estadoResultado = 1, @nombreFacultadDef, NULL);
END;
GO
-- >>> schema/stored-procedures/usp_crear_decano_interno.sql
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
-- >>> schema/stored-procedures/usp_matricular_por_token_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU176B: nucleo interno de la matricula atomica por token o PIN de una ventana ACTIVA. Lo invocan las fachadas
-- usp_matricular_estudiante_por_token (autenticado) y usp_registrar_estudiante_por_token_publico (publico). NO se concede
-- EXECUTE al rol de runtime. CONTRACT A2.
--   * @idUsuarioAutenticado NO NULL: modo autenticado: RBAC ESTUDIANTE; el estudiante es el de ese usuario.
--   * @idUsuarioAutenticado NULL: modo publico: crea Usuario (ACTIVO, correoConfirmado = 0) y Estudiante; el correo debe ser
--     institucional (IDENT-001: VCE_001, se evalua ANTES de revisar si la cuenta existe). H-40 (anti-enumeracion): un documento o correo ya
--     existentes NO se rechazan: el SP responde exito sin escribir nada (sin cuenta ni matricula ni totalMatriculas) y devuelve el idUsuario
--     del titular con idEstudiante NULL; el backend responde igual que un alta nueva y avisa por correo al titular de la cuenta.
--   * Revision final P3: un estudiante existente con programas se matricula solo con un programa comun con el grupo (EST_010, EST_011, MQR_008).
--   * Reglas de HU050 via usp_registrar_estudiante_en_grupo_interno (cupo, cruce, duplicado, programa). El estado de la
--     matricula es el parametro MATRICULA_QR/ESTADO_MATRICULA (sin literal quemado), validado ANTES de escribir.
--   * Atomico: la expiracion perezosa de la ventana persiste; el trabajo de negocio se revierte hasta su savepoint ante
--     cualquier falla posterior a la escritura.
-- SKILLS-BD lote 2 (2026-11-25): antes usp_internal_matricular_por_token (renombrado, D3); llama a los nucleos renombrados
-- con el triplete OUTPUT. El cuerpo se corrige en su lote de dominio.
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del cuerpo a la cabecera, PASO n, IF con BEGIN/END, CASE en lugar de COALESCE y lecturas sin
-- bloqueo de estudiante, usuario, matricula, programas y ventana por vistas uv_* (antes, las tablas); el token se resuelve en el
-- nucleo (E7) y el UPDATE del contador sigue en la tabla.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_matricular_por_token_interno]
(
    @idCorrelacion            UNIQUEIDENTIFIER,
    @tokenHash                VARBINARY(32),
    @pin                      NCHAR(6),
    @idUsuarioAutenticado     UNIQUEIDENTIFIER,
    @idTipoIdentificacion     UNIQUEIDENTIFIER,
    @numeroIdentificacion     NVARCHAR(20),
    @primerNombre             NVARCHAR(50),
    @segundoNombre            NVARCHAR(50),
    @primerApellido           NVARCHAR(50),
    @segundoApellido          NVARCHAR(50),
    @correo                   NVARCHAR(100),
    @password                 NVARCHAR(500),
    @mensajeUsuarioResultado  NVARCHAR(4000)   OUTPUT,
    @mensajeTecnicoResultado  NVARCHAR(4000)   OUTPUT,
    @estadoResultado          BIT              OUTPUT,
    @idEstudianteResultado    UNIQUEIDENTIFIER OUTPUT,
    @idUsuarioResultado       UNIQUEIDENTIFIER OUTPUT,
    @idGrupoResultado         UNIQUEIDENTIFIER OUTPUT,
    -- DEC-078: programa que elige el estudiante en un grupo compartido (uno de ufn_programas_grupo; EST_006 si es ajeno).
    @idProgramaElegido        UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

    DECLARE @idVentana        UNIQUEIDENTIFIER;
    DECLARE @idGrupo          UNIQUEIDENTIFIER;
    DECLARE @idDocenteEmisor  UNIQUEIDENTIFIER;
    DECLARE @codigoRechazo    VARCHAR(20) = NULL;
    DECLARE @parametroRechazo NVARCHAR(255) = NULL;

    DECLARE @idUsuarioTarget    UNIQUEIDENTIFIER = NULL;
    DECLARE @idUsuarioExistente UNIQUEIDENTIFIER = NULL;
    DECLARE @idEstudianteTarget UNIQUEIDENTIFIER = NULL;
    DECLARE @correoNormalizado  NVARCHAR(100)    = LOWER(TRIM(@correo));
    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete del nucleo interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
    DECLARE @codigoMatricula         NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA_QR', 'ESTADO_MATRICULA') AS NVARCHAR(10));
    DECLARE @programaVentana         UNIQUEIDENTIFIER;
    DECLARE @programasComunes        INT;
    DECLARE @estadoTransaccionCatch  INT;
BEGIN
    SET NOCOUNT ON;
    -- TD-006: el numero de identificacion es texto; se normaliza (recortar y mayusculas) antes de buscar o comparar
    SET @numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion);
    SET XACT_ABORT ON;   -- AUD-BD M-6: un error no capturado condena la transaccion; el CATCH ya maneja XACT_STATE() = -1 (THROW si no es propia)

    -- PASO 0: inicializacion de las salidas
    SELECT @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
           @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
           @estadoResultado = 1,
           @idEstudianteResultado = NULL, @idUsuarioResultado = NULL, @idGrupoResultado = NULL;

    BEGIN TRY
        -- PASO 0.1: transaccion propia o savepoint
        SET @conteoTransaccionesInicial = @@TRANCOUNT;
        IF @conteoTransaccionesInicial = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @transaccionPropia = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION sp_hu176b_matricular;
            SET @savepointCreado = 1;
        END

        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: resolver la ventana (UPDLOCK). Puede escribir solo la expiracion perezosa.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_resolver_token_matricula_interno
                @tokenHash = @tokenHash, @pin = @pin, @idCorrelacion = @idCorrelacionDefecto,
                @idVentana = @idVentana OUTPUT, @idGrupo = @idGrupo OUTPUT,
                @idDocenteEmisor = @idDocenteEmisor OUTPUT, @codigoRechazo = @codigoRechazo OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                @estadoResultado = @estadoInterno OUTPUT;
            IF @estadoInterno = 0
            BEGIN
                SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                THROW 52526, @mensajeErrorInterno, 1;
            END
        END

        -- PASO 3: validaciones sin escritura
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND @idUsuarioAutenticado IS NOT NULL
        BEGIN
            -- Modo autenticado: el usuario debe ser un ESTUDIANTE
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioAutenticado,
                @codigoPerfilRequerido = 'ES',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 1
            BEGIN
                SET @idUsuarioTarget = @idUsuarioAutenticado;
                SELECT TOP 1 @idEstudianteTarget = e.id FROM dbo.uv_estudiante_identidad e WHERE e.idUsuario = @idUsuarioAutenticado;

                IF @idEstudianteTarget IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'GEN_001', @p_param1 = 'Estudiante',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END
        END
        ELSE IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            -- Modo publico: datos obligatorios
            IF @idTipoIdentificacion IS NULL OR @numeroIdentificacion IS NULL OR @primerNombre IS NULL
               OR @primerApellido IS NULL OR @correoNormalizado IS NULL OR @correoNormalizado = N''
            BEGIN
                SET @codigoRechazo = 'GEN_002';
                SET @parametroRechazo = N'datos de registro';
            END
            -- IDENT-001: el correo de un alta nueva debe ser institucional (antes de mirar si la persona existe, para no revelar cuentas)
            ELSE IF dbo.ufn_correo_cumple_dominio_institucional(@correo, dbo.ufn_obtener_parametro('REGISTRO', 'DOMINIO_CORREO_ESTUDIANTE')) = 0
            BEGIN
                SET @codigoRechazo = 'VCE_001';
                SET @parametroRechazo = CAST(dbo.ufn_obtener_parametro('REGISTRO', 'DOMINIO_CORREO_ESTUDIANTE') AS NVARCHAR(255));
            END
            -- H-40: persona ya registrada (documento o correo): no es un rechazo; se identifica al titular (el documento manda sobre el correo)
            ELSE
            BEGIN
                SELECT TOP 1 @idUsuarioExistente = u.id
                FROM dbo.uv_usuario u
                WHERE u.correo = @correoNormalizado
                   OR (u.idTipoIdentificacion = @idTipoIdentificacion AND u.numeroIdentificacion = @numeroIdentificacion)
                ORDER BY CASE WHEN u.idTipoIdentificacion = @idTipoIdentificacion AND u.numeroIdentificacion = @numeroIdentificacion THEN 0 ELSE 1 END;
            END
        END

        -- PASO 3.1: ya matriculado (solo se puede evaluar con estudiante conocido: modo autenticado)
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND @idEstudianteTarget IS NOT NULL
           AND EXISTS (
                SELECT 1
                FROM dbo.uv_estudiante_grupo_registro eg
                INNER JOIN dbo.uv_estado_estudiante_grupo es ON es.id = eg.idEstado
                WHERE eg.idEstudiante = @idEstudianteTarget AND eg.idGrupo = @idGrupo AND es.codigo = @codigoMatricula
           )
        BEGIN
            SET @codigoRechazo = 'MQR_004';
        END

        -- PASO 3.2 (DEC-078): el programa de la ventana (si el docente lo fijo) o el que eligio el estudiante.
        SET @programaVentana = (SELECT t.idProgramaPorDefecto FROM dbo.uv_token_matricula_grupo_registro t WHERE t.id = @idVentana);
        SET @programaVentana = CASE WHEN @programaVentana IS NULL THEN @idProgramaElegido ELSE @programaVentana END;
        -- DEC-078: un programa elegido que no es del grupo se rechaza antes de crear usuario o matricula (EST_006).
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND @programaVentana IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo(@idGrupo) pg WHERE pg.idPrograma = @programaVentana)
        BEGIN
            SET @codigoRechazo = 'EST_006';
        END
        -- Revision final P3 (decision 2026-11-22, igual que la matricula manual BD-4): un estudiante EXISTENTE con vinculos en EstudiantePrograma solo se
        -- matricula con un programa comun con el grupo. Ninguno comun: EST_010; programa de la ventana o elegido que no es suyo: EST_011; un unico programa
        -- comun y ninguno fijado: se usa ese; varios y ninguno fijado: MQR_008. Nunca se crea un vinculo nuevo a quien ya tiene programas (usp_asegurar_estudiante_programa_grupo_interno
        -- devuelve el existente). Estudiante nuevo o sin ningun vinculo: sin cambio (elige entre los programas del grupo).
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND @idEstudianteTarget IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa_registro ep WHERE ep.idEstudiante = @idEstudianteTarget)
        BEGIN
            SET @programasComunes = (SELECT COUNT(*) FROM dbo.uv_estudiante_programa_registro ep
                                     INNER JOIN dbo.ufn_programas_grupo(@idGrupo) pg ON pg.idPrograma = ep.idPrograma
                                     WHERE ep.idEstudiante = @idEstudianteTarget);
            IF @programasComunes = 0
            BEGIN
                SET @codigoRechazo = 'EST_010';
            END
            ELSE IF @programaVentana IS NOT NULL
                AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa_registro ep WHERE ep.idEstudiante = @idEstudianteTarget AND ep.idPrograma = @programaVentana)
            BEGIN
                SET @codigoRechazo = 'EST_011';
            END
            ELSE IF @programaVentana IS NULL AND @programasComunes = 1
            BEGIN
                SELECT @programaVentana = ep.idPrograma FROM dbo.uv_estudiante_programa_registro ep
                INNER JOIN dbo.ufn_programas_grupo(@idGrupo) pg ON pg.idPrograma = ep.idPrograma
                WHERE ep.idEstudiante = @idEstudianteTarget;
            END
            ELSE IF @programaVentana IS NULL AND @programasComunes > 1
            BEGIN
                SET @codigoRechazo = 'MQR_008';
            END
        END
        -- CULM-001 B2NM (S3) / DEC-078: grupo multiprograma sin programa (ni de la ventana ni elegido) y sin vinculo previo ->
        -- MQR_008 (el estudiante debe elegir su programa), antes de crear usuario o matricula.
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
           AND (SELECT COUNT(*) FROM dbo.ufn_programas_grupo(@idGrupo)) > 1
           AND @programaVentana IS NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa_registro ep
                           INNER JOIN dbo.ufn_programas_grupo(@idGrupo) pg ON pg.idPrograma = ep.idPrograma
                           WHERE ep.idEstudiante = @idEstudianteTarget)
        BEGIN
            SET @codigoRechazo = 'MQR_008';
        END

        -- PASO 3.3: cupo, antes de crear nada
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            EXEC dbo.usp_validar_cupo_disponible_grupo_interno
                @idGrupo = @idGrupo,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- Estado de matricula configurado y existente, ANTES de escribir (falla rapida: un parametro mal
        -- configurado no debe dejar usuarios a medias; ademas ROLLBACK no es valido bajo INSERT ... EXEC).
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_estado_estudiante_grupo es WHERE es.codigo = UPPER(TRIM(@codigoMatricula)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001', @p_param1 = 'Estado de matricula por QR',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3.4: mensaje del rechazo por catalogo
        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = @parametroRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: escrituras de negocio bajo un savepoint propio (la expiracion perezosa del paso 2 no se revierte).
        -- H-40: con una cuenta existente no se escribe nada.
        IF @estadoResultado = 1 AND @idUsuarioExistente IS NULL
        BEGIN
            SAVE TRANSACTION sp_hu176b_negocio;

            IF @idEstudianteTarget IS NULL
            BEGIN
                EXEC dbo.usp_sincronizar_usuario_interno
                    @idTipoIdIdentificacion = @idTipoIdentificacion,
                    @numeroIdentificacion = @numeroIdentificacion,
                    @primerApellido = @primerApellido,
                    @segundoApellido = @segundoApellido,
                    @primerNombre = @primerNombre,
                    @segundoNombre = @segundoNombre,
                    @correo = @correo,
                    @password = @password,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @estaActivo = 1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;

                IF @estadoResultado = 1
                BEGIN
                    SELECT TOP 1 @idUsuarioTarget = u.id FROM dbo.uv_usuario u WHERE u.correo = @correoNormalizado;
                END

                IF @estadoResultado = 1
                BEGIN
                    EXEC dbo.usp_sincronizar_estudiante_interno
                        @idUsuario = @idUsuarioTarget,
                        @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;

                    IF @estadoResultado = 1
                    BEGIN
                        SELECT TOP 1 @idEstudianteTarget = e.id FROM dbo.uv_estudiante_identidad e WHERE e.idUsuario = @idUsuarioTarget;
                    END
                END
            END

            IF @estadoResultado = 1 AND @idEstudianteTarget IS NOT NULL
            BEGIN
                EXEC dbo.usp_registrar_estudiante_en_grupo_interno
                    @idEstudiante = @idEstudianteTarget,
                    @idGrupo = @idGrupo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @codigoEstado = @codigoMatricula,
                    @idProgramaElegido = @programaVentana,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                UPDATE dbo.TokenMatriculaGrupo SET totalMatriculas = totalMatriculas + 1 WHERE id = @idVentana;
            END
            ELSE IF XACT_STATE() = 1
            BEGIN
                -- Falla despues de escribir: se revierte solo el trabajo de negocio
                ROLLBACK TRANSACTION sp_hu176b_negocio;
                SELECT @idUsuarioTarget = NULL, @idEstudianteTarget = NULL;
            END
        END

        -- PASO 5: cierre de la transaccion propia (confirma tambien la expiracion perezosa)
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
    END TRY
    BEGIN CATCH
        -- PASO 6: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_hu176b_matricular;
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
        SELECT @idUsuarioTarget = NULL, @idEstudianteTarget = NULL;
    END CATCH

    IF @estadoResultado = 1
    BEGIN
        SELECT @idEstudianteResultado = @idEstudianteTarget, @idUsuarioResultado = CASE WHEN @idUsuarioTarget IS NULL THEN @idUsuarioExistente ELSE @idUsuarioTarget END, @idGrupoResultado = @idGrupo;
    END
END;
GO
-- >>> schema/stored-procedures/usp_registrar_estudiante_en_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_registrar_estudiante_en_grupo (HU050, STUDENT-GROUP CANONICAL COMMAND, NON-GOLDEN)
--
-- Matricula manual de un estudiante en un grupo. CULM-001 A.1:
--   * F-COO-004: solo el DOCENTE TITULAR del grupo matricula (perfil DOCENTE y titularidad GRUPO, SEC_001/SEC_002).
--   * BD-4 (2026-11-22): un estudiante existente solo se matricula con un programa comun con el grupo (EST_010, EST_011, EST_006).
--   * DEC-009: una matricula retirada del estudiante en el grupo se reactiva (la misma fila) en el interno.
--   * Atomico (bloqueante 1): SET XACT_ABORT ON; transaccion propia si @@TRANCOUNT = 0, si no savepoint
--     sp_registrar_estudiante_grupo. Las validaciones sin escritura van antes del savepoint de negocio
--     sp_registrar_estudiante_negocio; un rechazo posterior a crear Usuario/Estudiante revierte ese savepoint (sin filas
--     parciales). El resultset canonico va fuera de la transaccion. Firma y resultset sin cambio.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): DECLARE en cabecera, IF con BEGIN/END, lecturas por uv_usuario/uv_estudiante_identidad/uv_tipo_identificacion. Comportamiento sin cambio.
CREATE OR ALTER PROCEDURE [dbo].[usp_registrar_estudiante_en_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @password                NVARCHAR(500),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER = NULL,
    @idPrograma              UNIQUEIDENTIFIER = NULL   -- CULM-001 B2NM: obligatorio solo si el grupo tiene varios programas (EST_005/EST_006)
)
AS
    -- 1. Estandarización e inicialización de variables utilizando funciones de catálogo (Sin ISNULL)
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstudianteResultado    UNIQUEIDENTIFIER;

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @identidadEscrita           BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

    -- Variables de pasos intermedios (declaradas en la cabecera, asignadas en su paso)
    DECLARE @idEstudianteExistente      UNIQUEIDENTIFIER;
    DECLARE @idTipoIdTarget             UNIQUEIDENTIFIER;
    DECLARE @idUsuarioTarget            UNIQUEIDENTIFIER;
    DECLARE @dominioInstitucional       NVARCHAR(255);

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        SET @conteoTransaccionesInicial = @@TRANCOUNT;
        IF @conteoTransaccionesInicial = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @transaccionPropia = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION sp_registrar_estudiante_grupo;
            SET @savepointCreado = 1;
        END

        -- PASO 1: Validación del identificador de correlación obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de perfil RBAC del usuario ejecutor (obligatorio)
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

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'DO',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 1.8: Validar existencia del grupo antes de sincronizar identidad
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_grupo_exista_por_id_interno
                @idGrupo = @idGrupoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 1.85 (CULM-001 A.1, F-COO-004): el ejecutor debe ser el docente titular del grupo (SEC_002).
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idGrupoDefecto,
                @tipoEntidadPadre = 'GRUPO',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 1.9: Validar cupo disponible antes de sincronizar identidad.
        -- usp_validar_grupo_exista_por_id_interno ya no valida cupo (sesiones se pueden programar en grupos llenos);
        -- la matrícula debe rechazarse aquí para no dejar Usuario/Estudiante parciales.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_cupo_disponible_grupo_interno
                @idGrupo = @idGrupoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 1.95 (BD-4): un estudiante que ya existe solo se matricula si comparte un programa con el grupo (EST_010/EST_011/EST_006);
        -- el estudiante nuevo creado en este acto queda vinculado al programa elegido del grupo (sin cambio). Antes de escribir nada.
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idEstudianteExistente = e.id
            FROM dbo.uv_usuario u
            INNER JOIN dbo.uv_estudiante_identidad e ON e.idUsuario = u.id
            WHERE u.correo = LOWER(TRIM(@correo));

            EXEC dbo.usp_validar_programa_comun_estudiante_grupo_interno
                @idEstudiante = @idEstudianteExistente,
                @idGrupo = @idGrupoDefecto,
                @idProgramaElegido = @idPrograma,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2: Sincronización de identidad (Usuario y Estudiante) e inscripción en grupo, bajo el savepoint de negocio
        IF @estadoResultado = 1
        BEGIN
            SAVE TRANSACTION sp_registrar_estudiante_negocio;

            SET @idTipoIdTarget = @idTipoIdIdentificacion;
            IF @idTipoIdTarget IS NULL
            BEGIN
                SELECT TOP 1 @idTipoIdTarget = id FROM dbo.uv_tipo_identificacion WHERE tipoIdentificacion = 'CC';
                IF @idTipoIdTarget IS NULL
                BEGIN
                    SELECT TOP 1 @idTipoIdTarget = id FROM dbo.uv_tipo_identificacion;
                END
            END

            SELECT TOP 1 @idUsuarioTarget = id FROM dbo.uv_usuario WHERE correo = LOWER(TRIM(@correo));

            -- IDENT-001: en un alta nueva (sin usuario con ese correo) el correo debe ser institucional. El dominio es el
            -- parametro REGISTRO/DOMINIO_CORREO_ESTUDIANTE; un usuario existente no se revalida (D5).
            IF @estadoResultado = 1 AND @idUsuarioTarget IS NULL
            BEGIN
                SET @dominioInstitucional = dbo.ufn_obtener_parametro('REGISTRO', 'DOMINIO_CORREO_ESTUDIANTE');
                IF dbo.ufn_correo_cumple_dominio_institucional(@correo, @dominioInstitucional) = 0
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'VCE_001',
                        @p_param1 = @dominioInstitucional,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END

            IF @estadoResultado = 1 AND @idUsuarioTarget IS NULL
            BEGIN
                SET @identidadEscrita = 1;
                EXEC dbo.usp_sincronizar_usuario_interno
                    @idTipoIdIdentificacion = @idTipoIdTarget,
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
                    SELECT TOP 1 @idUsuarioTarget = id FROM dbo.uv_usuario WHERE correo = LOWER(TRIM(@correo));
                END
            END

            IF @estadoResultado = 1 AND @idUsuarioTarget IS NOT NULL
            BEGIN
                SELECT TOP 1 @idEstudianteResultado = id FROM dbo.uv_estudiante_identidad WHERE idUsuario = @idUsuarioTarget;

                IF @idEstudianteResultado IS NULL
                BEGIN
                    SET @identidadEscrita = 1;
                    EXEC dbo.usp_sincronizar_estudiante_interno
                        @idUsuario = @idUsuarioTarget,
                        @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;

                    IF @estadoResultado = 1
                    BEGIN
                        SELECT TOP 1 @idEstudianteResultado = id FROM dbo.uv_estudiante_identidad WHERE idUsuario = @idUsuarioTarget;
                    END
                END
            END

            IF @estadoResultado = 1 AND @idEstudianteResultado IS NOT NULL
            BEGIN
                EXEC dbo.usp_registrar_estudiante_en_grupo_interno
                    @idEstudiante = @idEstudianteResultado,
                    @idGrupo = @idGrupoDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @idProgramaElegido = @idPrograma,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            -- Rechazo despues de crear Usuario/Estudiante: se revierte solo el trabajo de negocio. Sin identidad escrita
            -- no hay nada que revertir (el interno no deja escrituras en sus rechazos de negocio), y se evita un
            -- ROLLBACK innecesario, que SQL Server prohibe bajo INSERT ... EXEC.
            IF @estadoResultado = 0 AND @identidadEscrita = 1 AND XACT_STATE() = 1
            BEGIN
                ROLLBACK TRANSACTION sp_registrar_estudiante_negocio;
            END
        END

        -- Cierre de la transaccion propia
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

    END TRY
    BEGIN CATCH
        SET @estadoTransaccionCatch = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @@TRANCOUNT > 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION sp_registrar_estudiante_grupo;
        END;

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

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_registrar_estudiante_por_token_publico.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU176B: registro PUBLICO de una persona sin cuenta y su matricula con el token o PIN de una ventana ACTIVA. No tiene
-- parametro de ejecutor: la credencial es el token/PIN (excepcion declarada en CONTRACT §2.1 y A2); solo se concede
-- EXECUTE al rol de runtime. Crea Usuario ACTIVO (correoConfirmado = 0), Estudiante y la matricula, de forma atomica.
-- Correo institucional obligatorio (VCE_001). H-40: documento o correo ya registrados NO se rechazan (respuesta neutra: exito con idEstudiante NULL e idUsuario del titular, sin escrituras). Token invalido: MQR_001.
-- Resultset: tupla canonica + idEstudiante, idUsuario, idGrupo (extension documentada, CONTRACT §2.5).
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): flujo publico por token, sin @idUsuarioEjecutor; el nucleo
-- valida el token, su vigencia y su ambito. SKILLS-BD lote 2 (2026-11-25): TRY/CATCH con SYS_001 y PASO n.
CREATE OR ALTER PROCEDURE [dbo].[usp_registrar_estudiante_por_token_publico]
(
    @idCorrelacion         UNIQUEIDENTIFIER,
    @tokenHash             VARBINARY(32)    = NULL,
    @pin                   NCHAR(6)         = NULL,
    @idTipoIdentificacion  UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion  NVARCHAR(20)              = NULL,
    @primerNombre          NVARCHAR(50)     = NULL,
    @segundoNombre         NVARCHAR(50)     = NULL,
    @primerApellido        NVARCHAR(50)     = NULL,
    @segundoApellido       NVARCHAR(50)     = NULL,
    @correo                NVARCHAR(100)    = NULL,
    @password              NVARCHAR(500)    = NULL,
    @idPrograma            UNIQUEIDENTIFIER = NULL   -- DEC-078: programa elegido en un grupo compartido
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @idEstudianteResultado UNIQUEIDENTIFIER = NULL;
    DECLARE @idUsuarioResultado    UNIQUEIDENTIFIER = NULL;
    DECLARE @idGrupoResultado      UNIQUEIDENTIFIER = NULL;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: registro y matricula con el token o PIN (nucleo con transaccion propia)
        EXEC dbo.usp_matricular_por_token_interno
            @idCorrelacion = @idCorrelacionDefecto, @tokenHash = @tokenHash, @pin = @pin,
            @idUsuarioAutenticado = NULL,
            @idTipoIdentificacion = @idTipoIdentificacion, @numeroIdentificacion = @numeroIdentificacion,
            @primerNombre = @primerNombre, @segundoNombre = @segundoNombre,
            @primerApellido = @primerApellido, @segundoApellido = @segundoApellido,
            @correo = @correo, @password = @password,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT,
            @idEstudianteResultado = @idEstudianteResultado OUTPUT,
            @idUsuarioResultado = @idUsuarioResultado OUTPUT,
            @idGrupoResultado = @idGrupoResultado OUTPUT,
            @idProgramaElegido = @idPrograma;
    END TRY
    BEGIN CATCH
        -- PASO 2: error no controlado. Si la transaccion del llamador quedo condenada (el nucleo relanza en ese caso)
        -- se relanza el error original, como antes del lote 2 (SKILLS-BD lote 16); si no, SYS_001. El nucleo gestiona y
        -- revierte su propia transaccion
        IF XACT_STATE() = -1 AND @@TRANCOUNT > 0
        BEGIN
            THROW;
        END
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        SELECT @idEstudianteResultado = NULL, @idUsuarioResultado = NULL, @idGrupoResultado = NULL;
    END CATCH

    -- PASO 3: resultset unificado (tupla canonica + extension documentada)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idEstudiante            = @idEstudianteResultado,
        idUsuario               = @idUsuarioResultado,
        idGrupo                 = @idGrupoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_resolver_persona_alta_interno.sql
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
-- >>> schema/stored-procedures/usp_sincronizar_usuario_interno.sql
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
-- >>> schema/stored-procedures/usp_validar_unicidad_usuario_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER PROCEDURE [dbo].[usp_validar_unicidad_usuario_interno]
(
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER,
    @numeroIdentificacion    NVARCHAR(20),
    @correo                  NVARCHAR(255),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    -- 1. Estandarización e inicialización de variables utilizando funciones de catálogo (Sin ISNULL)
    DECLARE @idCorrelacionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoIdIdentificacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idTipoIdIdentificacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    
    DECLARE @numeroIdentificacionDefecto   NVARCHAR(20) = dbo.ufn_obtener_parametro_texto(dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion), 'GENERAL', 'CADENA_VACIA');
    DECLARE @correoDefecto                 NVARCHAR(255) = LOWER(TRIM(dbo.ufn_obtener_parametro_texto(@correo, 'GENERAL', 'CADENA_VACIA')));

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

        -- PASO 2: Validar Unicidad por Documento de Identidad
        IF @estadoResultado = 1 AND EXISTS (
            SELECT 1 
            FROM dbo.uv_usuario 
            WHERE idTipoIdentificacion = @idTipoIdIdentificacionDefecto 
              AND numeroIdentificacion = @numeroIdentificacionDefecto
        )
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ERR_UNICIDAD_DOCUMENTO',
                @p_param1 = @numeroIdentificacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Validar Unicidad por Correo Electrónico
        IF @estadoResultado = 1 AND EXISTS (
            SELECT 1 
            FROM dbo.uv_usuario 
            WHERE correo = @correoDefecto
        )
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_006',
                @p_param1 = @correoDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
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
-- >>> schema/stored-procedures/usp_vincular_docente_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU091: vincula un docente al programa del coordinador. Tres modos excluyentes:
--   (a) @idDocente        docente existente (p. ej. de otro programa de la misma institucion)
--   (b) @idUsuario        usuario existente que aun no es docente
--   (c) datos de persona  alta nueva (usuario + docente + vinculo); documento/correo existentes => DOC_003
-- RBAC COORDINADOR + titularidad PROGRAMA se validan DENTRO del SP. @password es un parametro obsoleto que se ignora (SEG-11).
-- Una sola transaccion con ownership (transaccion propia o savepoint si el llamador ya tiene una).
-- MEJORAS-SERGIO-2026-11-18 (migracion 56): sin tipo de vinculacion (el sistema ya no lo administra; se retiro DOC_004).
-- SKILLS-BD lote 5 (2026-11-26): vinculo duplicado por uv_docente_programa (antes, la tabla; el nucleo lo revalida con
-- bloqueo), DECLARE del CATCH en la cabecera e IF con BEGIN/END. Mismo comportamiento.
CREATE OR ALTER PROCEDURE [dbo].[usp_vincular_docente_programa]
(
    @idDocente              UNIQUEIDENTIFIER = NULL,
    @idUsuario              UNIQUEIDENTIFIER = NULL,
    @idTipoIdentificacion   UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20)              = NULL,
    @primerNombre           NVARCHAR(50)     = NULL,
    @segundoNombre          NVARCHAR(50)     = NULL,
    @primerApellido         NVARCHAR(50)     = NULL,
    @segundoApellido        NVARCHAR(50)     = NULL,
    @correo                 NVARCHAR(100)    = NULL,
    @password               NVARCHAR(500)    = NULL,
    @idPrograma             UNIQUEIDENTIFIER,
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor      UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @modoDocente BIT = CASE WHEN @idDocente IS NULL THEN 0 ELSE 1 END;
    DECLARE @modoUsuario BIT = CASE WHEN @idUsuario IS NULL THEN 0 ELSE 1 END;
    DECLARE @modoNuevo   BIT = CASE WHEN @numeroIdentificacion IS NULL AND @correo IS NULL AND @idTipoIdentificacion IS NULL
                                   AND @primerNombre IS NULL AND @primerApellido IS NULL THEN 0 ELSE 1 END;
    DECLARE @idUsuarioResuelto  UNIQUEIDENTIFIER;
    DECLARE @idDocenteResuelto  UNIQUEIDENTIFIER;
    DECLARE @idInstitucion      UNIQUEIDENTIFIER;
    DECLARE @correoNormalizado  NVARCHAR(100) = LOWER(TRIM(@correo));

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    -- TD-006: el numero de identificacion es texto; se normaliza (recortar y mayusculas) antes de buscar o comparar
    SET @numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion);
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor obligatorio
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: RBAC COORDINADOR
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: titularidad sobre el programa
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idProgramaDefecto,
                @tipoEntidadPadre = 'PROGRAMA',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4B: programa activo
        IF @estadoResultado = 1
        BEGIN
            SELECT @idInstitucion = idInstitucion FROM dbo.uv_programa WHERE id = @idProgramaDefecto AND estaActivoPrograma = 1;
            IF @idInstitucion IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'PROG_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 5: exactamente un modo (DOC_005)
        IF @estadoResultado = 1 AND (CAST(@modoDocente AS INT) + CAST(@modoUsuario AS INT) + CAST(@modoNuevo AS INT)) <> 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'DOC_005',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 7: validaciones de solo lectura ANTES de abrir la transaccion (sin escrituras no hay rollback que hacer)
        IF @estadoResultado = 1
        BEGIN
            IF @modoNuevo = 1
            BEGIN
                IF EXISTS (SELECT 1 FROM dbo.uv_usuario WHERE numeroIdentificacion = @numeroIdentificacion OR correo = @correoNormalizado)
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'DOC_003',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @estadoResultado = 0;
                END
                -- DEC-073: el docente nuevo usa el correo institucional (VCE_008)
                IF @estadoResultado = 1
                BEGIN
                    EXEC dbo.usp_validar_correo_institucional_personal_interno
                        @correo = @correo,
                        @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;
                END
            END
            ELSE IF @modoUsuario = 1
            BEGIN
                SELECT TOP 1 @idUsuarioResuelto = id FROM dbo.uv_usuario WHERE id = @idUsuario AND estaActivoUsuario = 1;
                IF @idUsuarioResuelto IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'DOC_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @estadoResultado = 0;
                END
                ELSE
                BEGIN
                    SELECT TOP 1 @idDocenteResuelto = id FROM dbo.uv_docente_identidad WHERE idUsuario = @idUsuarioResuelto;
                END
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idDocenteResuelto = id FROM dbo.uv_docente_identidad WHERE id = @idDocente AND estaActivoUsuario = 1;
                IF @idDocenteResuelto IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'DOC_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @estadoResultado = 0;
                END
            END

            -- El docente no puede pertenecer solo a otra institucion
            IF @estadoResultado = 1 AND @idDocenteResuelto IS NOT NULL
               AND EXISTS (SELECT 1 FROM dbo.uv_docente_programa WHERE idDocente = @idDocenteResuelto AND idInstitucion <> @idInstitucion)
               AND NOT EXISTS (SELECT 1 FROM dbo.uv_docente_programa WHERE idDocente = @idDocenteResuelto AND idInstitucion = @idInstitucion)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'DOC_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @estadoResultado = 0;
            END

            -- Vinculo duplicado
            IF @estadoResultado = 1 AND @idDocenteResuelto IS NOT NULL
               AND EXISTS (SELECT 1 FROM dbo.uv_docente_programa WHERE idDocente = @idDocenteResuelto AND idPrograma = @idProgramaDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'DOC_006',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @estadoResultado = 0;
            END

            IF @estadoResultado = 0
            BEGIN
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

        -- PASO 8: escrituras en una sola transaccion con ownership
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
                SAVE TRANSACTION usp_vincular_docente_programa;
                SET @savepointCreado = 1;
            END

            -- 8A: persona nueva
            IF @modoNuevo = 1
            BEGIN
                EXEC dbo.usp_sincronizar_usuario_interno
                    @idTipoIdIdentificacion = @idTipoIdentificacion,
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
                    SELECT TOP 1 @idUsuarioResuelto = id FROM dbo.uv_usuario WHERE correo = @correoNormalizado;
                END
            END

            -- 8B: rol Docente para la persona (modos nuevo y usuario sin rol)
            IF @estadoResultado = 1 AND @idDocenteResuelto IS NULL
            BEGIN
                EXEC dbo.usp_sincronizar_docente_interno
                    @idUsuario = @idUsuarioResuelto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
                IF @estadoResultado = 1
                BEGIN
                    SELECT TOP 1 @idDocenteResuelto = id FROM dbo.uv_docente_identidad WHERE idUsuario = @idUsuarioResuelto;
                END
            END

            -- 8C: vinculo (revalida la unicidad bajo UPDLOCK, HOLDLOCK)
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_vincular_docente_programa_interno
                    @idDocente = @idDocenteResuelto,
                    @idPrograma = @idProgramaDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            -- PASO 9: cierre respetando ownership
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
            ELSE IF @savepointCreado = 1
            BEGIN
                IF XACT_STATE() = 1 AND @estadoResultado = 0
                BEGIN
                    ROLLBACK TRANSACTION usp_vincular_docente_programa;
                END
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
            ROLLBACK TRANSACTION usp_vincular_docente_programa;
        END

        -- Transaccion externa doomed: no nos pertenece, se propaga al propietario.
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
