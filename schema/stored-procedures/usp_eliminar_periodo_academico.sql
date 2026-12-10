USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU098: elimina un periodo academico de la institucion del ejecutor (solo ADMINISTRADOR). Solo se elimina si
-- el periodo no tiene grupos (y por tanto tampoco sesiones, que pertenecen a un grupo): PER_004. Un periodo de
-- otra institucion o inexistente responde PER_001. No es el cierre masivo de periodo.
-- BD-2 (2026-11-22): los dias de receso del periodo (dbo.PeriodoRecesoAcademico, activos o retirados) se borran con el periodo, en la misma
-- transaccion, porque sin grupos ninguno pudo cancelar sesiones; si alguno aparece enlazado a una cancelacion se rechaza con PER_004.
-- SKILLS-BD lote 9 (2026-11-26): cancelaciones por receso por uv_sesion_cancelacion/uv_receso_academico_registro (antes, las tablas). Los bloqueos y los DELETE siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_eliminar_periodo_academico]
(
    @idPeriodo               UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idPeriodoDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPeriodo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucion            UNIQUEIDENTIFIER;
    DECLARE @periodoBloqueado         UNIQUEIDENTIFIER;
    DECLARE @nombrePeriodoRechazo     NVARCHAR(500);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @codigoRechazo           VARCHAR(100);

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

    -- REC4 (estilo): variables declaradas en la cabecera; las que dependen de un paso previo se asignan con SET en ese paso.
    DECLARE @estadoTransaccionCatch INT;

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

        -- PASO 3: Resolver ambito del ejecutor (usp_resolver_institucion_gestor_periodo_interno)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_resolver_institucion_gestor_periodo_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @idCorrelacion = @idCorrelacionDefecto,
                @idInstitucion = @idInstitucion OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Validar la accion y el motivo (codigo de rechazo)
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
                SAVE TRANSACTION sp_eliminar_periodo;
                SET @savepointCreado = 1;
            END

            SELECT @periodoBloqueado = pa.id
            FROM dbo.PeriodoAcademico pa WITH (UPDLOCK, HOLDLOCK)
            WHERE pa.id = @idPeriodoDefecto AND pa.institucion = @idInstitucion;

            SET @codigoRechazo =
                CASE
                    WHEN @periodoBloqueado IS NULL THEN 'PER_001'
                    -- E2E F-04: un periodo cerrado no se elimina: borrarlo hacia desaparecer su reporte del historial de cierres.
                    WHEN EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto AND pa.fechaCierreUtc IS NOT NULL) THEN 'PER_008'
                    WHEN EXISTS (SELECT 1 FROM dbo.Grupo g WITH (UPDLOCK, HOLDLOCK) WHERE g.periodoAcademico = @idPeriodoDefecto) THEN 'PER_004'
                    -- BD-2: un receso que ya cancelo sesiones nunca se borra (defensa; sin grupos no deberia existir ninguna)
                    WHEN EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc
                                 INNER JOIN dbo.uv_receso_academico_registro r ON r.id = sc.idRecesoAcademico
                                 WHERE r.idPeriodoAcademico = @idPeriodoDefecto) THEN 'PER_004'
                END;

            IF @codigoRechazo IS NOT NULL
            BEGIN
                SET @nombrePeriodoRechazo = CASE WHEN @codigoRechazo = 'PER_008' THEN (SELECT TOP 1 pa.nombre FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto) END;
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo,
                    @p_param1 = @nombrePeriodoRechazo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                -- BD-2: sin grupos ni sesiones ningun receso (activo o retirado) pudo cancelar clases; sus filas son solo
                -- configuracion del periodo y se borran en la misma transaccion (la FK impedia el DELETE y daba 500).
                DELETE FROM dbo.PeriodoRecesoAcademico WHERE periodoAcademico = @idPeriodoDefecto;
                DELETE FROM dbo.PeriodoAcademico WHERE id = @idPeriodoDefecto;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'PER_006',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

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
            ROLLBACK TRANSACTION sp_eliminar_periodo;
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
