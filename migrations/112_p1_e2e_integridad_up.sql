-- ============================================================================
-- MIGRACION UP 112: integridad de administracion y decanatura y paginacion (P1)
-- E2E 2026-12-10, paquete P1 (integridad de administracion y decanatura y paginacion).
--   F1: la pagina que desborda el desplazamiento (INT) responde PAG_001 en lugar de 500 (validadores y SP con validacion propia).
--   F2: la toma filtrada devuelve el total filtrado aunque la pagina pedida quede vacia.
--   F-01: usp_crear_facultad_interno rechaza con FAC_002 al decano que ya titulariza otra facultad activa (con bloqueo).
--   F-02: usp_crear_decano_interno no desplaza al decano activo de la facultad indicada (FAC_003).
--   F-03: usp_crear_coordinador_interno no desplaza al coordinador activo del programa indicado (PROG_009).
--   F-04: usp_actualizar_periodo_academico y usp_eliminar_periodo_academico rechazan un periodo cerrado (PER_008).
--   Periodos: el anio de las fechas debe estar en PERIODO/ANIO_MINIMO..ANIO_MAXIMO (PER_013); 9999-12-01 respondia 500.
--   Unicidad de nombre de facultad y de programa sin distinguir mayusculas ni tildes.
--   usp_cambiar_estado_facultad_interno: no inactiva una facultad con programas activos (FAC_004).
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION UP 112: integridad de administracion y decanatura y paginacion (P1)';
GO
-- >>> schema/stored-procedures/usp_actualizar_facultad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_actualizar_facultad]
-- Historias de Usuario: HU110 (modificar denominacion) y HU117 (reasignar decano)
-- Ambito: Administrador Institucional (Nivel 1 de custodia jerarquica)
-- Semantica: un parametro NULL no se modifica. Al menos uno es obligatorio.
-- Salida Canonica: (idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado)
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_facultad]
(
    @id                UNIQUEIDENTIFIER = NULL,
    @nombre            NVARCHAR(150)    = NULL,
    @idDecano          UNIQUEIDENTIFIER = NULL,
    @idCorrelacion     UNIQUEIDENTIFIER = NULL,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDef                NVARCHAR(150)    = TRIM(@nombre);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio y perfil RBAC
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

        -- PASO 3: La facultad debe existir
        IF @estadoResultado = 1 AND (@id IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE id = @id))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_001',
                @p_param1 = @id,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Al menos un campo a modificar
        IF @estadoResultado = 1 AND @nombre IS NULL AND @idDecano IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'nombre o idDecano',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Sin campos a modificar. Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: Nombre (si viene): longitud 3-50 y unicidad entre las demas facultades
        IF @estadoResultado = 1 AND @nombre IS NOT NULL AND (LEN(@nombreDef) < 3 OR LEN(@nombreDef) > 50)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Nombre de Facultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Longitud invalida (3-50). Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND @nombre IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE nombreFacultad = @nombreDef COLLATE Latin1_General_100_CI_AI AND id <> @id)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003',
                @p_param1 = 'Facultad',
                @p_param2 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Conflicto de unicidad para nombre: ', @nombreDef, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: Decano (si viene): debe existir y no titularizar otra facultad activa
        IF @estadoResultado = 1 AND @idDecano IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_decano_identidad WHERE id = @idDecano)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'DEC_001',
                @p_param1 = @idDecano,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND @idDecano IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE idDecano = @idDecano AND id <> @id AND estaActivaFacultad = 1)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_002',
                @p_param1 = @idDecano,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 7: Delegacion a la operacion atomica
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_actualizar_facultad_interno
                @id = @id,
                @nombre = @nombreDef,
                @idDecano = @idDecano,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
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

    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_actualizar_periodo_academico.sql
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
                SET @parametroRechazo2 = IIF(@codigoRechazo = 'PER_011', CONVERT(NVARCHAR(10), @fechaFinCalculada, 23), NULL);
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
                    codigo = YEAR(@fechaInicio) * 10 + IIF(MONTH(@fechaInicio) <= 6, 1, 2),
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
-- >>> schema/stored-procedures/usp_cambiar_estado_facultad_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_cambiar_estado_facultad_interno]
-- Historia de Usuario: HU111
-- Ambito: operacion atomica de persistencia del estado de la facultad (sin cascada).
-- =============================================================================
-- SKILLS-BD lote 4 (2026-11-25): comentarios PASO n; sin cambios de logica.
CREATE OR ALTER PROCEDURE [dbo].[usp_cambiar_estado_facultad_interno]
(
    @id                      UNIQUEIDENTIFIER,
    @estaActiva              BIT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @transaccionPropia BIT = 0;
    DECLARE @savepointCreado   BIT = 0;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: transaccion propia o savepoint
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_cambiar_estado_facultad;
                SET @savepointCreado = 1;
            END

            -- PASO 3: E2E ola 2: no se inactiva una facultad con programas activos (FAC_004; la lectura con bloqueo serializa un alta de
            --         programa simultanea). Reactivar no tiene regla.
            IF @estaActiva = 0
               AND EXISTS (SELECT 1 FROM dbo.Programa p WITH (UPDLOCK, HOLDLOCK) WHERE p.facultad = @id AND p.estado = 1)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'FAC_004',
                    @p_param1 = @id,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                -- PASO 3.1: persistencia y mensaje
                UPDATE dbo.Facultad
                SET estado = @estaActiva
                WHERE id = @id;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005',
                    @p_param1 = 'EstadoFacultad',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' IdFacultad: ', @id, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- PASO 4: cierre de la transaccion propia
            IF @transaccionPropia = 1
            BEGIN
                COMMIT TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        IF @savepointCreado = 1 AND XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_cambiar_estado_facultad;
        END
        ELSE IF @transaccionPropia = 1 AND @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_aforo_grupos_facultad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_aforo_grupos_facultad (HU144). READ_QUERY_RESULTSET paginado. Solo lectura.
-- Aforo = matriculados activos / cupo maximo (D4); NULL si el cupo es 0. No se recorta por encima de 100 %.
-- @soloHabilitados = 1 (defecto) lista solo grupos habilitados en su periodo. Orden: aforo descendente (NULL al final).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los posteriores se asignan con SET en su paso), IF con BEGIN/END,
-- sin ISNULL (condiciones IS NULL equivalentes) y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_aforo_grupos_facultad]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @soloHabilitados    BIT              = 1
)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @idFacultad UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @tamanoMaximo INT;
    DECLARE @msgP2 NVARCHAR(500);
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_facultad_decano_interno)
        EXEC dbo.usp_resolver_facultad_decano_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 0, @idFacultad = @idFacultad OUTPUT;
        SET @tamanoMaximo = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO')), '') AS INT);
        -- PASO 2: Validacion de negocio (PAG_001)
        IF @numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
            OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647
        BEGIN
            SET @msgP1 = CAST(@numeroPagina AS NVARCHAR(500));
            SET @msgP2 = CAST(@tamanoPagina AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @msgP1,
                @p_param2 = @msgP2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        -- PASO 3: Validacion de negocio (usp_validar_programa_en_facultad_interno)
        IF @idPrograma IS NOT NULL
        BEGIN
            EXEC dbo.usp_validar_programa_en_facultad_interno @idFacultad = @idFacultad, @idPrograma = @idPrograma;
        END
        -- PASO 4: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_facultad_interno)
        EXEC dbo.usp_resolver_periodo_kpi_facultad_interno @idFacultad = @idFacultad, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 5: Consulta y retorno de resultados
        SELECT
            idGrupo = g.id,
            codigoGrupo = g.codigo,
            idAsignatura = g.idAsignatura,
            nombreAsignatura = g.nombreAsignatura,
            programas = p.nombrePrograma,
            cupoMaximo = g.capacidadMaximaPermitida,
            matriculadosActivos = g.estudiantesActivos,
            cuposDisponibles = g.cuposDisponibles,
            tasaAforo = CAST(IIF(g.capacidadMaximaPermitida IS NULL OR g.capacidadMaximaPermitida = 0, NULL, 100.0 * g.estudiantesActivos / g.capacidadMaximaPermitida) AS DECIMAL(7,2)),
            grupoEstaHabilitado = CAST(g.grupoEstaHablitado AS BIT),
            totalRegistros = COUNT(*) OVER()
        -- CULM-001 B2NM (R5): 1 fila por grupo; idPrograma/nombrePrograma = primer programa del ambito, nombrePrograma lista todos.
        FROM dbo.uv_grupo g
        CROSS APPLY (SELECT TOP 1 id = x.id,
                                  nombrePrograma = (SELECT STRING_AGG(y.nombrePrograma, N', ') WITHIN GROUP (ORDER BY y.nombrePrograma)
                                                    FROM dbo.uv_grupo_programa gy
                                                    INNER JOIN dbo.uv_programa y ON y.id = gy.idPrograma
                                                    WHERE gy.idGrupo = g.id AND y.idFacultad = @idFacultad)
                     FROM dbo.uv_grupo_programa gp
                     INNER JOIN dbo.uv_programa x ON x.id = gp.idPrograma
                     WHERE gp.idGrupo = g.id AND x.idFacultad = @idFacultad AND (@idPrograma IS NULL OR x.id = @idPrograma)
                     ORDER BY x.nombrePrograma, x.id) p
        WHERE g.idPeriodoAcademico = @idPeriodo
          AND (@soloHabilitados = 0 OR g.grupoEstaHablitado = 1)
        ORDER BY IIF(g.capacidadMaximaPermitida IS NULL OR g.capacidadMaximaPermitida = 0, 1, 0) ASC,
                 100.0 * g.estudiantesActivos / NULLIF(g.capacidadMaximaPermitida, 0) DESC,
                 g.codigo ASC, g.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_alerta_temprana_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_alerta_temprana_programa (HU066, HU070). READ_QUERY_RESULTSET paginado. Solo lectura.
