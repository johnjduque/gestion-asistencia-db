USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_decano_programa_interno (DEUDA-001 P2, refactor de duplicacion)
--
-- Preambulo comun de las fachadas del decano sobre un programa academico: ejecutor obligatorio (GEN_002), perfil DECANO
-- (RBAC por Perfil.codigo 'DE'), programa de la facultad del decano ejecutor (PROG_001) y titularidad del decano sobre esa
-- facultad. Devuelve la facultad en @idFacultad.
-- Consumidores: usp_cambiar_estado_programa_academico y usp_actualizar_programa_academico.
-- Opera sobre la tupla del llamador: solo valida mientras @estadoResultado = 1 (si llega en 0, no hace nada). Sin escrituras ni
-- transacciones. No recibe GRANT del runtime.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_decano_programa_interno]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idPrograma              UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idFacultad              UNIQUEIDENTIFIER OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @msgP1 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- PASO 1: Ejecutor obligatorio (GEN_002)
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
    BEGIN
        SET @msgP1 = CAST('idUsuarioEjecutor' AS NVARCHAR(500));
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'GEN_002',
            @p_param1 = @msgP1,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END

    -- PASO 2: Perfil del ejecutor (DECANO)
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

    -- PASO 3: El programa es de la facultad del decano ejecutor (PROG_001) y titularidad sobre esa facultad
    IF @estadoResultado = 1
    BEGIN
        SELECT @idFacultad = p.idFacultad
        FROM dbo.uv_programa p
        INNER JOIN dbo.uv_facultad f ON f.id = p.idFacultad
        INNER JOIN dbo.uv_decano_identidad di ON di.id = f.idDecano
        WHERE p.id = @idPrograma AND di.idUsuario = @idUsuarioEjecutorDefecto;
    END

    IF @estadoResultado = 1 AND (@idPrograma IS NULL OR @idFacultad IS NULL)
    BEGIN
        SET @msgP1 = CAST(CONVERT(NVARCHAR(36), @idPrograma) AS NVARCHAR(500));
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'PROG_001',
            @p_param1 = @msgP1,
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
END
GO
