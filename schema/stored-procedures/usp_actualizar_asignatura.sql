USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- usp_actualizar_asignatura: actualiza el catalogo de la asignatura y el semestre/caracter de su vinculo en el plan indicado.
-- SKILLS-BD lote 2 (2026-11-25): IF con BEGIN/END, PASO 5/6 y @@TRANCOUNT en el CATCH (sin cambio de firma ni de resultset).
-- SKILLS-BD integracion (SK-06, 2026-12-02): el CATCH revierte con IF @@TRANCOUNT > 0 AND @transaccionPropia = 1 (regla de
-- AGENTS.md 3.3). Se conserva @transaccionPropia: el SP se ejecuta tambien dentro de la transaccion de un llamador (e INSERT ... EXEC),
-- y un ROLLBACK sin esa condicion revertiria la transaccion ajena (error 266/3915). Equivale al XACT_STATE() <> 0 anterior.
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_asignatura]
(
    @idAsignatura       UNIQUEIDENTIFIER,
    @codigo             NVARCHAR(50),
    @nombre             NVARCHAR(50),
    @creditos           INT,
    @idPlanEstudio      UNIQUEIDENTIFIER,
    @semestreNumero     INT,
    @nombreArea         NVARCHAR(100),
    @nombreComponente   NVARCHAR(100),
    @idCorrelacion      UNIQUEIDENTIFIER,
    -- REC2 (auditoria BD 2026-10-28): ejecutor obligatorio (GEN_002 si llega NULL). El DEFAULT solo conserva la
    -- compatibilidad de firma; RBAC COORDINADOR + titularidad del PROGRAMA se validan en usp_validar_gestion_asignatura_coordinador_interno.
    @idUsuarioEjecutor  UNIQUEIDENTIFIER = NULL,
    @codigoCaracter     NVARCHAR(3) = NULL,  -- CULM-001 B2NM: NULL conserva el caracter actual del vinculo
    @horasSemanales     INT = NULL           -- SES-GEN-01: NULL conserva las horas actuales
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idAsignaturaDefecto  UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idAsignatura, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoDefecto        NVARCHAR(50)     = UPPER(TRIM(@codigo));
    DECLARE @creditosMaximo           INT              = dbo.ufn_obtener_parametro_int(NULL, 'ASIGNATURA', 'CREDITOS_MAXIMO');
    DECLARE @horasSemanalesMaximo     INT              = dbo.ufn_obtener_parametro_int(NULL, 'ASIGNATURA', 'HORAS_SEMANALES_MAXIMO');
    DECLARE @nombreDefecto        NVARCHAR(50)     = TRIM(@nombre);
    DECLARE @idAreaResolved       UNIQUEIDENTIFIER;
    DECLARE @idComponenteResolved UNIQUEIDENTIFIER;
    DECLARE @transaccionPropia    BIT = 0;
    DECLARE @idSpeNuevo           UNIQUEIDENTIFIER;
    DECLARE @idCaracterNuevo      UNIQUEIDENTIFIER;
    DECLARE @cambiaCatalogo       BIT = 0;
    DECLARE @codigoRechazo        NVARCHAR(10);

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: Validación del identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio, perfil COORDINADOR, existencia de la asignatura y titularidad del
        --         programa (REC2: logica comun en usp_validar_gestion_asignatura_coordinador_interno)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_gestion_asignatura_coordinador_interno
                @idAsignatura = @idAsignaturaDefecto,
                @idUsuarioEjecutor = @idUsuarioEjecutor,
                @idCorrelacion = @idCorrelacionDefecto,
                @idPlanEstudio = @idPlanEstudio,   -- CULM-001 B2NM: ambito por el plan indicado (SEC_002 / ASI_004)
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.1: Creditos (decision de John 2026-11-04): si llegan deben ser mayores que cero (ASI_001); nulos
        --           conservan los actuales (actualizacion parcial, como el resto de campos)
        IF @estadoResultado = 1 AND @creditos IS NOT NULL AND @creditos <= 0
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ASI_001',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2.1b (DEC-073): los creditos no superan ASIGNATURA/CREDITOS_MAXIMO (ASI_008). Limite ausente: fail-closed.
        IF @estadoResultado = 1 AND @creditos IS NOT NULL AND (@creditosMaximo IS NULL OR @creditos > @creditosMaximo)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ASI_008',
                @p_param1 = @creditosMaximo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2.1c (SES-GEN-01 H-04): horasSemanales, si llega, es un entero entre 1 y ASIGNATURA/HORAS_SEMANALES_MAXIMO (ASI_013).
        --          Limite ausente: fail-closed. NULL = sin cargar (crear) o sin cambio (actualizar).
        IF @estadoResultado = 1 AND @horasSemanales IS NOT NULL AND (@horasSemanalesMaximo IS NULL OR @horasSemanales < 1 OR @horasSemanales > @horasSemanalesMaximo)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ASI_013',
                @p_param1 = @horasSemanalesMaximo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Validar unicidad del código si cambia
        IF @estadoResultado = 1 AND @codigoDefecto IS NOT NULL AND @codigoDefecto <> ''
        BEGIN
            IF EXISTS (SELECT 1 FROM dbo.uv_asignatura WHERE UPPER(TRIM(codigo)) = @codigoDefecto AND id <> @idAsignaturaDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ASI_002',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: Actualización de la Asignatura
        -- P5 (2026-11-04): el área y el componente, si llegan, deben existir en sus tablas (GEN_001); vacíos conservan el actual.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_resolver_area_componente_asignatura_interno
                @area = @nombreArea,
                @componente = @nombreComponente,
                @obligatorios = 0,
                @idCorrelacion = @idCorrelacionDefecto,
                @idArea = @idAreaResolved OUTPUT,
                @idComponente = @idComponenteResolved OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4.1 (CULM-001 B2NM, S2): semestre y caracter del vinculo en el plan indicado. NULL conserva el actual.
        IF @estadoResultado = 1 AND @semestreNumero IS NOT NULL
        BEGIN
            SELECT @idSpeNuevo = spe.id
            FROM dbo.uv_semestre_plan_estudio spe
            WHERE spe.idPlanEstudio = @idPlanEstudio AND spe.numeroSemestre = @semestreNumero;
            IF @idSpeNuevo IS NULL
            BEGIN
                SET @codigoRechazo = 'PLA_004';
            END
        END
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND NULLIF(TRIM(@codigoCaracter), N'') IS NOT NULL
        BEGIN
            SELECT @idCaracterNuevo = c.id FROM dbo.uv_caracter_asignatura_plan c WHERE c.codigo = TRIM(@codigoCaracter) AND c.estaActivo = 1;
            IF @idCaracterNuevo IS NULL
            BEGIN
                SET @codigoRechazo = 'ASI_007';
            END
        END

        -- PASO 4.2: los datos de catalogo de una asignatura compartida solo los cambia quien coordina todos sus programas (ASI_006)
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SELECT @cambiaCatalogo = IIF(
                   (@codigoDefecto IS NOT NULL AND @codigoDefecto <> '' AND a.codigo <> @codigoDefecto)
                OR (@nombreDefecto IS NOT NULL AND @nombreDefecto <> '' AND a.nombre <> @nombreDefecto)
                OR (@creditos IS NOT NULL AND a.credito <> @creditos)
                OR (@horasSemanales IS NOT NULL AND (a.horasSemanales IS NULL OR a.horasSemanales <> @horasSemanales))
                OR (@idAreaResolved IS NOT NULL AND a.idArea <> @idAreaResolved)
                OR (@idComponenteResolved IS NOT NULL AND a.idComponente <> @idComponenteResolved), 1, 0)
            FROM dbo.uv_asignatura a WHERE a.id = @idAsignaturaDefecto;

            IF @cambiaCatalogo = 1
               AND EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                           WHERE v.idAsignatura = @idAsignaturaDefecto AND v.estaActivoVinculo = 1
                             AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = v.idPrograma))
            BEGIN
                SET @codigoRechazo = 'ASI_006';
            END
        END

        -- PASO 4.3: un vinculo (inactivo) ya ocupa el semestre destino -> ASI_003
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL AND @idSpeNuevo IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio ape
                       WHERE ape.idAsignatura = @idAsignaturaDefecto AND ape.idSemestrePlanEstudio = @idSpeNuevo)
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio ape2
                           WHERE ape2.idAsignatura = @idAsignaturaDefecto AND ape2.idSemestrePlanEstudio = @idSpeNuevo AND ape2.estaActivoVinculo = 1)
        BEGIN
            SET @codigoRechazo = 'ASI_003';
        END

        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = @codigoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: escritura del catalogo y del vinculo en la transaccion propia
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END

            IF @cambiaCatalogo = 1
            BEGIN
                UPDATE dbo.Asignatura
                SET codigo = CASE WHEN @codigoDefecto IS NOT NULL AND @codigoDefecto <> '' THEN @codigoDefecto ELSE codigo END,
                    nombre = CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE nombre END,
                    credito = CASE WHEN @creditos IS NOT NULL THEN @creditos ELSE credito END,
                    horasSemanales = CASE WHEN @horasSemanales IS NOT NULL THEN @horasSemanales ELSE horasSemanales END,
                    area = CASE WHEN @idAreaResolved IS NOT NULL THEN @idAreaResolved ELSE area END,
                    componente = CASE WHEN @idComponenteResolved IS NOT NULL THEN @idComponenteResolved ELSE componente END
                WHERE id = @idAsignaturaDefecto;
            END

            -- La MISMA fila de la tabla puente cambia de semestre / caracter (no se crea otra: la asignatura de un solo plan sigue 1:1)
            UPDATE ape
            SET ape.semestrePlanEstudio = CASE WHEN @idSpeNuevo IS NOT NULL THEN @idSpeNuevo ELSE ape.semestrePlanEstudio END,
                ape.caracter = CASE WHEN @idCaracterNuevo IS NOT NULL THEN @idCaracterNuevo ELSE ape.caracter END
            FROM dbo.AsignaturaPlanEstudio ape
            INNER JOIN dbo.uv_semestre_plan_estudio spe ON spe.id = ape.semestrePlanEstudio
            WHERE ape.asignatura = @idAsignaturaDefecto AND spe.idPlanEstudio = @idPlanEstudio AND ape.estaActivo = 1;

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'Asignatura',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            IF @transaccionPropia = 1
            BEGIN
                COMMIT TRANSACTION;
            END
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: error no controlado (SYS_001); revierte solo la transaccion propia
        IF @@TRANCOUNT > 0 AND @transaccionPropia = 1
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

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
