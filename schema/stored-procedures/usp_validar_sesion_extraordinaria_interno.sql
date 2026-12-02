USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E H-02 / H-21 (paquete B): reglas de la sesion extraordinaria que el docente solicita o reprograma a mano.
--   * @exigirInicioFuturo = 1: el inicio debe ser posterior a ahora (SES_029). Al crear siempre; al actualizar solo si cambia el inicio
--     (2026-12-01): con el mismo inicio una sesion antigua se puede renombrar o ajustar su fin.
--   * La duracion no puede superar SESION/DURACION_MAXIMA_HORAS (SES_030; GEN_001 si el parametro falta o no es un entero positivo).
-- Recibe los instantes como los guarda dbo.Sesion y la procedencia con que se guardan (NULL = hora local v1, UTC_V2 = UTC): el inicio se
-- compara con ufn_sesion_inicio_ya_paso. Sin instantes (o fin <= inicio) no hay nada que comparar: los obligatorios y el orden los valida
-- usp_validar_sesion_operacion_interno. No abre ni modifica transacciones. Lo llaman usp_crear_sesion_interno (siempre) y
-- usp_actualizar_sesion_interno (solo cuando cambia el horario guardado). Las sesiones que genera el sistema (usp_precargar_sesiones_grupo_interno,
-- usp_generar_sesiones_grupo) no pasan por aqui.
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_sesion_extraordinaria_interno]
(
    @fechaHoraInicio         DATETIME2,
    @fechaHoraFin            DATETIME2,
    @procedenciaTemporal     NVARCHAR(24),
    @exigirInicioFuturo      BIT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @inicioYaPaso         BIT = dbo.ufn_sesion_inicio_ya_paso(@fechaHoraInicio, @procedenciaTemporal);
    DECLARE @duracionMaximaHoras  INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'DURACION_MAXIMA_HORAS');
    DECLARE @codigoRechazo        VARCHAR(20) = NULL;
    DECLARE @parametroRechazo     NVARCHAR(100) = NULL;
BEGIN
    SET NOCOUNT ON;

    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado         = 1;

    IF @fechaHoraInicio IS NULL OR @fechaHoraFin IS NULL OR @fechaHoraFin <= @fechaHoraInicio
        RETURN;

    IF @exigirInicioFuturo = 1 AND @inicioYaPaso IS NULL
        SELECT @codigoRechazo = 'GEN_001', @parametroRechazo = N'TIEMPO/ZONA_HORARIA_SQLSERVER';
    ELSE IF @exigirInicioFuturo = 1 AND @inicioYaPaso = 1
        SET @codigoRechazo = 'SES_029';
    ELSE IF @duracionMaximaHoras IS NULL OR @duracionMaximaHoras <= 0
        SELECT @codigoRechazo = 'GEN_001', @parametroRechazo = N'SESION/DURACION_MAXIMA_HORAS';
    ELSE IF DATEDIFF_BIG(SECOND, @fechaHoraInicio, @fechaHoraFin) > CAST(@duracionMaximaHoras AS BIGINT) * 3600
        SELECT @codigoRechazo = 'SES_030', @parametroRechazo = CONVERT(NVARCHAR(100), @duracionMaximaHoras);

    IF @codigoRechazo IS NOT NULL
    BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = @codigoRechazo,
            @p_param1 = @parametroRechazo,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END
END;
GO