-- Una fila por persona: % = el mayor de sus matriculas activas, faltas = suma, clasificacion = la peor (D6).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los posteriores se asignan con SET en su paso) y TRY/CATCH de lectura
-- que relanza. Mismo resultado y mismo plan (OPTION (RECOMPILE)).
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_alerta_temprana_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @semaforo           NVARCHAR(5)      = NULL,
    @filtroTexto        NVARCHAR(100)    = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @filtro NVARCHAR(100) = NULLIF(TRIM(@filtroTexto), '');
    DECLARE @tamanoMaximo INT;
    DECLARE @msgP2 NVARCHAR(500);
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        SET @tamanoMaximo = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO')), '') AS INT);
        -- PASO 2: Validacion de negocio (PAG_001)
        IF @numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
            OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647
        BEGIN
            SET @msgP1 = CAST(@numeroPagina AS NVARCHAR(500));
            SET @msgP2 = CAST(@tamanoPagina AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @msgP1,
                @p_param2 = @msgP2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        -- PASO 3: Validacion de negocio (GEN_002)
        IF @semaforo IS NOT NULL AND @semaforo NOT IN (N'VERDE', N'AMBAR', N'ROJO')
        BEGIN
            SET @msgP1 = CAST(N'semaforo' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 5: Consulta y retorno de resultados
        WITH persona AS (
            SELECT  r.idEstudiante,
                    totalMatriculasActivas = COUNT(*),
                    porcentajeInasistencia = MAX(r.porcentajeInasistencia),
                    faltasSinJustaCausa = SUM(r.faltasSinJustaCausa),
                    tomasDictadas = SUM(r.tomasDictadas),
                    horasDictadas = SUM(r.horasDictadas),
                    horasFalta = SUM(r.horasFalta),
                    peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
            FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
            WHERE   r.idPrograma = @idPrograma AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante = N'A'
            GROUP BY r.idEstudiante
        )
        -- PASO 6: Consulta y retorno de resultados
        SELECT
            idEstudiante = pe.idEstudiante,
            nombreCompleto = u.nombreCompleto,
            numeroIdentificacion = u.numeroIdentificacion,
            correo = u.correo,
            totalMatriculasActivas = pe.totalMatriculasActivas,
            porcentajeInasistencia = pe.porcentajeInasistencia,
            faltasSinJustaCausa = pe.faltasSinJustaCausa,
            codigoPermanencia = CASE pe.peor WHEN 3 THEN N'PERDIDA' WHEN 2 THEN N'RIESGO' ELSE N'REGULAR' END,
            semaforo = CASE pe.peor WHEN 3 THEN N'ROJO' WHEN 2 THEN N'AMBAR' ELSE N'VERDE' END,
            totalRegistros = COUNT(*) OVER(),
            -- CULM-001 B.2 (NB-2): unidades de la inasistencia por horas
            tomasDictadas = pe.tomasDictadas,
            horasDictadas = pe.horasDictadas,
            horasFalta = pe.horasFalta
        FROM persona pe
        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = pe.idEstudiante
        INNER JOIN dbo.uv_usuario u ON u.id = ei.idUsuario
        WHERE (@semaforo IS NULL OR (CASE pe.peor WHEN 3 THEN N'ROJO' WHEN 2 THEN N'AMBAR' ELSE N'VERDE' END) = @semaforo)
          AND (@filtro IS NULL
               OR CHARINDEX(@filtro, u.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
               OR CHARINDEX(@filtro, CONVERT(NVARCHAR(20), u.numeroIdentificacion)) > 0
               OR CHARINDEX(@filtro, u.correo COLLATE Latin1_General_100_CI_AI) > 0)
        ORDER BY pe.porcentajeInasistencia DESC, u.nombreCompleto ASC, pe.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
        OPTION (RECOMPILE); -- @idPrograma/@idPeriodo se resuelven en los pasos 1 y 4 y los filtros son opcionales: sin RECOMPILE ~240 s con 5000 estudiantes
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_alertas_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_alertas_estudiante (CULM-001 C.1, HU026C/HU013; CONTRACT §2.5.3, SUPUESTO-C-13, N-3)
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla). RBAC ESTUDIANTE: solo sus alertas (todas sus matriculas,
-- tambien CI). @idGrupo sin matricula propia -> SEC_002. @soloVigentes = 1 -> alertas vigentes de matriculas activas (contador del
-- menu); @soloNoLeidas -> fechaLecturaUtc IS NULL. Columnas de uv_alerta_inasistencia sin ids de usuario ni de docente, mas
-- porcentajeActual, umbralPerdidaActual y totalRegistros. Nunca columnas de la revision. Orden estaLeida ASC, fechaCruceUtc DESC.
-- ============================================================================
-- E2E H-16 (2026-12-03, migracion 93): codigoMensajeUsuario sigue la regla anterior (mismas columnas y orden).
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, matricula del estudiante por
-- uv_estudiante_grupo_registro/uv_estudiante_identidad (antes, las tablas) y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_alertas_estudiante]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20,
    @soloNoLeidas      BIT = 0,
    @soloVigentes      BIT = 0,
    @idGrupo           UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: Validar perfil ESTUDIANTE del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ES', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: Grupo del propio estudiante (SEC_002)
        IF @estadoResultado = 1 AND @idGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_estudiante_identidad e ON e.id = eg.idEstudiante WHERE eg.idGrupo = @idGrupo AND e.idUsuario = @idUsuarioDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SEC_002', @p_param1 = 'Grupo del estudiante',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 6: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: Consulta paginada de las alertas del estudiante
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            id = a.id, idEstudianteGrupo = a.idEstudianteGrupo, idEstudiante = a.idEstudiante, nombreCompletoEstudiante = a.nombreCompletoEstudiante,
            idGrupo = a.idGrupo, codigoGrupo = a.codigoGrupo, nombreGrupo = a.nombreGrupo, idAsignatura = a.idAsignatura, nombreAsignatura = a.nombreAsignatura,
            idPeriodoAcademico = a.idPeriodoAcademico, codigoEstadoMatricula = a.codigoEstadoMatricula,
            idTipo = a.idTipo, codigoTipo = a.codigoTipo, nombreTipo = a.nombreTipo, nivel = a.nivel,
            -- E2E H-16 (migracion 93): una alerta de nivel menor con la matricula YA en perdida (porcentaje vigente >= umbral de perdida de la
            -- misma vista) lleva el codigo de mensaje del tipo que crea la revision, para no decir "si llegas al 20 %" estando por encima.
            codigoMensajeUsuario = IIF(tp.nivel IS NOT NULL AND a.nivel < tp.nivel AND r.porcentajeInasistencia >= r.umbralPerdida, tp.codigoMensajeUsuario, a.codigoMensajeUsuario),
            idEstado = a.idEstado, codigoEstado = a.codigoEstado, estaVigente = a.estaVigente,
            porcentajeCruce = a.porcentajeCruce, umbralCruce = a.umbralCruce, horasFaltaCruce = a.horasFaltaCruce, horasDictadasCruce = a.horasDictadasCruce,
            fechaCruceUtc = a.fechaCruceUtc, porcentajeUltimaEvaluacion = a.porcentajeUltimaEvaluacion, fechaUltimaEvaluacionUtc = a.fechaUltimaEvaluacionUtc,
            fechaLecturaUtc = a.fechaLecturaUtc, estaLeida = a.estaLeida,
            porcentajeActual = r.porcentajeInasistencia,
            umbralPerdidaActual = r.umbralPerdida,
            totalRegistros = COUNT(1) OVER(),
            -- CIERRE-W3I: nivel de permanencia vigente (REGULAR/RIESGO/PERDIDA) con la unica regla y los umbrales del catalogo
            codigoPermanenciaActual = r.codigoPermanencia
        FROM dbo.uv_alerta_inasistencia a
        LEFT JOIN dbo.uv_resumen_asistencia_estudiante_grupo r ON r.idEstudianteGrupo = a.idEstudianteGrupo
        OUTER APPLY (SELECT TOP 1 t.nivel, t.codigoMensajeUsuario FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1 ORDER BY t.nivel) tp
        WHERE a.idUsuarioEstudiante = @idUsuarioDefecto
          AND (@idGrupo IS NULL OR a.idGrupo = @idGrupo)
          AND (@soloNoLeidas IS NULL OR @soloNoLeidas = 0 OR a.fechaLecturaUtc IS NULL)
          AND (@soloVigentes IS NULL OR @soloVigentes = 0 OR (a.estaVigente = 1 AND a.codigoEstadoMatricula = @codigoInscrita))
        ORDER BY a.estaLeida ASC, a.fechaCruceUtc DESC, a.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_asistencias_toma_filtrada_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_asistencias_toma_filtrada_paginado (PAG-SERVIDOR lote 6, 2026-12-07; GET /tomas/{id}/asistencias/filtradas)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla: GEN_002,
-- SEC_001, PAG_001, TOM_001, SEC_002). RBAC DOCENTE titular de la sesion de la toma (mismas validaciones que
-- usp_consultar_asistencias_toma_paginado). Toma de asistencia con la busqueda, el filtro por estado y los conteos resueltos en
-- la BD (antes el navegador pedia todas las paginas y filtraba, contaba y buscaba).
-- Filas: matriculas ACTIVAS (MATRICULA/ESTADO_INSCRITA) del grupo con su detalle en la toma (estado NULL sin registro), orden
-- nombreCompletoEstudiante, idEstudiante.
--   esFaltante = sin registro o SJC (misma regla que uv_faltantes_toma); fueMarcadoAlCerrar = SJC que inserto el cierre de la toma.
--   @filtroEstado: NULL o TODOS, AN, SJC, EX, SIN (sin registro) o POR_VALIDAR (esFaltante = 1); otro valor GEN_002.
--   @busqueda: sin tildes ni mayusculas sobre el nombre del estudiante.
--   totalRegistros: filas que cumplen el filtro. Conteos de TODA la toma (sin filtro) en cada fila: totalEstudiantes,
--   totalPresentes, totalAusentes, totalExcusas, totalSinRegistro y totalMarcadosAlCerrar.
--   Pagina vacia: una sola fila con idEstudiante NULL que trae los conteos y totalRegistros = total filtrado (0 si nada coincide;
--   mayor que 0 si la pagina pedida queda fuera de rango).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asistencias_toma_filtrada_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idToma            UNIQUEIDENTIFIER,
    @filtroEstado      VARCHAR(20)   = NULL,
    @busqueda          NVARCHAR(100) = NULL,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idSesion UNIQUEIDENTIFIER;
    DECLARE @idGrupoDescartado UNIQUEIDENTIFIER;
    DECLARE @codigoActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @filtro VARCHAR(20) = NULLIF(UPPER(TRIM(@filtroEstado)), '');
    DECLARE @patron NVARCHAR(220);
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
    DECLARE @totalEstudiantes INT = 0, @totalPresentes INT = 0, @totalAusentes INT = 0, @totalExcusas INT = 0,
            @totalSinRegistro INT = 0, @totalMarcadosAlCerrar INT = 0;
    DECLARE @Base TABLE (idEstudiante UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, nombreCompletoEstudiante NVARCHAR(400) NULL,
        codigoRazonCausa NVARCHAR(10) NULL, registradoPorEstudiante BIT NULL, fechaRegistroUtc DATETIME2(0) NULL,
        esFaltante BIT NOT NULL, fueMarcadoAlCerrar BIT NOT NULL);
    DECLARE @Pagina TABLE (orden INT IDENTITY(1,1), idEstudiante UNIQUEIDENTIFIER NULL, nombreCompletoEstudiante NVARCHAR(400) NULL,
        codigoRazonCausa NVARCHAR(10) NULL, registradoPorEstudiante BIT NULL, fechaRegistroUtc DATETIME2(0) NULL,
        esFaltante BIT NULL, fueMarcadoAlCerrar BIT NULL, totalRegistros INT NOT NULL);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Ejecutor y perfil docente (GEN_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 0, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 3: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: Filtro de estado del catalogo cerrado (GEN_002)
        IF @estadoResultado = 1 AND @filtro IS NOT NULL AND @filtro NOT IN ('TODOS', 'AN', 'SJC', 'EX', 'SIN', 'POR_VALIDAR')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'filtroEstado',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 5: Toma existente (TOM_001) y titularidad del docente sobre la sesion
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 0, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 6: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: Estudiantes activos con su registro en la toma
        INSERT INTO @Base (idEstudiante, nombreCompletoEstudiante, codigoRazonCausa, registradoPorEstudiante, fechaRegistroUtc,
                           esFaltante, fueMarcadoAlCerrar)
        SELECT
            eg.idEstudiante,
            eg.nombreCompletoEstudiante,
            rc.codigo,
            d.registradoPorEstudiante,
            d.fechaRegistroUtc,
            CAST(IIF(d.idDetalle IS NULL OR rc.codigo = N'SJC', 1, 0) AS BIT),
            CAST(IIF(d.idDetalle IS NOT NULL AND rc.codigo = N'SJC' AND d.registradoPorEstudiante = 0
                     AND t.fechaCierreUtc IS NOT NULL AND d.fechaRegistroUtc = t.fechaCierreUtc, 1, 0) AS BIT)
        FROM dbo.uv_toma_asistencia_registro t
        INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = s.idGrupo AND eg.codigoEstadoEstudiante = @codigoActiva
        OUTER APPLY (
            SELECT TOP 1 idDetalle = da.id, razonCausa = da.idRazonCausa, da.registradoPorEstudiante, da.fechaRegistroUtc
            FROM dbo.uv_asistencia_registro a
            INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = t.id
            WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = t.idSesion
        ) d
        LEFT JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
        WHERE t.id = @idTomaDefecto;

        -- PASO 8: Conteos de toda la toma (sin filtro ni busqueda; COUNT da 0 sin estudiantes, nunca NULL)
        SELECT
            @totalEstudiantes      = COUNT(1),
            @totalPresentes        = COUNT(CASE WHEN b.codigoRazonCausa = N'AN' THEN 1 END),
            @totalAusentes         = COUNT(CASE WHEN b.codigoRazonCausa = N'SJC' THEN 1 END),
            @totalExcusas          = COUNT(CASE WHEN b.codigoRazonCausa = N'EX' THEN 1 END),
            @totalSinRegistro      = COUNT(CASE WHEN b.codigoRazonCausa IS NULL THEN 1 END),
            @totalMarcadosAlCerrar = COUNT(CASE WHEN b.fueMarcadoAlCerrar = 1 THEN 1 END)
        FROM @Base b;

        -- PASO 9: Filtro y busqueda (patron con comodines escapados; sin busqueda CONCAT deja '%%', que acepta cualquier nombre). Los conteos del
        --         PASO 8 ya quedaron calculados sobre toda la toma; aqui @Base se reduce a las filas que cumplen el filtro (el total filtrado
        --         se lee de @Base aunque la pagina pedida quede vacia: PAG-E2E F2).
        SET @patron = CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%');
        DELETE b
        FROM @Base b
        WHERE NOT EXISTS (
            SELECT 1 FROM @Base c
            WHERE c.idEstudiante = b.idEstudiante
              AND (@filtro IS NULL OR @filtro = 'TODOS'
                   OR (@filtro = 'SIN' AND c.codigoRazonCausa IS NULL)
                   OR (@filtro = 'POR_VALIDAR' AND c.esFaltante = 1)
                   OR (@filtro IN ('AN', 'SJC', 'EX') AND c.codigoRazonCausa = @filtro))
              AND (UPPER(c.nombreCompletoEstudiante) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'));

        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        INSERT INTO @Pagina (idEstudiante, nombreCompletoEstudiante, codigoRazonCausa, registradoPorEstudiante, fechaRegistroUtc,
                             esFaltante, fueMarcadoAlCerrar, totalRegistros)
        SELECT b.idEstudiante, b.nombreCompletoEstudiante, b.codigoRazonCausa, b.registradoPorEstudiante, b.fechaRegistroUtc,
               b.esFaltante, b.fueMarcadoAlCerrar, COUNT(1) OVER()
        FROM @Base b
        ORDER BY b.nombreCompletoEstudiante ASC, b.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 10: Sin filas en la pagina: una fila sin estudiante que lleva los conteos y el total filtrado (con la pagina fuera de rango
        --          el total no es 0: PAG-E2E F2)
        IF NOT EXISTS (SELECT 1 FROM @Pagina)
        BEGIN
            INSERT INTO @Pagina (totalRegistros) SELECT COUNT(1) FROM @Base;
        END

        -- PASO 11: Resultado
        SELECT
            idEstudiante             = p.idEstudiante,
            nombreCompletoEstudiante = p.nombreCompletoEstudiante,
            codigoRazonCausa         = p.codigoRazonCausa,
            registradoPorEstudiante  = p.registradoPorEstudiante,
            fechaRegistroUtc         = p.fechaRegistroUtc,
            esFaltante               = p.esFaltante,
            fueMarcadoAlCerrar       = p.fueMarcadoAlCerrar,
            totalRegistros           = p.totalRegistros,
            totalEstudiantes         = @totalEstudiantes,
            totalPresentes           = @totalPresentes,
            totalAusentes            = @totalAusentes,
            totalExcusas             = @totalExcusas,
            totalSinRegistro         = @totalSinRegistro,
            totalMarcadosAlCerrar    = @totalMarcadosAlCerrar
        FROM @Pagina p
        ORDER BY p.orden;
    END TRY
    BEGIN CATCH
        -- PASO 12: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_asistencias_toma_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_asistencias_toma_paginado (CULM-001 B.2, HU175; CONTRACT §2.8.4, §3.2.5 GET /tomas/{id}/asistencias)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001, TOM_001, SEC_002). RBAC DOCENTE titular de la sesion de la toma. Filas: matriculas ACTIVAS
-- (MATRICULA/ESTADO_INSCRITA) del grupo con su detalle en la toma (LEFT: estado NULL si no hay registro), orden
-- nombreCompletoEstudiante, + totalRegistros. @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asistencias_toma_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idToma            UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idSesion UNIQUEIDENTIFIER;
    DECLARE @idGrupoDescartado UNIQUEIDENTIFIER;
    DECLARE @codigoActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Ejecutor y perfil docente (GEN_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 0, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 3: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: Toma existente (TOM_001) y titularidad del docente sobre la sesion
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 0, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 5: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: Pagina de estudiantes activos con su registro en la toma
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            idEstudiante             = eg.idEstudiante,
            nombreCompletoEstudiante = eg.nombreCompletoEstudiante,
            codigoRazonCausa         = rc.codigo,
            registradoPorEstudiante  = d.registradoPorEstudiante,
            fechaRegistroUtc         = d.fechaRegistroUtc,
            totalRegistros           = COUNT(1) OVER()
        FROM dbo.uv_toma_asistencia_registro t
        INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = s.idGrupo AND eg.codigoEstadoEstudiante = @codigoActiva
        OUTER APPLY (
            SELECT TOP 1 razonCausa = da.idRazonCausa, da.registradoPorEstudiante, da.fechaRegistroUtc
            FROM dbo.uv_asistencia_registro a
            INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = t.id
            WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = t.idSesion
        ) d
        LEFT JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
        WHERE t.id = @idTomaDefecto
        ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_bitacora_estudiante_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_bitacora_estudiante_programa (HU067). READ_QUERY_RESULTSET paginado. Solo lectura.
-- Sesiones vencidas de los grupos del programa en los que el estudiante esta (o estuvo) matriculado, la mas reciente primero.
-- asistio = NULL cuando la sesion vencida no tiene registro de ese estudiante.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): DECLARE en la cabecera (los que dependen de un paso se asignan con SET) y TRY/CATCH de
-- lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_bitacora_estudiante_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idEstudiante       UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @msgP2 NVARCHAR(500);
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @tamanoMaximo INT = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO')), '') AS INT);
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY

        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 0, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        -- PASO 2: Validacion de negocio (usp_validar_estudiante_en_programa_interno)
        EXEC dbo.usp_validar_estudiante_en_programa_interno @idEstudiante = @idEstudiante, @idPrograma = @idPrograma;
        -- PASO 3: Validacion de negocio (PAG_001)
        IF @numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
            OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647
        BEGIN
            SET @msgP1 = CAST(@numeroPagina AS NVARCHAR(500));
            SET @msgP2 = CAST(@tamanoPagina AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @msgP1,
                @p_param2 = @msgP2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        -- PASO 4: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 5: Consulta y retorno de resultados
        SELECT
            idSesion = s.id,
            numeroSesion = s.numero,
            nombreSesion = s.nombre,
            fechaHoraInicio = s.fechaHoraInicio,
            fechaHoraFin = s.fechaHoraFin,
            idGrupo = g.id,
            codigoGrupo = g.codigo,
            idAsignatura = g.idAsignatura,
            nombreAsignatura = g.nombreAsignatura,
            asistio = d.asistio,
            codigoRazonCausa = d.codigoRazonCausa,
            nombreRazonCausa = d.nombreRazonCausa,
            totalRegistros = COUNT(*) OVER()
        FROM dbo.uv_estudiante_grupo eg
        INNER JOIN dbo.uv_cumplimiento_sesion_grupo c ON c.idGrupo = eg.idGrupo AND c.estaVencida = 1
        INNER JOIN dbo.uv_sesion_v2 s ON s.id = c.idSesion
        INNER JOIN dbo.uv_grupo g ON g.id = eg.idGrupo
        -- CULM-001 B.2 (CONTRACT §2.9): estado consolidado de la sesion (uv_asistencia_sesion_horas): una fila aunque haya varias tomas
        OUTER APPLY (
            SELECT TOP 1 asistio = CAST(IIF(h.codigoRazonCausaConsolidado = N'AN', 1, 0) AS BIT),
                   codigoRazonCausa = rc.codigo, nombreRazonCausa = rc.nombre, h.horasFalta
            FROM dbo.uv_asistencia_sesion_horas h
            LEFT JOIN dbo.uv_razon_causa rc ON rc.codigo = h.codigoRazonCausaConsolidado
            WHERE h.idEstudianteGrupo = eg.id AND h.idSesion = s.id AND h.codigoRazonCausaConsolidado IS NOT NULL
        ) d
        WHERE eg.idEstudiante = @idEstudiante
          AND EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = c.idGrupo AND gp.idPrograma = @idPrograma)
          AND c.idPeriodoAcademico = @idPeriodo
        ORDER BY s.fechaHoraInicio DESC, s.id DESC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_dias_festivos.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_dias_festivos (CULM-001 B.1; CONTRACT §2.7.7, §3.2.2 GET /admin/festivos)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 ante validacion fallida).
-- RBAC ADMINISTRADOR. Filas de uv_dia_festivo del anio (solo activos salvo @incluirInactivos = 1) + datos de la
-- ultima carga del anio (uv_carga_dia_festivo.esUltimaCargaAnio = 1): fuenteUltimaCarga, fechaUltimaCargaUtc,
-- diferenciasCalculoLocal, y totalRegistros = COUNT(1) OVER(). El administrador ve y recarga, pero no edita.
-- Paginacion: @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001); anio fuera de
-- FESTIVOS/ANIO_MINIMO..ANIO_MAXIMO: FES_001.
-- ============================================================================
-- SKILLS-BD lote 9 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH de lectura que relanza (los rechazos siguen saliendo como THROW 51000); sin ISNULL (un IIF equivalente). Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_dias_festivos]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @anio              INT,
    @incluirInactivos  BIT = 0,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @anioMinimo           INT = dbo.ufn_obtener_parametro_int(NULL, 'FESTIVOS', 'ANIO_MINIMO');
    DECLARE @anioMaximo           INT = dbo.ufn_obtener_parametro_int(NULL, 'FESTIVOS', 'ANIO_MAXIMO');
    DECLARE @incluir              BIT = IIF(@incluirInactivos IS NULL, 0, @incluirInactivos);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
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

        -- PASO 3: Perfil ADMINISTRADOR
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Anio dentro del rango parametrizado (FES_001)
        IF @estadoResultado = 1 AND (@anio IS NULL OR @anioMinimo IS NULL OR @anioMaximo IS NULL OR @anio < @anioMinimo OR @anio > @anioMaximo)
        BEGIN
            SET @p1 = IIF(@anio IS NULL, N'NULL', CONVERT(NVARCHAR(20), @anio));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FES_001', @p_param1 = @p1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: Paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 6: Rechazo: THROW 51000 con el mensaje tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: Pagina de festivos del anio con la ultima carga
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        SELECT
            id                      = df.id,
            fecha                   = df.fecha,
            anio                    = df.anio,
            nombre                  = df.nombre,
            fuente                  = df.fuente,
            estaActivo              = df.estaActivo,
            fechaCargaUtc           = df.fechaCargaUtc,
            idCorrelacionCarga      = df.idCorrelacionCarga,
            fuenteUltimaCarga       = uc.fuente,
            fechaUltimaCargaUtc     = uc.fechaCargaUtc,
            diferenciasCalculoLocal = uc.diferenciasCalculoLocal,
            totalRegistros          = COUNT(1) OVER()
        FROM dbo.uv_dia_festivo df
        OUTER APPLY (
            SELECT TOP 1 c.fuente, c.fechaCargaUtc, c.diferenciasCalculoLocal
            FROM dbo.uv_carga_dia_festivo c
            WHERE c.anio = df.anio AND c.esUltimaCargaAnio = 1
        ) uc
        WHERE df.anio = @anio
          AND (@incluir = 1 OR df.estaActivo = 1)
        ORDER BY df.fecha ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_estudiantes_facultad_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_estudiantes_facultad_paginado (HU104 directorio, HU105 busqueda)
