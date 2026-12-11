USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU097: modifica nombre y fechas de un periodo academico de la institucion del ejecutor (solo ADMINISTRADOR).
-- Reglas: el periodo debe existir en la institucion del ejecutor (PER_001; uno de otra institucion responde igual
-- para no revelar su existencia), fechaInicio < fechaFin (PER_002) y nombre unico en la institucion (PER_003). BD-3: las fechas
-- nuevas no pueden solaparse con las de otro periodo de la institucion (PER_012, usp_validar_solape_periodo_academico_interno).
-- codigo y anio se recalculan desde fechaInicio con la misma regla de usp_crear_periodo_academico.
-- SKILLS-BD lote 9 (2026-11-26): lecturas posteriores al bloqueo por uv_periodo_academico_fechas (antes, la tabla) e IF con BEGIN/END. El bloqueo UPDLOCK/HOLDLOCK de los periodos de la institucion sigue en la tabla. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_periodo_academico]
(
    @idPeriodo               UNIQUEIDENTIFIER,
    @nombre                  NVARCHAR(50),
    @fechaInicio             DATETIME2,
    @fechaFin                DATETIME2,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idPeriodoDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPeriodo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDef                NVARCHAR(50)     = TRIM(@nombre);
    DECLARE @idInstitucion            UNIQUEIDENTIFIER;
    DECLARE @conteoBloqueo            INT;
    DECLARE @semanasDuracion          INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'SEMANAS_DURACION');
    DECLARE @anioMinimo               INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'ANIO_MINIMO');
    DECLARE @anioMaximo               INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'ANIO_MAXIMO');
    DECLARE @fechaFinCalculada        DATE;
    DECLARE @parametroRechazo1        NVARCHAR(500);
    DECLARE @parametroRechazo2        NVARCHAR(500);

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

        -- PASO 4: Validacion de negocio (GEN_002)
        IF @estadoResultado = 1 AND (@nombreDef IS NULL OR @nombreDef = '')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4.05 (E2E ola 2): el anio de las fechas debe estar dentro de PERIODO/ANIO_MINIMO..ANIO_MAXIMO (PER_013). Va ANTES de calcular la
        --         fecha de fin: un inicio cerca de 9999-12-31 desbordaba el DATEADD y respondia 500. Parametros ausentes: fail-closed.
        IF @estadoResultado = 1 AND (@fechaInicio IS NOT NULL OR @fechaFin IS NOT NULL)
           AND (@anioMinimo IS NULL OR @anioMaximo IS NULL
                OR YEAR(@fechaInicio) < @anioMinimo OR YEAR(@fechaInicio) > @anioMaximo
                OR YEAR(@fechaFin) < @anioMinimo OR YEAR(@fechaFin) > @anioMaximo)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PER_013', @p_param1 = @anioMinimo, @p_param2 = @anioMaximo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4.1 (SES-GEN-01 B2): @fechaFin es opcional; si falta se calcula como fechaInicio + 7 * PERIODO/SEMANAS_DURACION - 1
        IF @estadoResultado = 1 AND @fechaInicio IS NOT NULL AND @semanasDuracion IS NOT NULL
        BEGIN
            SET @fechaFinCalculada = DATEADD(DAY, 7 * @semanasDuracion - 1, CAST(@fechaInicio AS DATE));
            IF @fechaFin IS NULL
            BEGIN
                SET @fechaFin = CAST(@fechaFinCalculada AS DATETIME2);
            END
        END

        -- PASO 5: Validar la accion y el motivo (codigo de rechazo)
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
                SAVE TRANSACTION sp_actualizar_periodo;
                SET @savepointCreado = 1;
            END

            SELECT @conteoBloqueo = COUNT(1)
            FROM dbo.PeriodoAcademico pa WITH (UPDLOCK, HOLDLOCK)
            WHERE pa.institucion = @idInstitucion;

            SET @codigoRechazo =
                CASE
                    WHEN NOT EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto AND pa.idInstitucion = @idInstitucion)
                        THEN 'PER_001'
                    -- E2E F-04: un periodo cerrado (fechaCierreUtc) ya no se edita; su reporte de cierre y sus asistencias quedan como estaban.
                    WHEN EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto AND pa.fechaCierreUtc IS NOT NULL)
                        THEN 'PER_008'
                    WHEN @fechaInicio IS NULL OR @fechaFin IS NULL OR @fechaInicio >= @fechaFin
                        THEN 'PER_002'
                    WHEN EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa
                                 WHERE pa.idInstitucion = @idInstitucion AND pa.id <> @idPeriodoDefecto AND LOWER(pa.nombre) = LOWER(@nombreDef))
                        THEN 'PER_003'
                    -- SES-GEN-01 B2 (DR-03): la duracion exacta solo se exige si cambian las fechas; un periodo historico que solo cambia de
                    -- nombre se conserva. Parametro ausente: fail-closed.
                    WHEN EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa
                                 WHERE pa.id = @idPeriodoDefecto
                                   AND (pa.fechaInicio <> CAST(@fechaInicio AS DATE) OR pa.fechaFin <> CAST(@fechaFin AS DATE)))
                         AND (@semanasDuracion IS NULL OR CAST(@fechaFin AS DATE) <> @fechaFinCalculada)
                        THEN 'PER_011'
                END;

            -- BD-3: las fechas nuevas no pueden solaparse con otro periodo de la institucion (PER_012). Solo se valida si cambian las
            -- fechas: un periodo historico que solo cambia de nombre se conserva aunque ya se solapara.
            IF @codigoRechazo IS NULL
               AND EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa
                           WHERE pa.id = @idPeriodoDefecto
                             AND (pa.fechaInicio <> CAST(@fechaInicio AS DATE) OR pa.fechaFin <> CAST(@fechaFin AS DATE)))
            BEGIN
                EXEC dbo.usp_validar_solape_periodo_academico_interno
                    @idInstitucion = @idInstitucion, @fechaInicio = @fechaInicio, @fechaFin = @fechaFin,
                    @idPeriodoExcluir = @idPeriodoDefecto, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @codigoRechazo IS NOT NULL
            BEGIN
                SET @parametroRechazo1 = CASE WHEN @codigoRechazo = 'PER_011' THEN CAST(@semanasDuracion AS NVARCHAR(10))
                                              WHEN @codigoRechazo = 'PER_008' THEN (SELECT TOP 1 pa.nombre FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto)
                                         END;
                SET @parametroRechazo2 = CASE WHEN @codigoRechazo = 'PER_011' THEN CONVERT(NVARCHAR(10), @fechaFinCalculada, 23) ELSE NULL END;
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo,
                    @p_param1 = @parametroRechazo1,
                    @p_param2 = @parametroRechazo2,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @estadoResultado = 1   -- (0 = rechazo por solape PER_012: mensajes ya resueltos por el validador)
            BEGIN
                UPDATE dbo.PeriodoAcademico
                SET nombre = @nombreDef,
                    fechaInicio = CAST(@fechaInicio AS DATE),
                    fechaFin = CAST(@fechaFin AS DATE),
                    codigo = YEAR(@fechaInicio) * 10 + CASE WHEN MONTH(@fechaInicio) <= 6 THEN 1 ELSE 2 END,
                    anio = YEAR(@fechaInicio)
                WHERE id = @idPeriodoDefecto;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005', @p_param1 = 'Periodo academico',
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
            ROLLBACK TRANSACTION sp_actualizar_periodo;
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
