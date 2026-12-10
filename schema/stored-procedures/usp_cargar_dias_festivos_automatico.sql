USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_cargar_dias_festivos_automatico (CULM-001 B.1; CONTRACT §2.7.4, §3.4) — carga de festivos por el job del backend
-- (CargaFestivosScheduler), sin usuario ejecutor (como usp_rotar_token_matricula_automatico): la bitacora
-- dbo.CargaDiaFestivo queda con usuarioEjecutor NULL. Misma salida y validaciones que usp_cargar_dias_festivos.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): PASO n. Mismo resultado.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_cargar_dias_festivos_automatico]
(
    @anio                     INT,
    @festivosJSON             NVARCHAR(MAX),
    @fuente                   NVARCHAR(40),
    @diferenciasCalculoLocal  INT,
    @idCorrelacion            UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @insertados INT = 0, @actualizados INT = 0, @desactivados INT = 0;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: Cargar los festivos del anio (nucleo interno)
        EXEC dbo.usp_cargar_dias_festivos_interno
            @anio = @anio,
            @festivosJSON = @festivosJSON,
            @fuente = @fuente,
            @diferenciasCalculoLocal = @diferenciasCalculoLocal,
            @idCorrelacion = @idCorrelacionDefecto,
            @idUsuarioEjecutor = NULL,
            @festivosInsertados = @insertados OUTPUT,
            @festivosActualizados = @actualizados OUTPUT,
            @festivosDesactivados = @desactivados OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
    END TRY
    BEGIN CATCH
        -- PASO 2: Error: relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
    END CATCH

    -- PASO 3: Resultado
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        anio                    = CASE WHEN @estadoResultado = 1 THEN @anio ELSE NULL END,
        totalFestivos           = CASE WHEN @estadoResultado = 1 THEN @insertados + @actualizados ELSE NULL END,
        festivosInsertados      = CASE WHEN @estadoResultado = 1 THEN @insertados ELSE NULL END,
        festivosActualizados    = CASE WHEN @estadoResultado = 1 THEN @actualizados ELSE NULL END,
        festivosDesactivados    = CASE WHEN @estadoResultado = 1 THEN @desactivados ELSE NULL END;
END;
GO