--
-- Directorio consolidado de los estudiantes de la facultad del decano ejecutor: una fila por estudiante con
-- los programas en que esta matriculado y su numero de grupos. @busqueda compara contra nombre y documento.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de paginacion se propagan con THROW (DBCODE=PAG_001).
-- Ambito: filas de uv_auth_estudiante (fail-closed sin contexto) restringidas a las facultades cuyo decano es
-- el ejecutor; cualquier otro usuario recibe 0 filas.
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- MEJORAS-SERGIO-2026-11-18: codigoTipoIdentificacion (sigla del tipo de documento) al final del resultset (cambio aditivo).
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): DECLARE en la cabecera, PASO n, facultad del decano por uv_facultad/uv_decano_identidad
-- (antes, las tablas) y comentario del CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_estudiantes_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @estaActivo         BIT              = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @busquedaFiltro       NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @offset               INT;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion y el ejecutor (VAL_001)
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 2: Validar la paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: Rechazo de validacion
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Fijar el contexto del ejecutor para las vistas uv_auth_*
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        -- PASO 5: Consulta y retorno de resultados (estudiantes de la facultad del decano)
        WITH matriculas AS (
            SELECT  e.id, e.idUsuario, e.numeroIdentificacion, e.nombreCompleto, e.estaActivoUsuario,
                    e.idPrograma, e.nombrePrograma, e.idGrupo
            FROM    dbo.uv_auth_estudiante e
            WHERE   e.idFacultad IN (
                        SELECT f.id FROM dbo.uv_facultad f INNER JOIN dbo.uv_decano_identidad di ON di.id = f.idDecano
                        WHERE di.idUsuario = @idUsuarioDefecto
                    )
               AND  (@idPrograma IS NULL OR e.idPrograma = @idPrograma)
        ),
        estudiantes AS (
            SELECT  id, idUsuario, numeroIdentificacion, nombreCompleto, estaActivoUsuario,
                    COUNT(DISTINCT idGrupo) AS totalGrupos
            FROM    matriculas
            GROUP BY id, idUsuario, numeroIdentificacion, nombreCompleto, estaActivoUsuario
        ),
        programas AS (
            SELECT  id, STRING_AGG(CONVERT(NVARCHAR(MAX), nombrePrograma), N', ') WITHIN GROUP (ORDER BY nombrePrograma) AS programas
            FROM    (SELECT DISTINCT id, nombrePrograma FROM matriculas) mp
            GROUP BY id
        )
        SELECT
            es.id                   AS idEstudiante,
            es.idUsuario,
            es.numeroIdentificacion,
            es.nombreCompleto,
            u.correo,
            es.estaActivoUsuario,
            pr.programas,
            es.totalGrupos,
            COUNT(*) OVER()         AS totalRegistros,
            u.TipoIdentificacion    AS codigoTipoIdentificacion
        FROM estudiantes es
        INNER JOIN programas pr ON pr.id = es.id
        LEFT JOIN dbo.uv_usuario u ON u.id = es.idUsuario
        WHERE
            (@estaActivo IS NULL OR es.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, es.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), es.numeroIdentificacion)) > 0
            )
        ORDER BY es.nombreCompleto ASC, es.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 6: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): se restaura el contexto y el error, incluido el
        -- rechazo de validacion, se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO
