USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_sesion_calendario_interno (E2E P2, 2026-12-10; migracion 116; V2B-093, V2B-133, ola 4 F-05, F-06, F-07)
--
-- Interno (DENY EXECUTE al runtime). Reglas de calendario de la sesion que el docente crea o reprograma a mano. La fecha y las horas se evaluan
-- en la zona institucional (TIEMPO/ZONA_HORARIA_SQLSERVER); con procedencia NULL (v1) los valores ya son hora local. Orden; el primer rechazo gana:
--   1. periodo: la fecha local de inicio esta entre fechaInicio y fechaFin del periodo del grupo                         -> SES_035
--   2. festivo: la fecha local no es un DiaFestivo activo (las clases del festivo las cancela el sistema)                  -> SES_036
--   3. duracion minima: HORARIO/DURACION_MINIMA_MINUTOS, la misma de las franjas del grupo                               -> SES_037
--   4. ventana: la sesion cabe en HORARIO/VENTANA_INICIO..VENTANA_FIN, como las franjas del grupo                         -> HOR_008
-- Parametro de zona, de duracion o de ventana ausente o invalido: GEN_001 (falla cerrado). Sin instantes (o fin <= inicio) no hay nada que
-- comparar: los obligatorios y el orden los valida usp_validar_sesion_operacion_interno. No abre ni modifica transacciones ni escribe. Lo llaman
-- usp_crear_sesion_interno (siempre) y usp_actualizar_sesion_interno (solo cuando cambia el horario guardado). Las sesiones que genera el sistema
-- (precarga y generador de sesiones) no pasan por aqui.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_sesion_calendario_interno]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @fechaHoraInicio         DATETIME2,
    @fechaHoraFin            DATETIME2,
    @procedenciaTemporal     NVARCHAR(24),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @zonaHoraria          SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @duracionMinima       INT = dbo.ufn_obtener_parametro_int(NULL, 'HORARIO', 'DURACION_MINIMA_MINUTOS');
    DECLARE @ventanaInicio        TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_INICIO') AS TIME(0));
    DECLARE @ventanaFin           TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_FIN') AS TIME(0));
    DECLARE @inicioLocal          DATETIME2;
    DECLARE @finLocal             DATETIME2;
    DECLARE @fechaLocal           DATE;
    DECLARE @minutos              INT;
    DECLARE @idPeriodo            UNIQUEIDENTIFIER;
    DECLARE @nombrePeriodo        NVARCHAR(500);
    DECLARE @inicioPeriodo        DATE;
    DECLARE @finPeriodo           DATE;
    DECLARE @nombreFestivo        NVARCHAR(200);
    DECLARE @textoFecha           NVARCHAR(10);
    DECLARE @codigoRechazo        VARCHAR(20) = NULL;
    DECLARE @p1                   NVARCHAR(500);
    DECLARE @p2                   NVARCHAR(500);
    DECLARE @p3                   NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;

    -- PASO 0: salidas en exito
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado         = 1;

    BEGIN TRY
        IF @fechaHoraInicio IS NULL OR @fechaHoraFin IS NULL OR @fechaHoraFin <= @fechaHoraInicio
        BEGIN
            RETURN;
        END

        -- PASO 1: zona, duracion minima y ventana configuradas (falla cerrado)
        IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'TIEMPO/ZONA_HORARIA_SQLSERVER';
        END
        ELSE IF @duracionMinima IS NULL OR @duracionMinima <= 0
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'HORARIO/DURACION_MINIMA_MINUTOS';
        END
        ELSE IF @ventanaInicio IS NULL OR @ventanaFin IS NULL OR @ventanaFin <= @ventanaInicio
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'HORARIO/VENTANA_INICIO..VENTANA_FIN';
        END

        -- PASO 2: horas locales de la institucion
        IF @codigoRechazo IS NULL
        BEGIN
            SET @inicioLocal = CASE WHEN @procedenciaTemporal IS NULL THEN @fechaHoraInicio ELSE CAST(@fechaHoraInicio AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2) END;
            SET @finLocal = CASE WHEN @procedenciaTemporal IS NULL THEN @fechaHoraFin ELSE CAST(@fechaHoraFin AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2) END;
            SET @fechaLocal = CAST(@inicioLocal AS DATE);
            SET @minutos = CAST(DATEDIFF_BIG(MINUTE, @fechaHoraInicio, @fechaHoraFin) AS INT);
            SET @textoFecha = CONVERT(NVARCHAR(10), @fechaLocal, 23);
        END

        -- PASO 3: periodo del grupo (SES_035)
        IF @codigoRechazo IS NULL
        BEGIN
            SELECT TOP 1 @idPeriodo = pa.id, @nombrePeriodo = pa.nombre, @inicioPeriodo = pa.fechaInicio, @finPeriodo = pa.fechaFin
            FROM dbo.uv_grupo_registro g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            WHERE g.id = @idGrupo;

            IF @idPeriodo IS NOT NULL AND (@fechaLocal < @inicioPeriodo OR @fechaLocal > @finPeriodo)
            BEGIN
                SET @codigoRechazo = 'SES_035';
                SET @p1 = CONCAT(CONVERT(NVARCHAR(10), @inicioPeriodo, 23), N' a ', CONVERT(NVARCHAR(10), @finPeriodo, 23));
                SET @p2 = @textoFecha;
                SET @p3 = @nombrePeriodo;
            END
        END

        -- PASO 4: festivo (SES_036)
        IF @codigoRechazo IS NULL
        BEGIN
            SELECT TOP 1 @nombreFestivo = df.nombre
            FROM dbo.uv_dia_festivo df
            WHERE df.fecha = @fechaLocal AND df.estaActivo = 1
            ORDER BY df.id;

            IF @nombreFestivo IS NOT NULL
            BEGIN
                SET @codigoRechazo = 'SES_036';
                SET @p1 = @textoFecha;
                SET @p2 = @nombreFestivo;
            END
        END

        -- PASO 5: duracion minima (SES_037; p1 = minimo, p2 = duracion pedida)
        IF @codigoRechazo IS NULL AND @minutos < @duracionMinima
        BEGIN
            SET @codigoRechazo = 'SES_037';
            SET @p1 = CONVERT(NVARCHAR(20), @duracionMinima);
            SET @p2 = CONVERT(NVARCHAR(20), @minutos);
        END

        -- PASO 6: ventana horaria permitida (HOR_008; p1 = franja pedida, p2 = ventana)
        IF @codigoRechazo IS NULL AND (CAST(@inicioLocal AS TIME(0)) < @ventanaInicio OR CAST(@finLocal AS TIME(0)) > @ventanaFin)
        BEGIN
            SET @codigoRechazo = 'HOR_008';
            SET @p1 = CONCAT(LEFT(CONVERT(NVARCHAR(8), CAST(@inicioLocal AS TIME(0)), 108), 5), N'-', LEFT(CONVERT(NVARCHAR(8), CAST(@finLocal AS TIME(0)), 108), 5));
            SET @p2 = CONCAT(LEFT(CONVERT(NVARCHAR(8), @ventanaInicio, 108), 5), N'-', LEFT(CONVERT(NVARCHAR(8), @ventanaFin, 108), 5));
        END

        -- PASO 7: rechazo con el mensaje del catalogo (usuario y tecnico con los mismos parametros)
        IF @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO
