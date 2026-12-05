USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_docente_titular_toma_interno (DEUDA-001 P2, refactor de duplicacion)
--
-- Preambulo comun de las operaciones del docente sobre una toma de asistencia: ejecutor obligatorio (GEN_002), perfil DOCENTE
-- (RBAC por Perfil.codigo 'DO'), toma existente (TOM_001, con la sesion y el grupo) y titularidad del docente sobre la sesion.
-- Consumidores: usp_registrar_asistencias_toma, usp_cerrar_toma_asistencia, usp_cerrar_qr_toma,
-- usp_consultar_faltantes_toma_paginado y usp_consultar_asistencias_toma_paginado.
-- Opera sobre la tupla del llamador: solo valida mientras @estadoResultado = 1 (si llega en 0, no hace nada). Los dos bloques se
-- pueden pedir por separado (@validarPerfil, @validarToma) para respetar el orden de cada consumidor (las consultas paginadas
-- validan la paginacion entre el perfil y la toma). Sin escrituras ni transacciones. No recibe GRANT del runtime.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_docente_titular_toma_interno]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idToma                  UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @validarPerfil           BIT,
    @validarToma             BIT,
    @idSesion                UNIQUEIDENTIFIER OUTPUT,
    @idGrupo                 UNIQUEIDENTIFIER OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- PASO 1: Ejecutor obligatorio (GEN_002) y perfil del ejecutor (DOCENTE)
    IF @validarPerfil = 1
    BEGIN
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'DO', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
    END

    -- PASO 2: Toma existente (TOM_001) y titularidad del docente sobre su sesion
    IF @validarToma = 1
    BEGIN
        IF @estadoResultado = 1
        BEGIN
            SELECT @idSesion = t.idSesion, @idGrupo = s.idGrupo
            FROM dbo.uv_toma_asistencia_registro t INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
            WHERE t.id = @idTomaDefecto;

            IF @idSesion IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_001', @p_param1 = @idTomaDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @idEntidadPadre = @idSesion, @tipoEntidadPadre = 'SESION',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
    END
END
GO