-- >>> schema/stored-procedures/usp_consultar_faltantes_toma_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_faltantes_toma_paginado (CULM-001 B.2, HU175; CONTRACT §2.8.4, §3.2.5 GET /tomas/{id}/faltantes)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001, TOM_001, SEC_002). RBAC DOCENTE titular de la sesion de la toma. Filas de uv_faltantes_toma de la toma, orden
-- nombreCompletoEstudiante, + totalRegistros. @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_faltantes_toma_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idToma            UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idSesion UNIQUEIDENTIFIER;
    DECLARE @idGrupoDescartado UNIQUEIDENTIFIER;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Ejecutor y perfil docente (GEN_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 0, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 3: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: Toma existente (TOM_001) y titularidad del docente sobre la sesion
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 0, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 5: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: Pagina de faltantes de la toma
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            idToma                   = f.idToma,
            idSesion                 = f.idSesion,
            idGrupo                  = f.idGrupo,
            numeroToma               = f.numeroToma,
            idEstudianteGrupo        = f.idEstudianteGrupo,
            idEstudiante             = f.idEstudiante,
            nombreCompletoEstudiante = f.nombreCompletoEstudiante,
            tieneRegistro            = f.tieneRegistro,
            idDetalleAsistencia      = f.idDetalleAsistencia,
            codigoRazonCausa         = f.codigoRazonCausa,
            fueMarcadoAlCerrar       = f.fueMarcadoAlCerrar,
            totalRegistros           = COUNT(1) OVER()
        FROM dbo.uv_faltantes_toma f
        WHERE f.idToma = @idTomaDefecto
        ORDER BY f.nombreCompletoEstudiante ASC, f.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_faltas_reclamables_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_faltas_reclamables_estudiante (ATA D10, HU026B; ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS J.1)
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla: correlacion, idUsuarioEjecutor GEN_002, RBAC ESTUDIANTE, PAG_001).
-- Solo las faltas reclamables del propio estudiante (uv_falta_reclamable_estudiante): tomas en SJC de sesiones ya avisadas, sin reclamo
-- radicado, con plazo vigente y matricula activa. Columnas de la vista sin idUsuarioEstudiante, mas totalRegistros (COUNT(*) OVER()).
-- Orden fechaHoraFinUtc DESC, numeroToma ASC.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_faltas_reclamables_estudiante]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion y el ejecutor (GEN_002)
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 2: Perfil ESTUDIANTE
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ES', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 3: Validar la paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: Rechazo de validacion
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 5: Faltas reclamables del estudiante ejecutor
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            idEstudianteGrupo = f.idEstudianteGrupo, idGrupo = f.idGrupo, nombreGrupo = f.nombreGrupo,
            idAsignatura = f.idAsignatura, nombreAsignatura = f.nombreAsignatura,
            idSesion = f.idSesion, numeroSesion = f.numeroSesion, fechaHoraInicioUtc = f.fechaHoraInicioUtc, fechaHoraFinUtc = f.fechaHoraFinUtc,
            idToma = f.idToma, numeroToma = f.numeroToma, fechaPuntoControlUtc = f.fechaPuntoControlUtc, fechaLimiteReclamoUtc = f.fechaLimiteReclamoUtc,
            totalRegistros = COUNT(1) OVER()
        FROM dbo.uv_falta_reclamable_estudiante f
        WHERE f.idUsuarioEstudiante = @idUsuarioDefecto
        ORDER BY f.fechaHoraFinUtc DESC, f.numeroToma ASC, f.idToma ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_periodos_academicos_consulta_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_periodos_academicos_consulta_paginado (PAG-SERVIDOR lote 4, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Pantallas de periodos (administrador, decano y coordinador) con la busqueda, el estado y la paginacion resueltos en la BD (antes
-- GET /coordinador/periodos-academicos devolvia todos y el navegador filtraba, ordenaba y paginaba). Mismas columnas que la lista
-- completa (uv_periodo_academico), ordenadas de la mas reciente a la mas antigua (fechaInicio DESC, id), como las mostraba el portal.
-- @busqueda: sin tildes ni mayusculas sobre el codigo o el nombre del periodo.
-- @estado: PLANEACION, ACTIVO o CERRADO (el que calcula uv_periodo_academico); NULL todos.
-- Validacion compartida (correlacion, ejecutor, RBAC AD,DE,CD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_periodos_academicos_consulta_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estado         VARCHAR(20)      = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @estadoFiltro            VARCHAR(20);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD,DE,CD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD,DE,CD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: patron de busqueda (comodines escapados) y estado normalizado
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
        SET @estadoFiltro = NULLIF(UPPER(TRIM(@estado)), '');

        -- PASO 3.1 (E2E F8): un estado fuera de los tres del catalogo (PERIODO/ESTADO_*) es una entrada invalida, no una lista vacia (GEN_002 -> 400)
        IF @estadoFiltro IS NOT NULL
           AND @estadoFiltro NOT IN (CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
                                     CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
                                     CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'estado',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: filas filtradas y paginadas
        SELECT  id                = pa.id,
                idInstitucion     = pa.idInstitucion,
                nombreInstitucion = pa.nombreInstitucion,
                nombre            = pa.nombre,
                codigo            = pa.codigo,
                fechaInicio       = pa.fechaInicio,
                fechaFin          = pa.fechaFin,
                anio              = pa.anio,
                estado            = pa.estado,
                totalRegistros    = COUNT(*) OVER()
        FROM    dbo.uv_periodo_academico pa
        WHERE   (@patron IS NULL
                 OR UPPER(pa.codigo) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(pa.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estadoFiltro IS NULL OR pa.estado = @estadoFiltro)
        ORDER BY pa.fechaInicio DESC, pa.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_periodos_academicos_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- CULM-001 D.9-a (CONTRACT D §11.1/§11.2, F-ADM-030): periodos academicos de la institucion del ADMINISTRADOR, paginados, con
-- esVigente = 1 cuando la fecha local de hoy (TIEMPO/ZONA_HORARIA_SQLSERVER) esta entre fechaInicio y fechaFin (ambas inclusive).
-- Perfil e institucion los resuelve usp_resolver_institucion_gestor_periodo_interno (SEC_001 si no es administrador; PER_005 si no
-- tiene institucion activa). Tamano de pagina entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001). Las fallas se propagan con THROW.
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros).
-- =============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO n, IF con BEGIN/END y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_periodos_academicos_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT,
    @tamanoPagina      INT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @zona NVARCHAR(128) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
    DECLARE @hoy DATE;
    DECLARE @idInstitucion UNIQUEIDENTIFIER;
    DECLARE @offset INT;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001', @p_param1 = N'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 3: paginacion valida (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001', @p_param1 = @numeroPagina, @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 4: institucion del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_resolver_institucion_gestor_periodo_interno
                @idUsuario = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto,
                @idInstitucion = @idInstitucion OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: periodos de la institucion con su vigencia, paginados
        SET @hoy = CAST((SYSUTCDATETIME() AT TIME ZONE 'UTC') AT TIME ZONE @zona AS DATE);
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        SELECT
            id                = pa.id,
            idInstitucion     = pa.idInstitucion,
            nombreInstitucion = pa.nombreInstitucion,
            nombre            = pa.nombre,
            codigo            = pa.codigo,
            fechaInicio       = pa.fechaInicio,
            fechaFin          = pa.fechaFin,
            anio              = pa.anio,
            esVigente         = CAST(IIF(pa.fechaInicio <= @hoy AND pa.fechaFin >= @hoy, 1, 0) AS BIT),
            totalRegistros    = COUNT(1) OVER()
        FROM dbo.uv_periodo_academico pa
        WHERE pa.idInstitucion = @idInstitucion
        ORDER BY pa.fechaInicio DESC, pa.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_programas_academicos.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_programas_academicos (HU108, solo listado de programas)
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de paginacion se propagan con THROW (DBCODE=PAG_001).
-- Ambito: las filas salen de uv_auth_programa (fail-closed sin contexto de ejecutor).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
-- SKILLS-BD lote 4 (2026-11-25): DECLARE en la cabecera (antes, dentro del BEGIN) y comentario del CATCH de lectura;
-- mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_programas_academicos]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @nombre             NVARCHAR(100)    = NULL,
    @estaActivo         BIT              = NULL,
    @idTipoPrograma     UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @nombreFiltro         NVARCHAR(100) = NULLIF(TRIM(@nombre), '');
    DECLARE @offset               INT;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validacion de negocio (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: Validacion de negocio (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 4: Validacion de entrada
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        -- PASO 5: Fijar el contexto del ejecutor para las vistas uv_auth_*
        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        -- PASO 6: Consulta y retorno de resultados
        SELECT
            p.id,
            p.nombrePrograma,
            p.idFacultad,
            p.nombreFacultad,
            p.idCoordinador,
            p.nombreCoordinador,
            p.estaActivoPrograma,
            p.idTipoPrograma,
            p.nombreTipoPrograma,
            p.idModalidad,
            p.nombreModalidad,
            p.idJornada,
            p.nombreJornada,
            COUNT(*) OVER() AS totalRegistros
        FROM dbo.uv_auth_programa p
        WHERE
            (@nombreFiltro IS NULL OR CHARINDEX(@nombreFiltro, p.nombrePrograma COLLATE Latin1_General_100_CI_AI) > 0)
            AND (@estaActivo IS NULL OR p.estaActivoPrograma = @estaActivo)
            AND (@idTipoPrograma IS NULL OR p.idTipoPrograma = @idTipoPrograma)
        ORDER BY p.nombrePrograma ASC, p.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 7: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): se restaura el contexto y el error, incluido el
        -- rechazo de validacion, se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO
-- >>> schema/stored-procedures/usp_consultar_programas_institucion_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_programas_institucion_paginado (CULM-001 D.4, HU156; CONTRACT §5.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001). Programas ACTIVOS de la institucion del ADMINISTRADOR (el ambito esta aqui: Administrador.institucion), para el
-- selector de programa de la admision. Filtros opcionales: @texto (contiene, en el nombre del programa) y @idFacultad.
-- Columnas: id, nombre, idFacultad, nombreFacultad, totalRegistros (COUNT(1) OVER()). Orden nombreFacultad, nombre.
-- Programa no tiene columna de codigo en el modelo vigente, por eso no se devuelve. @tamanoPagina entre 1 y
-- PAGINACION/TAMANO_MAXIMO. Solo lectura.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n, IF con BEGIN/END, administrador por
-- uv_administrador_registro (antes, la tabla) y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_programas_institucion_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50,
    @texto             NVARCHAR(100) = NULL,
    @idFacultad        UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @textoFiltro          NVARCHAR(100) = NULLIF(TRIM(@texto), N'');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idInstitucion UNIQUEIDENTIFIER;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500);
    DECLARE @p2 NVARCHAR(500);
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
        -- PASO 2: ejecutor obligatorio (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: RBAC ADMINISTRADOR
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'AD', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: paginacion valida (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: institucion del administrador
        SELECT TOP 1 @idInstitucion = a.idInstitucion FROM dbo.uv_administrador_registro a WHERE a.idUsuario = @idUsuarioDefecto ORDER BY a.id;

        -- PASO 7: programas activos de la institucion, filtrados y paginados
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            id             = p.id,
            nombre         = p.nombrePrograma,
            idFacultad     = p.idFacultad,
            nombreFacultad = p.nombreFacultad,
            totalRegistros = COUNT(1) OVER()
        FROM dbo.uv_programa p
        WHERE p.idInstitucion = @idInstitucion
          AND p.estaActivoPrograma = 1
          AND (@idFacultad IS NULL OR p.idFacultad = @idFacultad)
          AND (@textoFiltro IS NULL OR p.nombrePrograma COLLATE Latin1_General_100_CI_AI LIKE CONCAT(N'%', @textoFiltro, N'%'))
        ORDER BY p.nombreFacultad ASC, p.nombrePrograma ASC, p.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_revisiones_cancelacion_coordinador_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_revisiones_cancelacion_coordinador_paginado (CULM-001 C.1; CONTRACT §2.5.7, SUPUESTO-C-14, DEC-020/031)
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla). RBAC COORDINADOR. Revisiones de estudiantes con
-- EstudiantePrograma en un programa vigente del grupo que este en ufn_programas_coordinador(ejecutor): en un grupo mixto el
-- coordinador de un programa no ve a los del otro. Una fila por revision (programa de menor nombre). Filas: uv_revision_cancelacion +
-- idPrograma, nombrePrograma, porcentajeActual, horasFaltaActual, horasDictadasActual, umbralPerdida, esResolutorActual,
-- accionesPermitidas (solo si es resolutor y la matricula esta activa), totalRegistros.
-- @idPrograma ajeno -> COO_003; @idGrupo sin programa comun -> SEC_002; @codigoEstado inexistente -> RCN_002.
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_revisiones_cancelacion_coordinador_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20,
    @soloPendientes    BIT = 0,
    @codigoEstado      NVARCHAR(20) = NULL,
    @idPrograma        UNIQUEIDENTIFIER = NULL,
    @idGrupo           UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: Validar perfil del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'CD', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: Estado de revision existente (RCN_002)
        IF @estadoResultado = 1 AND @codigoEstado IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.uv_estado_revision_cancelacion e WHERE e.codigo = UPPER(TRIM(@codigoEstado)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_002', @p_param1 = @codigoEstado,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 6: Programa del coordinador (COO_003)
        IF @estadoResultado = 1 AND @idPrograma IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioDefecto) pc WHERE pc.idPrograma = @idPrograma)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'COO_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 7: Grupo de un programa del coordinador (SEC_002)
        IF @estadoResultado = 1 AND @idGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo(@idGrupo) pg INNER JOIN dbo.ufn_programas_coordinador(@idUsuarioDefecto) pc ON pc.idPrograma = pg.idPrograma)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SEC_002', @p_param1 = 'Grupo del programa',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 8: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 9: Pagina de revisiones de los programas del coordinador
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            rv.*,
            idPrograma = x.idPrograma,
            nombrePrograma = x.nombre,
            porcentajeActual = rs.porcentajeInasistencia,
            horasFaltaActual = rs.horasFalta,
            horasDictadasActual = rs.horasDictadas,
            umbralPerdida = rs.umbralPerdida,
            esResolutorActual = CAST(res.esResolutor AS BIT),
            accionesPermitidas = CASE WHEN res.esResolutor = 1 AND rv.codigoEstadoMatricula = @codigoInscrita THEN ISNULL(acc.acciones, N'') ELSE N'' END, -- ISNULL sobre agregacion (permitido): STRING_AGG
            totalRegistros = COUNT(1) OVER(),
            -- CIERRE-W3I: nivel de permanencia vigente (REGULAR/RIESGO/PERDIDA) con la unica regla y los umbrales del catalogo
            codigoPermanenciaActual = rs.codigoPermanencia
        FROM dbo.uv_revision_cancelacion rv
        CROSS APPLY (
            SELECT TOP 1 idPrograma = p.id, nombre = p.nombrePrograma
            FROM dbo.uv_estudiante_programa_semestre ep
            INNER JOIN dbo.ufn_programas_grupo(rv.idGrupo) pg ON pg.idPrograma = ep.idPrograma
            INNER JOIN dbo.ufn_programas_coordinador(@idUsuarioDefecto) pc ON pc.idPrograma = pg.idPrograma
            INNER JOIN dbo.uv_programa p ON p.id = pg.idPrograma
            WHERE ep.idEstudiante = rv.idEstudiante AND (@idPrograma IS NULL OR p.id = @idPrograma)
            ORDER BY p.nombrePrograma ASC, p.id ASC
        ) x
        OUTER APPLY (
            SELECT esResolutor = CAST(IIF(EXISTS (SELECT 1 FROM dbo.ufn_revision_cancelacion_resolutores(rv.idEstudianteGrupo, rv.idUsuarioDecisionDocente) f WHERE f.idUsuario = @idUsuarioDefecto), 1, 0) AS BIT)
        ) res
        OUTER APPLY (
            SELECT acciones = STRING_AGG(t.codigoDecision, N',') WITHIN GROUP (ORDER BY t.codigoDecision DESC)
            FROM dbo.uv_transicion_revision_cancelacion t WHERE t.idEstadoOrigen = rv.idEstado AND t.esDecisionResolutor = 1
        ) acc
        LEFT JOIN dbo.uv_resumen_asistencia_estudiante_grupo rs ON rs.idEstudianteGrupo = rv.idEstudianteGrupo
        WHERE (@codigoEstado IS NULL OR rv.codigoEstado = UPPER(TRIM(@codigoEstado)))
          AND (@idGrupo IS NULL OR rv.idGrupo = @idGrupo)
          AND (@soloPendientes IS NULL OR @soloPendientes = 0 OR (rv.requiereAccionResolutor = 1 AND res.esResolutor = 1))
        ORDER BY res.esResolutor DESC, rv.requiereAccionResolutor DESC, rv.fechaDecisionDocenteUtc ASC, rv.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 10: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_revisiones_cancelacion_decano_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_revisiones_cancelacion_decano_paginado (CULM-001 C.1; CONTRACT §2.5.7, SUPUESTO-C-14, DEC-043, DEC-065 (1))
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla). RBAC DECANO. SOLO CONSULTA Y AUDITORIA: todas las revisiones (cualquier
-- estado) de los grupos que tienen algun programa de la facultad del decano (ufn_programas_ambito_ejecutor); la decision final es del
-- coordinador, por eso esResolutorActual es siempre 0 y accionesPermitidas siempre vacio. @soloPendientes = revisiones que esperan al
-- resolutor (propuestas). @idPrograma fuera de su facultad -> COO_003; @codigoEstado inexistente -> RCN_002. Mismas columnas que la
-- bandeja del coordinador.
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_revisiones_cancelacion_decano_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20,
    @soloPendientes    BIT = 0,
    @codigoEstado      NVARCHAR(20) = NULL,
    @idPrograma        UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: Validar perfil del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'DE', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: Estado de revision existente (RCN_002)
        IF @estadoResultado = 1 AND @codigoEstado IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.uv_estado_revision_cancelacion e WHERE e.codigo = UPPER(TRIM(@codigoEstado)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_002', @p_param1 = @codigoEstado,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 6: Programa de la facultad del decano (COO_003)
        IF @estadoResultado = 1 AND @idPrograma IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_ambito_ejecutor(@idUsuarioDefecto) a WHERE a.idPrograma = @idPrograma AND a.rol = N'DECANO')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'COO_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 7: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 8: Pagina de revisiones de la facultad del decano
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            rv.*,
            idPrograma = x.idPrograma,
            nombrePrograma = x.nombre,
            porcentajeActual = rs.porcentajeInasistencia,
            horasFaltaActual = rs.horasFalta,
            horasDictadasActual = rs.horasDictadas,
            umbralPerdida = rs.umbralPerdida,
            esResolutorActual = CAST(0 AS BIT),
            accionesPermitidas = CAST(N'' AS NVARCHAR(200)),
            totalRegistros = COUNT(1) OVER(),
            -- CIERRE-W3I: nivel de permanencia vigente (REGULAR/RIESGO/PERDIDA) con la unica regla y los umbrales del catalogo
            codigoPermanenciaActual = rs.codigoPermanencia
        FROM dbo.uv_revision_cancelacion rv
        CROSS APPLY (
            SELECT TOP 1 idPrograma = p.id, nombre = p.nombrePrograma
            FROM dbo.ufn_programas_grupo(rv.idGrupo) pg
            INNER JOIN dbo.ufn_programas_ambito_ejecutor(@idUsuarioDefecto) a ON a.idPrograma = pg.idPrograma AND a.rol = N'DECANO'
            INNER JOIN dbo.uv_programa p ON p.id = pg.idPrograma
            WHERE (@idPrograma IS NULL OR p.id = @idPrograma)
            ORDER BY p.nombrePrograma ASC, p.id ASC
        ) x
        LEFT JOIN dbo.uv_resumen_asistencia_estudiante_grupo rs ON rs.idEstudianteGrupo = rv.idEstudianteGrupo
        WHERE (@codigoEstado IS NULL OR rv.codigoEstado = UPPER(TRIM(@codigoEstado)))
          AND (@soloPendientes IS NULL OR @soloPendientes = 0 OR rv.requiereAccionResolutor = 1)
        ORDER BY rv.requiereAccionResolutor DESC, rv.fechaActualizacionUtc DESC, rv.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 9: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_revisiones_cancelacion_docente_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_revisiones_cancelacion_docente_paginado (DEC-065 (1), HU026C; CONTRACT §2.5.7)
