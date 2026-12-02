-- ============================================================================
-- MIGRACION UP 84: reprogramar una sesion a un inicio pasado se rechaza (SES_029), revision 2026-12-01 de las correcciones E2E.
--   usp_actualizar_sesion_interno (CREATE OR ALTER, sin firma nueva): si cambia el inicio, usp_validar_sesion_extraordinaria_interno se
--   llama con @exigirInicioFuturo = 1. Con el mismo inicio (renombrar o ajustar solo el fin) una sesion antigua se sigue pudiendo corregir.
--   Cubre v1 (usp_actualizar_sesion) y v2 (usp_actualizar_sesion_v2). Ajusta el texto de SES_029 (usuario y tecnico) para crear y reprogramar.
--   Idempotente. Down: 84_e2e_reprogramar_pasado_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 84 UP: reprogramar al pasado (SES_029)';
GO
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_sesion_interno]
(
    @idSesion                UNIQUEIDENTIFIER,
    @nombre                  NVARCHAR(50),
    @fechaHoraInicio         DATETIME2,
    @fechaHoraFin            DATETIME2,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @procedenciaTemporal     NVARCHAR(24),
    @idCorrelacionResultado  UNIQUEIDENTIFIER OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDefecto            NVARCHAR(50)     = TRIM(@nombre);

    DECLARE @idGrupoSesion UNIQUEIDENTIFIER;
    DECLARE @inicioActual  DATETIME2;
    DECLARE @finActual     DATETIME2;
    DECLARE @exigirInicioFuturo BIT = 0;

    -- Ownership transaccional (propia o savepoint bajo transaccion externa)
    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

BEGIN
    SET NOCOUNT ON;
    SET @idCorrelacionResultado = @idCorrelacionDefecto;

    BEGIN TRY
        -- PASOS 0-1.6: procedencia, correlacion y seguridad antes de consultar la sesión.
        EXEC dbo.usp_validar_sesion_operacion_interno
            @idCorrelacion = @idCorrelacion,
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @procedenciaTemporal = @procedenciaTemporal,
            @fechaHoraInicio = @fechaHoraInicio,
            @fechaHoraFin = @fechaHoraFin,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT,
            @faseValidacion = 0;

        -- PASO 2: Validar existencia de la sesión con código semántico SES_001
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1
                @idGrupoSesion = grupo
            FROM [dbo].[Sesion]
            WHERE id = @idSesionDefecto;

            IF @idGrupoSesion IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_001',
                    @p_param1 = @idSesionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 3: Titularidad del docente ejecutor sobre la sesión.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idSesionDefecto,
                @tipoEntidadPadre = 'SESION',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: conservar la prioridad contractual de entidad antes de fechas.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_operacion_interno
                @idCorrelacion = @idCorrelacion,
                @idUsuarioEjecutor = @idUsuarioEjecutor,
                @procedenciaTemporal = @procedenciaTemporal,
                @fechaHoraInicio = @fechaHoraInicio,
                @fechaHoraFin = @fechaHoraFin,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @faseValidacion = 2;
        END

        -- PASO 5 (CULM-001 A.2-10): transaccion y solape solo si cambia el horario guardado (N6)
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_actualizar_sesion;
                SET @savepointCreado = 1;
            END

            SELECT @inicioActual = s.fechaHoraInicio, @finActual = s.fechaHoraFin
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            IF @inicioActual IS NULL OR @finActual IS NULL OR @inicioActual <> @fechaHoraInicio OR @finActual <> @fechaHoraFin
            BEGIN
                -- DEC-072/DEC-073: el horario nuevo empieza y termina el mismo dia en la zona institucional (SES_028). Si el
                -- horario no cambia (solo se renombra) una sesion antigua que cruza la medianoche se puede editar.
                EXEC dbo.usp_validar_sesion_mismo_dia_interno
                    @fechaHoraInicio = @fechaHoraInicio,
                    @fechaHoraFin = @fechaHoraFin,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;

                -- E2E H-21: el horario nuevo no supera SESION/DURACION_MAXIMA_HORAS (SES_030).
                -- E2E 2026-12-01 (reprogramar al pasado): si cambia el inicio, el nuevo inicio debe ser futuro (SES_029). Con el mismo inicio
                -- (renombrar o ajustar solo el fin) una sesion antigua se sigue pudiendo corregir.
                SET @exigirInicioFuturo = CASE WHEN @inicioActual IS NULL OR @inicioActual <> @fechaHoraInicio THEN 1 ELSE 0 END;
                IF @estadoResultado = 1
                EXEC dbo.usp_validar_sesion_extraordinaria_interno
                    @fechaHoraInicio = @fechaHoraInicio,
                    @fechaHoraFin = @fechaHoraFin,
                    @procedenciaTemporal = @procedenciaTemporal,
                    @exigirInicioFuturo = @exigirInicioFuturo,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;

                IF @estadoResultado = 1
                EXEC dbo.usp_validar_solape_sesion_interno
                    @idGrupo = @idGrupoSesion,
                    @idSesionExcluir = @idSesionDefecto,
                    @fechaHoraInicio = @fechaHoraInicio,
                    @fechaHoraFin = @fechaHoraFin,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END
        END

        IF @estadoResultado = 1
        BEGIN
            -- Horas y procedencia en la MISMA sentencia (UTC-D06).
            UPDATE dbo.Sesion
            SET nombre = CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE nombre END,
                fechaHoraInicio = @fechaHoraInicio,
                fechaHoraFin = @fechaHoraFin,
                procedenciaTemporal = @procedenciaTemporal
            WHERE id = @idSesionDefecto;
        END

        -- Cierre de la transaccion propia (el rechazo por solape o por SES_028 no escribe)
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
                COMMIT TRANSACTION;
            ELSE IF XACT_STATE() <> 0
                ROLLBACK TRANSACTION;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_004', @p_param1 = 'Sesion', @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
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
        BEGIN
            ROLLBACK TRANSACTION usp_actualizar_sesion;
        END

        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SYS_001', @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- Texto de SES_029 que cubre crear y reprogramar (mismo texto que schema/seed/77_e2e_b_sesiones.sql)
UPDATE dbo.CatalogoMensajeUsuario
SET contenido = N'La sesión debe empezar en una fecha y hora futuras; no se puede programar ni mover una sesión a un momento que ya pasó.',
    fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'SES_029' AND contenido <> N'La sesión debe empezar en una fecha y hora futuras; no se puede programar ni mover una sesión a un momento que ya pasó.';
GO
UPDATE dbo.CatalogoMensajeTecnico
SET contenido = N'Regla E2E H-02: fechaHoraInicio es anterior o igual a la hora actual (usp_validar_sesion_extraordinaria_interno); la sesion no se crea ni se reprograma.',
    fechaModificacion = SYSUTCDATETIME()
WHERE codigo = 'SES_029' AND contenido <> N'Regla E2E H-02: fechaHoraInicio es anterior o igual a la hora actual (usp_validar_sesion_extraordinaria_interno); la sesion no se crea ni se reprograma.';
GO