--
-- READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla). RBAC DOCENTE. Revisiones de cancelacion por inasistencia de los
-- grupos donde el ejecutor es docente titular (uv_revision_cancelacion), en cualquier estado: el docente sigue la propuesta y la decision
-- del coordinador sin poder resolver. Mismas columnas que usp_consultar_revisiones_cancelacion_coordinador_paginado: uv_revision_cancelacion
-- + idPrograma, nombrePrograma, porcentajeActual, horasFaltaActual, horasDictadasActual, umbralPerdida, esResolutorActual (siempre 0:
-- el docente nunca resuelve), accionesPermitidas (FIX-CIERRE-001: las decisiones del docente que el catalogo permite en el estado actual,
-- TransicionRevisionCancelacion con esDecisionResolutor = 0, separadas por coma como en la sabana del docente; vacio si la matricula
-- no esta inscrita o el estado espera al coordinador) y totalRegistros. @soloPendientes = revisiones que esperan la decision del docente (estado con
-- requiereAccionDocente, PENDIENTE_DOCENTE). Orden: fecha de cruce (creacion) DESC. @idGrupo que no es suyo -> SEC_002;
-- @estado inexistente -> RCN_002.
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_revisiones_cancelacion_docente_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @idCorrelacion  UNIQUEIDENTIFIER,
    @soloPendientes BIT = 1,
    @idGrupo        UNIQUEIDENTIFIER = NULL,
    @estado         NVARCHAR(20) = NULL,
    @numeroPagina   INT = 1,
    @tamanoPagina   INT = 20
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuario, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuario IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuario',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: Validar perfil del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'DO', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: Estado de revision existente (RCN_002)
        IF @estadoResultado = 1 AND @estado IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.uv_estado_revision_cancelacion e WHERE e.codigo = UPPER(TRIM(@estado)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_002', @p_param1 = @estado,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 6: Grupo del docente (SEC_002)
        IF @estadoResultado = 1 AND @idGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_grupo_registro g INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SEC_002', @p_param1 = 'Grupo del docente',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 7: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 8: Pagina de revisiones de los grupos del docente
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        SELECT
            rv.*,
            idPrograma = x.idPrograma,
            nombrePrograma = x.nombre,
            porcentajeActual = rs.porcentajeInasistencia,
            horasFaltaActual = rs.horasFalta,
            horasDictadasActual = rs.horasDictadas,
            umbralPerdida = rs.umbralPerdida,
            esResolutorActual = CAST(0 AS BIT),
            accionesPermitidas = CAST(CASE WHEN rv.codigoEstadoMatricula = @codigoInscrita THEN ISNULL(acc.acciones, N'') ELSE N'' END AS NVARCHAR(200)), -- ISNULL sobre agregacion (permitido): STRING_AGG
            totalRegistros = COUNT(1) OVER(),
            -- CIERRE-W3I: nivel de permanencia vigente (REGULAR/RIESGO/PERDIDA) con la unica regla y los umbrales del catalogo
            codigoPermanenciaActual = rs.codigoPermanencia
        FROM dbo.uv_revision_cancelacion rv
        OUTER APPLY (
            SELECT acciones = STRING_AGG(t.codigoDecision, N',') WITHIN GROUP (ORDER BY t.codigoDecision ASC)
            FROM dbo.uv_transicion_revision_cancelacion t WHERE t.idEstadoOrigen = rv.idEstado AND t.esDecisionResolutor = 0
        ) acc
        OUTER APPLY (
            SELECT TOP 1 idPrograma = p.id, nombre = p.nombrePrograma
            FROM dbo.uv_estudiante_programa_semestre ep
            INNER JOIN dbo.ufn_programas_grupo(rv.idGrupo) pg ON pg.idPrograma = ep.idPrograma
            INNER JOIN dbo.uv_programa p ON p.id = pg.idPrograma
            WHERE ep.idEstudiante = rv.idEstudiante
            ORDER BY p.nombrePrograma ASC, p.id ASC
        ) x
        LEFT JOIN dbo.uv_resumen_asistencia_estudiante_grupo rs ON rs.idEstudianteGrupo = rv.idEstudianteGrupo
        WHERE rv.idUsuarioDocenteTitular = @idUsuarioDefecto
          AND (@estado IS NULL OR rv.codigoEstado = UPPER(TRIM(@estado)))
          AND (@idGrupo IS NULL OR rv.idGrupo = @idGrupo)
          AND (@soloPendientes IS NULL OR @soloPendientes = 0 OR rv.requiereAccionDocente = 1)
        ORDER BY rv.fechaCreacionUtc DESC, rv.id ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 9: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_facultad_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_facultad_paginado (HU145 cronograma de sesiones de la facultad)
--
-- Sesiones programadas en los grupos de la facultad del decano ejecutor, ordenadas por fecha, con filtro
-- opcional por rango de fechas (dias completos, ambos inclusive) y programa.
-- CULM-001 D.9-a (F-DEC-014): @idGrupo = NULL filtra por grupo en el SP; un grupo inexistente o sin programas en la facultad del
-- decano devuelve SEC_002 (403) por THROW, igual que usp_consultar_grupo_facultad_detalle.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de paginacion se propagan con THROW (DBCODE=PAG_001).
-- Ambito: uv_auth_sesion / uv_auth_grupo (fail-closed) restringidas a los programas de las facultades cuyo
-- decano es el ejecutor.
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (facultad y decano por uv_facultad_registro y uv_decano_identidad) y
-- TRY/CATCH de lectura que relanza (READ_QUERY_RESULTSET). Mismas columnas y mismas filas.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @fechaDesde         DATE             = NULL,
    @fechaHasta         DATE             = NULL,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @idGrupo            UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @inicio               DATETIME2 = CAST(@fechaDesde AS DATETIME2);
    DECLARE @finExclusivo         DATETIME2 = DATEADD(DAY, 1, CAST(@fechaHasta AS DATETIME2));
    DECLARE @offset               INT;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: paginacion valida (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 4: grupo filtrado dentro de la facultad del decano (SEC_002)
        IF @estadoResultado = 1 AND @idGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1
                           FROM dbo.uv_grupo_programa gp
                           INNER JOIN dbo.uv_programa x ON x.id = gp.idPrograma
                           WHERE gp.idGrupo = @idGrupo
                             AND x.idFacultad IN (SELECT f.id FROM dbo.uv_facultad_registro f INNER JOIN dbo.uv_decano_identidad d ON d.id = f.idDecano WHERE d.idUsuario = @idUsuarioDefecto))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SEC_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 5: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: desplazamiento e identidad temporal en el contexto
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        -- PASO 7: sesiones de la facultad del decano, paginadas
        SELECT
            s.id,
            s.nombre,
            s.codigo,
            s.numeroSemana,
            s.fechaHoraInicio,
            s.fechaHoraFin,
            s.idGrupo,
            s.codigoGrupo,
            s.nombreGrupo,
            g.idAsignatura,
            g.nombreAsignatura,
            COUNT(*) OVER()         AS totalRegistros,
            -- CULM-001 B.1 (CONTRACT §2.7.7): estado de la sesion desde uv_sesion_estado
            se.estaCancelada,
            se.codigoTipoCancelacion,
            se.motivoCancelacion,
            se.nombreDiaFestivo,
            se.fechaCancelacionUtc
        FROM dbo.uv_auth_sesion s
        INNER JOIN dbo.uv_sesion_estado se ON se.idSesion = s.id
        INNER JOIN dbo.uv_auth_grupo g ON g.id = s.idGrupo
        -- CULM-001 B2NM (R5): 1 fila por sesion; el ambito es un EXISTS sobre los programas del grupo en la facultad del decano.
        WHERE (@idGrupo IS NULL OR s.idGrupo = @idGrupo)
          AND EXISTS (SELECT 1
                      FROM dbo.uv_grupo_programa gp
                      INNER JOIN dbo.uv_programa x ON x.id = gp.idPrograma
                      WHERE gp.idGrupo = s.idGrupo
                        AND x.idFacultad IN (SELECT f.id FROM dbo.uv_facultad_registro f INNER JOIN dbo.uv_decano_identidad d ON d.id = f.idDecano WHERE d.idUsuario = @idUsuarioDefecto)
                        AND (@idPrograma IS NULL OR x.id = @idPrograma))
          AND (@inicio IS NULL OR s.fechaHoraInicio >= @inicio)
          AND (@finExclusivo IS NULL OR s.fechaHoraInicio < @finExclusivo)
        ORDER BY s.fechaHoraInicio ASC, s.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 8: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 9: consulta de lectura (READ_QUERY_RESULTSET): restaurar el contexto previo y propagar el error al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_festivo_con_asistencia_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_festivo_con_asistencia_paginado (CULM-001 B.1; CONTRACT §2.7.5, §3.2.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 ante validacion fallida).
-- Sesiones de la institucion del ADMINISTRADOR cuya fecha local cae en un festivo activo del anio y que NO se
-- cancelaron porque tienen asistencia registrada ("se reportan", §3.7 del prompt).
-- Filas: idSesion, idGrupo, nombreGrupo, nombreAsignatura, nombreDocente, fechaHoraInicio, fecha, nombreFestivo,
-- totalTomas (0 en B.1: B.2 cuenta TomaAsistencia), totalRegistrosAsistencia (cabeceras de asistencia de la sesion)
-- y totalRegistros (COUNT(1) OVER(), total de la consulta para la paginacion).
-- Paginacion: @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001).
-- ============================================================================
-- SKILLS-BD lote 9 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH de lectura que relanza (los rechazos siguen saliendo como THROW 51000). Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_festivo_con_asistencia_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @anio              INT,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 20
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @zonaHorariaSqlServer SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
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

        -- PASO 2: Ejecutor y anio obligatorios (GEN_002)
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @anio IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/anio',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Perfil ADMINISTRADOR
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 5: Rechazo: THROW 51000 con el mensaje tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: Pagina de sesiones no canceladas en festivo con tomas o asistencias, de las instituciones del administrador
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        SELECT
            idSesion                 = se.idSesion,
            idGrupo                  = se.idGrupo,
            nombreGrupo              = CAST(CONCAT(N'G', FORMAT(g.codigo, '00'), N' de ', g.nombreAsignatura) AS NVARCHAR(300)),
            nombreAsignatura         = g.nombreAsignatura,
            nombreDocente            = CAST(di.nombreCompleto AS NVARCHAR(400)),
            fechaHoraInicio          = se.fechaHoraInicio,
            fecha                    = df.fecha,
            nombreFestivo            = df.nombre,
            totalTomas               = se.totalTomas,
            totalRegistrosAsistencia = asis.total,
            totalRegistros           = COUNT(1) OVER()
        FROM dbo.uv_sesion_estado se
        INNER JOIN dbo.uv_dia_festivo df
        ON      df.estaActivo = 1 AND df.anio = @anio
        AND     df.fecha = CAST((se.fechaHoraInicio AT TIME ZONE 'UTC') AT TIME ZONE @zonaHorariaSqlServer AS DATE)
        INNER JOIN dbo.uv_grupo g               ON g.id = se.idGrupo
        INNER JOIN dbo.uv_periodo_academico pa  ON pa.id = g.idPeriodoAcademico
        INNER JOIN dbo.uv_docente_identidad di  ON di.id = g.idDocente
        CROSS APPLY (SELECT total = COUNT(1) FROM dbo.uv_asistencia a WHERE a.idSesion = se.idSesion) asis
        WHERE se.estaCancelada = 0
          AND se.procedenciaTemporal IS NOT NULL
          AND (asis.total > 0 OR se.totalTomas > 0)
          AND pa.idInstitucion IN (SELECT a.idInstitucion FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuarioDefecto)
        ORDER BY se.fechaHoraInicio ASC, se.idSesion ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_materia_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_materia_estudiante (CULM-001 D.1, HU026B; CONTRACT §2.2, DEC-044 (2))
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001). Sesiones de GET /api/v1/estudiante/materias/{materiaId}/sesiones. RBAC ESTUDIANTE; el ambito esta dentro del SP:
-- solo las matriculas del ejecutor con el estado de MATRICULA/ESTADO_INSCRITA en los grupos de la asignatura @idMateria
-- (los grupos I, CI, CVP y F no devuelven filas: cambio intencional de DEC-022 §3; una materia ajena devuelve 0 filas).
-- Columnas: id, nombre, numero, codigo, numeroSemana, idGrupo, codigoGrupo, nombreGrupo, fechaHoraInicio, fechaHoraFin
-- (las de la consulta que sustituye), fechaLimiteJustificacionUtc, plazoJustificacionVigente y totalRegistros
-- (COUNT(1) OVER()). Paginacion: @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO. Solo lectura.
-- CIERRE-W2B: orden determinista y cronologico: fechaHoraInicio ASC, numero ASC, id ASC (el mismo criterio que antes aplicaba la
-- pantalla en el cliente, con el identificador como desempate estable: dos paginas nunca repiten ni saltan filas). Parametro
-- opcional @idGrupo (NULL = todos los grupos de la asignatura en los que el estudiante esta inscrito): un grupo en el que el
-- ejecutor no esta inscrito devuelve 0 filas, igual que una materia ajena.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n, IF con BEGIN/END, estudiante por
-- uv_estudiante_identidad (antes, la tabla) y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_materia_estudiante]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idMateria         UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 100,
    @idGrupo           UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500);
    DECLARE @p2 NVARCHAR(500);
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
        -- PASO 2: ejecutor y materia obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        IF @estadoResultado = 1 AND @idMateria IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idMateria',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: RBAC ESTUDIANTE
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ES', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: paginacion valida (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: sesiones de la materia del estudiante, paginadas, con su plazo de justificacion
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        -- PERF-EST-MM: primero se filtran las matriculas inscritas del ejecutor en la materia (y el grupo opcional), se cuentan y se
        -- toma la pagina con las columnas baratas; la fecha limite (ufn_calcular_fecha_limite_justificacion_conjunto, la misma regla
        -- de la vista) se calcula solo para las filas de la pagina. Mismas columnas, mismo orden, mismo total y mismo plazo que
        -- cuando se leian fechaLimiteJustificacionUtc / plazoJustificacionVigente de uv_sesion_estudiante_reclamo.
        SELECT
            id                          = pag.idSesion,
            nombre                      = pag.nombre,
            numero                      = pag.numero,
            codigo                      = pag.codigo,
            numeroSemana                = pag.numeroSemana,
            idGrupo                     = pag.idGrupo,
            codigoGrupo                 = pag.codigoGrupo,
            nombreGrupo                 = pag.nombreGrupo,
            fechaHoraInicio             = pag.fechaHoraInicio,
            fechaHoraFin                = pag.fechaHoraFin,
            fechaLimiteJustificacionUtc = lim.fechaLimiteUtc,
            plazoJustificacionVigente   = CAST(IIF(pag.estaCancelada = 0 AND lim.fechaLimiteUtc IS NOT NULL
                                                   AND SYSUTCDATETIME() <= lim.fechaLimiteUtc, 1, 0) AS BIT),
            totalRegistros              = pag.totalRegistros
        FROM (
            SELECT  r.idSesion, r.nombre, r.numero, r.codigo, r.numeroSemana, r.idGrupo, r.codigoGrupo, r.nombreGrupo,
                    r.fechaHoraInicio, r.fechaHoraFin, r.estaCancelada,
                    totalRegistros = COUNT(1) OVER()
            FROM dbo.uv_sesion_estudiante_reclamo r
            INNER JOIN dbo.uv_estudiante_identidad e ON e.id = r.idEstudiante
            WHERE e.idUsuario = @idUsuarioDefecto
              AND r.idAsignatura = @idMateria
              AND r.codigoEstadoEstudiante = @codigoInscrita
              AND (@idGrupo IS NULL OR r.idGrupo = @idGrupo)
            ORDER BY r.fechaHoraInicio ASC, r.numero ASC, r.idSesion ASC
            OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
        ) pag
        CROSS APPLY dbo.ufn_calcular_fecha_limite_justificacion_conjunto(pag.fechaHoraFin) lim
        ORDER BY pag.fechaHoraInicio ASC, pag.numero ASC, pag.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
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
    @numeroIdentificacion    INT,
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
    @numeroIdentificacion    INT,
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
    @numeroIdentificacion    INT,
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
    @numeroIdentificacion   INT,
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
    @numeroIdentificacion    INT,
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
-- >>> schema/stored-procedures/usp_crear_facultad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_crear_facultad]
-- Historia de Usuario: HU116 (Alta institucional de nueva facultad)
-- Ámbito: Administrador Institucional (Nivel 1 de custodia jerárquica)
-- Estándar: Conforme a procedimientos-externos-condiciones, consulta-a-bd y AGENTS.md
-- Salida Canónica: (idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado)
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_facultad]
(
    @id                      UNIQUEIDENTIFIER = NULL,
    @nombre                  NVARCHAR(150)    = NULL,
    @idInstitucion           UNIQUEIDENTIFIER = NULL,
    @idDecano                UNIQUEIDENTIFIER = NULL,
    @idCorrelacion           UNIQUEIDENTIFIER = NULL,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    -- Parámetros de compatibilidad retroactiva:
    @idFacultad              UNIQUEIDENTIFIER = NULL,
    @nombreFacultad          NVARCHAR(150)    = NULL
)
AS
    -- Prohibido ISNULL / COALESCE según estándar canónico de procedimientos externos
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idInstitucion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDecanoDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDecano, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idFacultadDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@id, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDef                NVARCHAR(150)    = TRIM(@nombre);

    -- Variables locales de respuesta unificada
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 0: Compatibilidad con parámetros retroactivos
        IF @nombreDef IS NULL AND @nombreFacultad IS NOT NULL
        BEGIN
            SET @nombreDef = TRIM(@nombreFacultad);
        END

        IF (@idFacultadDefecto IS NULL OR @idFacultadDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER)) AND @idFacultad IS NOT NULL
        BEGIN
            SET @idFacultadDefecto = dbo.ufn_obtener_parametro_guid(@idFacultad, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
        END

        -- PASO 1: Validación del identificador de correlación obligatorio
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
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2: Resolución de dependencias (Institución y Decano) desde Vistas Canónicas (uv_*)
        IF @estadoResultado = 1 AND (@idInstitucionDefecto IS NULL OR @idInstitucionDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER))
        BEGIN
            SELECT TOP 1 @idInstitucionDefecto = id
            FROM dbo.uv_institucion
            WHERE estaActivaInstitucion = 1
            ORDER BY id ASC;

            IF @idInstitucionDefecto IS NULL
            BEGIN
                SELECT TOP 1 @idInstitucionDefecto = id
                FROM dbo.uv_institucion
                ORDER BY id ASC;
            END
        END

        -- PASO 3: Validaciones de Negocio
        -- 3.1 Validación de Nombre Obligatorio y Longitud (3 a 50 caracteres)
        IF @estadoResultado = 1 AND (@nombreDef IS NULL OR LEN(@nombreDef) < 3 OR LEN(@nombreDef) > 50)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Nombre de Facultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Longitud invalida (3-50). Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- 3.2 Validación de Unicidad de Nombre (Consumo de uv_facultad, sin SELECT a tablas físicas)
        IF @estadoResultado = 1 AND EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE nombreFacultad = @nombreDef COLLATE Latin1_General_100_CI_AI)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003',
                @p_param1 = 'Facultad',
                @p_param2 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Conflicto de unicidad para nombre: ', @nombreDef, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- 3.3 Validación de Integridad Referencial: Institución (Consumo de uv_institucion)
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

        -- 3.4 Validación de Decano Obligatorio e Integridad Referencial (Sin NULLs por regla relacional de Facultad)
        IF @estadoResultado = 1 AND (@idDecanoDefecto IS NULL OR @idDecanoDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Decano',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Decano obligatorio. Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_decano_identidad WHERE id = @idDecanoDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = 'Decano',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Decano inexistente. Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Delegación al procedimiento interno de persistencia (*_interno)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_crear_facultad_interno
                @id = @idFacultadDefecto,
                @nombre = @nombreDef,
                @idInstitucion = @idInstitucionDefecto,
                @idDecano = @idDecanoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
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

    -- BLOQUE FINAL OBLIGATORIO: Retorno canónico de 4 columnas para JPA / ProcedureResultMapper
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_crear_facultad_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_crear_facultad_interno]
-- Historia de Usuario: HU116 (Alta institucional de nueva facultad)
-- Ámbito: Operación atómica de persistencia para Facultad
-- Estándar: Conforme a procedimientos-internos-condiciones y AGENTS.md
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_facultad_interno]
(
    @id                      UNIQUEIDENTIFIER,
    @nombre                  NVARCHAR(150),
    @idInstitucion           UNIQUEIDENTIFIER,
    @idDecano                UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idInstitucion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDecanoDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDecano, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idFacultadDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@id, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDefecto        NVARCHAR(150)    = TRIM(@nombre);

    -- Ownership transaccional
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Inicialización de variables de salida usando catálogos
    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1: Validación del identificador de correlación obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de Decano Obligatorio (NOT NULL por esquema de tabla Facultad)
        IF @estadoResultado = 1 AND (@idDecanoDefecto IS NULL OR @idDecanoDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Decano',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: Asignación de ID si no viene definido o es el guid por defecto
        IF @estadoResultado = 1
        BEGIN
            IF @idFacultadDefecto IS NULL OR @idFacultadDefecto = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER)
            BEGIN
                SET @idFacultadDefecto = NEWID();
            END

            -- PASO 3: Control transaccional y persistencia
            SET @conteoTransaccionesInicial = @@TRANCOUNT;
            IF @conteoTransaccionesInicial = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_crear_facultad_interno;
                SET @savepointCreado = 1;
            END

            -- E2E F-01: el decano no puede titularizar dos facultades activas. La lectura bloquea (UPDLOCK, HOLDLOCK) el rango del decano, de
            -- modo que dos altas simultaneas con el mismo decano se serializan y la segunda ve a la primera.
            IF EXISTS (SELECT 1 FROM dbo.Facultad f WITH (UPDLOCK, HOLDLOCK) WHERE f.decano = @idDecanoDefecto AND f.estado = 1 AND f.id <> @idFacultadDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'FAC_002',
                    @p_param1 = @idDecanoDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                INSERT INTO dbo.Facultad (id, nombre, institucion, decano, estado)
                VALUES (@idFacultadDefecto, @nombreDefecto, @idInstitucionDefecto, @idDecanoDefecto, 1);

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Facultad',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' IdFacultad: ', @idFacultadDefecto, ' Correlacion: ', @idCorrelacionDefecto);
            END

            IF @transaccionPropia = 1
            BEGIN
                COMMIT TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        IF @savepointCreado = 1 AND XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION usp_crear_facultad_interno;
        END
        ELSE IF @transaccionPropia = 1 AND @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_crear_periodo_academico.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU096: crea un periodo academico en la institucion del ejecutor (solo ADMINISTRADOR: el periodo es unico para
-- toda la institucion; DECANO y COORDINADOR solo lo consultan). Reglas:
--   * nombre obligatorio y unico (sin distinguir mayusculas) dentro de la institucion (PER_003).
--   * fechaInicio < fechaFin (PER_002).
--   * BD-3: sin fechas solapadas con otro periodo de la institucion (PER_012).
--   * codigo y anio se derivan de fechaInicio: anio = YEAR(fechaInicio); codigo = anio * 10 + (1 si inicia en
--     enero-junio, 2 si inicia en julio-diciembre), igual que la semilla (2026-2 => 20262).
-- Concurrencia: los periodos de la institucion se bloquean (UPDLOCK, HOLDLOCK) mientras se valida la unicidad.
-- CULM-001 D.9-a (F-ADM-030): el resultset devuelve ademas idPeriodo (el creado; NULL si estadoResultado = 0) para que el backend
-- responda 201 con el periodo creado.
-- SKILLS-BD lote 9 (2026-11-26): lecturas posteriores al bloqueo por uv_periodo_academico_fechas (antes, la tabla) e IF con BEGIN/END; DECLARE del CATCH a la cabecera. El bloqueo UPDLOCK/HOLDLOCK sigue en la tabla. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_periodo_academico]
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
    DECLARE @guidDefecto              UNIQUEIDENTIFIER = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER);
    DECLARE @nombreDef                NVARCHAR(50)     = TRIM(@nombre);
    DECLARE @idInstitucion            UNIQUEIDENTIFIER;
    DECLARE @conteoBloqueo            INT;
    DECLARE @semanasDuracion          INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'SEMANAS_DURACION');
    DECLARE @anioMinimo               INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'ANIO_MINIMO');
    DECLARE @anioMaximo               INT              = dbo.ufn_obtener_parametro_int(NULL, 'PERIODO', 'ANIO_MAXIMO');
    DECLARE @fechaFinCalculada        DATE;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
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
        IF @estadoResultado = 1 AND (@idPeriodoDefecto = @guidDefecto OR @nombreDef IS NULL OR @nombreDef = '')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4.5 (E2E ola 2): el anio de las fechas debe estar dentro de PERIODO/ANIO_MINIMO..ANIO_MAXIMO (PER_013). Va ANTES de calcular la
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

        -- PASO 5 (SES-GEN-01 B2): el semestre dura PERIODO/SEMANAS_DURACION semanas (112 dias con 16): fechaFin = fechaInicio + 7 * semanas - 1.
        --         @fechaFin es opcional: si falta se calcula. Parametro ausente: fail-closed (PER_011).
        IF @estadoResultado = 1 AND @fechaInicio IS NOT NULL AND @semanasDuracion IS NOT NULL
        BEGIN
            SET @fechaFinCalculada = DATEADD(DAY, 7 * @semanasDuracion - 1, CAST(@fechaInicio AS DATE));
            IF @fechaFin IS NULL
            BEGIN
                SET @fechaFin = CAST(@fechaFinCalculada AS DATETIME2);
            END
        END

        -- PASO 5.1: Validacion de negocio (PER_002)
        IF @estadoResultado = 1 AND (@fechaInicio IS NULL OR @fechaFin IS NULL OR @fechaInicio >= @fechaFin)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PER_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5.2 (SES-GEN-01 B2): la duracion exacta del semestre (PER_011)
        IF @estadoResultado = 1 AND (@semanasDuracion IS NULL OR CAST(@fechaFin AS DATE) <> @fechaFinCalculada)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PER_011', @p_param1 = @semanasDuracion, @p_param2 = @fechaFinCalculada,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: Escritura transaccional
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
                SAVE TRANSACTION sp_crear_periodo;
                SET @savepointCreado = 1;
            END

            SELECT @conteoBloqueo = COUNT(1)
            FROM dbo.PeriodoAcademico pa WITH (UPDLOCK, HOLDLOCK)
            WHERE pa.institucion = @idInstitucion;

            IF EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodoDefecto)
               OR EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_fechas pa WHERE pa.idInstitucion = @idInstitucion AND LOWER(pa.nombre) = LOWER(@nombreDef))
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'PER_003',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                -- BD-3: las fechas no pueden solaparse con otro periodo de la institucion (PER_012); los periodos ya estan bloqueados.
                EXEC dbo.usp_validar_solape_periodo_academico_interno
                    @idInstitucion = @idInstitucion, @fechaInicio = @fechaInicio, @fechaFin = @fechaFin,
                    @idPeriodoExcluir = NULL, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                INSERT INTO dbo.PeriodoAcademico (id, institucion, nombre, codigo, fechaInicio, fechaFin, anio)
                VALUES (
                    @idPeriodoDefecto, @idInstitucion, @nombreDef,
                    YEAR(@fechaInicio) * 10 + IIF(MONTH(@fechaInicio) <= 6, 1, 2),
                    CAST(@fechaInicio AS DATE), CAST(@fechaFin AS DATE), YEAR(@fechaInicio)
                );

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004', @p_param1 = 'Periodo academico',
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
            ROLLBACK TRANSACTION sp_crear_periodo;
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
        estadoResultado         = @estadoResultado,
        idPeriodo               = IIF(@estadoResultado = 1, @idPeriodoDefecto, NULL);
END;
GO
-- >>> schema/stored-procedures/usp_eliminar_periodo_academico.sql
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
-- >>> schema/stored-procedures/usp_validar_consulta_grupo_docente_titular_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_consulta_grupo_docente_titular_interno (CIERRE-W3M)
--
-- Validacion compartida de las consultas de solo lectura del docente titular sobre un grupo (matriz de asistencia, resumen
-- de sesiones y resumen por horas). Secuencia, con el triplete OUTPUT habitual (el caller hace THROW 51000 con el mensaje
-- tecnico cuando @estadoResultado = 0):
--   * idCorrelacion presente (usp_validar_id_correlacion_esta_presente_interno);
--   * ejecutor obligatorio (GEN_002);
--   * perfil DOCENTE (SEC_001, usp_validar_permiso_rbac_usuario_interno);
--   * solo si @validarPaginacion = 1: pagina >= 1 y tamano entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001);
--   * el grupo existe (usp_validar_grupo_exista_por_id_interno con @exigirHabilitado = 0: una consulta de solo lectura no exige que el grupo
--     este en su ventana de matricula, E2E H-50: un grupo de un periodo cerrado se sigue consultando);
--   * titularidad del docente sobre el grupo (usp_validar_titularidad_jerarquica_interno, SEC_002).
-- El primer fallo gana (el orden es el de los SP publicos). Solo lectura: sin transaccion.
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH con SYS_001; mismas
-- validaciones y mismos codigos.
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_consulta_grupo_docente_titular_interno]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idGrupo                 UNIQUEIDENTIFIER,
    @validarPaginacion       BIT,
    @numeroPagina            INT,
    @tamanoPagina            INT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;

    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1: correlacion y ejecutor obligatorios
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 2: RBAC DOCENTE
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'DO', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 3: paginacion (PAG_001) cuando el llamador la pide
        IF @estadoResultado = 1 AND @validarPaginacion = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: el grupo existe y el ejecutor es su docente titular
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_grupo_exista_por_id_interno
                @idGrupo = @idGrupoDefecto, @idCorrelacion = @idCorrelacionDefecto, @exigirHabilitado = 0,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioDefecto, @idEntidadPadre = @idGrupoDefecto, @tipoEntidadPadre = 'GRUPO',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
    END TRY
    BEGIN CATCH
        -- Validador de las consultas del docente: el llamador traduce el triplete con THROW. Con transaccion abierta se
        -- relanza (comportamiento previo, sin TRY); sin transaccion un error del motor devuelve SYS_001.
        IF XACT_STATE() <> 0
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
END;
GO
-- >>> schema/stored-procedures/usp_validar_consulta_paginada_sin_contexto_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_consulta_paginada_sin_contexto_interno (DEUDA-001 P1 / TD-080)
--
-- Validacion compartida de las consultas paginadas de solo lectura que NO leen vistas uv_auth_* (no necesitan el SESSION_CONTEXT
-- del ejecutor). Es la secuencia de usp_validar_consulta_paginada_interno sin fijar el contexto, de modo que el SP que la usa pueda
-- describirse con sp_describe_first_result_set (la llamada a sp.sp_set_session_context, un procedimiento extendido, lo impide):
--   * idCorrelacion presente (usp_validar_id_correlacion_esta_presente_interno);
--   * ejecutor obligatorio (VAL_001);
--   * perfil del ejecutor dentro de @codigoPerfilRequerido (SEC_001, usp_validar_permiso_rbac_usuario_interno);
--   * pagina >= 1 y tamano entre 1 y PAGINACION.TAMANO_MAXIMO (PAG_001).
-- Devuelve el ejecutor normalizado y el desplazamiento de la pagina. El caller hace THROW con el mensaje tecnico cuando
-- @estadoResultado = 0. Solo lectura: no abre transaccion ni usa XACT_ABORT.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_consulta_paginada_sin_contexto_interno]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @codigoPerfilRequerido   NVARCHAR(50),
    @numeroPagina            INT,
    @tamanoPagina            INT,
    @idUsuarioValidado       UNIQUEIDENTIFIER OUTPUT,
    @offset                  INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGuidVacio          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);

    SELECT
        @idUsuarioValidado = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION'),
        @offset = NULL,
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: idCorrelacion presente
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioValidado IS NULL OR @idUsuarioValidado = @idGuidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 3: Perfil del ejecutor (SEC_001)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioValidado,
                @codigoPerfilRequerido = @codigoPerfilRequerido,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Pagina y tamano validos (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 5: Desplazamiento de la pagina
        IF @estadoResultado = 1
        BEGIN
            SET @offset = (@numeroPagina - 1) * @tamanoPagina;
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
-- >>> schema/stored-procedures/usp_validar_consulta_sesion_docente_paginada_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_consulta_sesion_docente_paginada_interno (PAG-SERVIDOR lote 6, 2026-12-07)
--
-- Validacion compartida de las consultas paginadas del docente sobre una sesion suya (skill procedimientos-internos-condiciones,
-- REC4 #2; SonarCloud: duplicacion en codigo nuevo <= 3 %). Consumidores: usp_consultar_registros_sesion_paginado y
-- usp_consultar_resumen_tomas_sesion_paginado. Secuencia (el primer fallo gana):
--   * correlacion, ejecutor y sesion obligatorios, RBAC DOCENTE y titularidad sobre la sesion
--     (usp_validar_docente_titular_sesion_interno: GEN_002, SEC_001, SEC_002);
--   * pagina >= 1 y tamano entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001).
-- Si todo es valido devuelve el desplazamiento de la pagina y el patron LIKE de @busqueda (mayusculas, comodines escapados y
-- envuelto en %): sin busqueda el patron es '%%', que acepta cualquier texto, asi que el caller no compara contra NULL.
-- El caller hace THROW 51000 con el mensaje tecnico cuando @estadoResultado = 0. Solo lectura: sin transaccion.
-- No recibe EXECUTE del rol runtime: se usa por encadenamiento de propiedad.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_consulta_sesion_docente_paginada_interno]
(
    @idSesion                UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @numeroPagina            INT,
    @tamanoPagina            INT,
    @busqueda                NVARCHAR(100),
    @patron                  NVARCHAR(220) OUTPUT,
    @offset                  INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @textoBusqueda        NVARCHAR(100) = UPPER(TRIM(@busqueda));
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    -- PASO 0: inicializacion de las salidas desde el catalogo
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado         = 1,
        @offset                  = 0,
        @patron                  = N'%%';
    BEGIN TRY
        -- PASO 1: correlacion, ejecutor y sesion obligatorios, RBAC DOCENTE y titularidad sobre la sesion
        EXEC dbo.usp_validar_docente_titular_sesion_interno
            @idSesion = @idSesion, @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: desplazamiento y patron de busqueda (CONCAT omite el texto ausente: sin busqueda queda '%%')
        IF @estadoResultado = 1
        BEGIN
            SET @offset = (@numeroPagina - 1) * @tamanoPagina;
            SET @patron = CONCAT(N'%', REPLACE(REPLACE(REPLACE(@textoBusqueda, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%');
        END
    END TRY
    BEGIN CATCH
        -- PASO 4: Error: SYS_001 (solo lectura; el caller lanza con el mensaje tecnico)
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_validar_programa_academico_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_validar_programa_academico_interno]
-- Historias de Usuario: HU076 (alta) y HU077 (edicion)
-- Ambito: validaciones de negocio del programa academico. DEBE ejecutarse dentro de la transaccion del
-- llamador: bloquea (UPDLOCK, HOLDLOCK) la fila del coordinador para serializar dos altas/reasignaciones
-- concurrentes con el mismo coordinador (regla 1 a 1).
-- @idPrograma = NULL en el alta; en la edicion se excluye al propio programa de las reglas de unicidad.
-- =============================================================================
-- SKILLS-BD lote 4 (2026-11-25): PASO n, TRY/CATCH (relanza dentro de transaccion; si no, SYS_001) y lectura del
-- coordinador actual por uv_programa (antes, la tabla). Las lecturas con UPDLOCK/HOLDLOCK siguen sobre la tabla.
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_programa_academico_interno]
(
    @idPrograma              UNIQUEIDENTIFIER = NULL,
    @idFacultad              UNIQUEIDENTIFIER,
    @nombre                  NVARCHAR(100),
    @idTipoPrograma          UNIQUEIDENTIFIER,
    @idCoordinador           UNIQUEIDENTIFIER,
    @idModalidad             UNIQUEIDENTIFIER = NULL,
    @idJornada               UNIQUEIDENTIFIER = NULL,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDef            NVARCHAR(100)    = TRIM(@nombre);
    DECLARE @coordinadorBloqueado UNIQUEIDENTIFIER = NULL;
    DECLARE @coordinadorActual    UNIQUEIDENTIFIER = NULL;
    DECLARE @msgP1 NVARCHAR(500), @msgP2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;

    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1: nombre obligatorio (GEN_002) y unico en la facultad (PROG_003)
        IF @estadoResultado = 1 AND (@nombreDef IS NULL OR @nombreDef = '' OR LEN(@nombreDef) > 50)
        BEGIN
            SET @msgP1 = CAST('nombre' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND EXISTS (SELECT 1 FROM dbo.uv_programa p WHERE p.idFacultad = @idFacultad AND p.nombrePrograma = @nombreDef COLLATE Latin1_General_100_CI_AI AND (@idPrograma IS NULL OR p.id <> @idPrograma))
        BEGIN
            SET @msgP1 = CAST(@nombreDef AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_003',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: catalogos tipo de programa (PROG_004), modalidad y jornada (PROG_006)
        IF @estadoResultado = 1 AND (@idTipoPrograma IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_tipo_programa t WHERE t.id = @idTipoPrograma AND t.estaActivoTipoPrograma = 1))
        BEGIN
            SET @msgP1 = CAST(CONVERT(NVARCHAR(36), @idTipoPrograma) AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_004',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@idModalidad IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.uv_modalidad m WHERE m.id = @idModalidad AND m.estaActivoModalidad = 1))
        BEGIN
            SET @msgP1 = CAST(CONVERT(NVARCHAR(36), @idModalidad) AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_006',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@idJornada IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.uv_jornada j WHERE j.id = @idJornada AND j.estaActivoJornada = 1))
        BEGIN
            SET @msgP1 = CAST(CONVERT(NVARCHAR(36), @idJornada) AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_006',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: coordinador. Serializa por fila del coordinador y valida existencia, actividad y disponibilidad.
        -- HU121/HU122: si CAMBIA de coordinador, el nuevo debe tener el rol activo y pertenecer a la facultad
        -- (Coordinador.facultad); editar el programa con su coordinador actual no exige revalidarlos.
        IF @idPrograma IS NOT NULL
        BEGIN
            SELECT @coordinadorActual = p.idCoordinador FROM dbo.uv_programa p WHERE p.id = @idPrograma;
        END

        IF @estadoResultado = 1 AND @idCoordinador IS NOT NULL
        BEGIN
            SELECT @coordinadorBloqueado = c.id
            FROM dbo.Coordinador c WITH (UPDLOCK, HOLDLOCK)
            WHERE c.id = @idCoordinador;
        END

        IF @estadoResultado = 1 AND (@idCoordinador IS NULL OR @coordinadorBloqueado IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad ci WHERE ci.id = @idCoordinador AND ci.estaActivoUsuario = 1) OR ((@coordinadorActual IS NULL OR @coordinadorActual <> @idCoordinador) AND NOT EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad ci WHERE ci.id = @idCoordinador AND ci.estaActivoRolCoordinador = 1 AND ci.idFacultadCoordinador = @idFacultad)) OR EXISTS (SELECT 1 FROM dbo.Programa pr WITH (UPDLOCK, HOLDLOCK) WHERE pr.coordinador = @idCoordinador AND (@idPrograma IS NULL OR pr.id <> @idPrograma)))
        BEGIN
            SET @msgP1 = CAST(CONVERT(NVARCHAR(36), @idCoordinador) AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_005',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
    END TRY
    BEGIN CATCH
        -- Corre dentro de la transaccion del llamador: si hay transaccion abierta se relanza para que el
        -- llamador revierta (comportamiento previo, sin TRY); si no, triplete SYS_001.
        IF XACT_STATE() <> 0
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
END;
GO
-- >>> schema/seed/92_p1_e2e_integridad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-12-10, paquete P1 (integridad de administracion y decanatura). Migracion 112. Idempotente; no pisa el valor administrado de los parametros.
--   PERIODO/ANIO_MINIMO y PERIODO/ANIO_MAXIMO: anios admitidos en las fechas de un periodo academico (2000 y 2100). Un periodo del anio 0001 o
--   cerca de 9999 se aceptaba (o desbordaba el calculo de la fecha de fin y respondia 500).
--   PER_013: las fechas del periodo caen fuera del rango de anios ({} = anio minimo, {} = anio maximo).
--   FAC_003: el alta de un decano no desplaza al titular activo de la facultad indicada (F-02).
--   FAC_004: no se inactiva una facultad con programas activos.
--   PROG_009: el alta de un coordinador no desplaza al coordinador activo del programa indicado (F-03).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('PERIODO', 'ANIO_MINIMO', N'2000', 'INT', N'2000'),
    ('PERIODO', 'ANIO_MAXIMO', N'2100', 'INT', N'2100')
) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('PER_013', 'BUSINESS_ERROR', 'MEDIO', N'Las fechas del período deben estar entre los años {} y {}.'),
    ('FAC_003', 'BUSINESS_ERROR', 'ALTO',  N'La facultad ya tiene un decano titular activo. Para cambiarlo, edita la facultad.'),
    ('FAC_004', 'BUSINESS_ERROR', 'ALTO',  N'No se puede inactivar la facultad porque tiene programas activos. Inactiva primero sus programas.'),
    ('PROG_009', 'BUSINESS_ERROR', 'ALTO', N'El programa ya tiene un coordinador activo. Para cambiarlo, edita el programa.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

MERGE INTO [dbo].[CatalogoMensajeTecnico] AS Target
USING (VALUES
    ('PER_013', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E P1: el anio de fechaInicio o fechaFin del periodo esta fuera de [PERIODO/ANIO_MINIMO, PERIODO/ANIO_MAXIMO] ({}..{}); no se escribe nada.'),
    ('FAC_003', 'BUSINESS_ERROR', 'ALTO',  N'Regla E2E F-02: la facultad {} ya tiene un decano activo distinto del que se registra; el alta no lo desplaza (el cambio de titular es usp_actualizar_facultad); sin escrituras.'),
    ('FAC_004', 'BUSINESS_ERROR', 'ALTO',  N'Regla E2E P1: la facultad {} tiene al menos un Programa activo (Programa.estado = 1); no se inactiva.'),
    ('PROG_009', 'BUSINESS_ERROR', 'ALTO', N'Regla E2E F-03: el programa {} ya tiene un coordinador activo distinto del que se registra; el alta no lo desplaza (el cambio de coordinador es usp_actualizar_programa_academico); sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
PRINT 'MIGRACION UP 112: completada';
GO
