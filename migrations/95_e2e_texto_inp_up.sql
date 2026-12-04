-- ============================================================================
-- MIGRACION UP 95: texto del dato INP en los mensajes del plan de estudio (E2E H-29, 2026-12-04).
--   usp_registrar_o_actualizar_plan_estudio pasaba el literal 'inp' a los mensajes GEN_002 y GEN_003 (el usuario veia "Ya existe un plan de estudio
--   registrado con este inp."). Ahora pasa N'INP (año de vigencia)', el nombre que muestra la interfaz. Sin cambios de firma ni de logica.
--   El bloque es copia literal del archivo de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente. Requiere la 94 aplicada.
--   Down: 95_e2e_texto_inp_down.sql (cuerpo de la 94).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 95 UP: texto del dato INP en los mensajes del plan de estudio (H-29)';
GO
-- >>> schema/stored-procedures/usp_registrar_o_actualizar_plan_estudio.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CC-003G-01: proveedor publico exigido por el backend (PlanEstudioJpaRepository.SQL_REGISTRAR_O_ACTUALIZAR_PLAN).
--
-- Contrato de entrada: el backend envia (@idPlanEstudio, @idPrograma, @inp, @idCorrelacion) y, desde este
-- work item, @idUsuarioEjecutor (el usuario COORDINADOR autenticado). El ejecutor es obligatorio: la
-- autorizacion no puede depender solo del controlador/Application.
--
-- Semantica (UPSERT por id, unicidad de negocio por programa + inp):
--   * Ejecutor obligatorio, activo, con perfil COORDINADOR y titular del programa (@idPrograma).
--   * @idPlanEstudio identifica el registro; no existe => alta (estado activo) con ese id.
--   * Existe en el MISMO programa con igual inp => exito sin escribir (idempotente).
--   * Existe en el MISMO programa con otro inp   => actualiza solo inp.
--   * Existe en OTRO programa => rechazo SEC_002, no se modifica nada (un coordinador no puede mutar planes ajenos).
--   * Otro plan del mismo programa ya usa ese inp => rechazo GEN_003 (sin duplicados de negocio).
--   * inp debe ser un entero positivo (GEN_002) con formato YYYY o YYYYP y anio dentro del rango de los parametros
--     PLAN_ESTUDIO/INP_ANIO_MINIMO, INP_ANIOS_FUTURO e INP_PERIODO_MAXIMO (PLA_007; GEN_001 si falta un parametro). E2E H-31.
--     Programa inexistente => PROG_001.
-- Concurrencia: dbo.PlanEstudio no tiene indice unico de negocio; (programa, inp) se serializa bloqueando la fila del
-- programa (UPDLOCK, HOLDLOCK) durante la transaccion. No se usa sp_getapplock: impide que
-- sys.dm_exec_describe_first_result_set_for_object descubra el resultset canonico de 4 columnas.
-- SKILLS-BD lote 6 (2026-11-26): plan existente y unicidad por uv_plan_estudio (antes, la tabla; siguen bajo el bloqueo del
-- programa), IF con BEGIN/END y DECLARE del CATCH en la cabecera. Mismo resultado.
-- E2E H-29 (2026-12-04, migracion 95): los mensajes GEN_002 y GEN_003 nombran el dato como lo ve la interfaz, 'INP (año de vigencia)'.
CREATE OR ALTER PROCEDURE [dbo].[usp_registrar_o_actualizar_plan_estudio]
(
    @idPlanEstudio     UNIQUEIDENTIFIER,
    @idPrograma        UNIQUEIDENTIFIER,
    @inp               INT,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idPlanEstudioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPlanEstudio, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidDefecto              UNIQUEIDENTIFIER = TRY_CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS UNIQUEIDENTIFIER);

    DECLARE @programaPlanExistente UNIQUEIDENTIFIER;
    DECLARE @inpPlanExistente      INT;
    DECLARE @planExiste            BIT = 0;
    DECLARE @programaBloqueado     UNIQUEIDENTIFIER;

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    -- Control de ownership transaccional (ver docs/arquitectura/transaccion-procedimiento.md)
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    -- AUD-BD M-6: SIN el ajuste XACT_ABORT en ON, a proposito. Su contrato (PLAN_PUBLIC_ROLLBACK_SAVEPOINT) es revertir solo su savepoint dentro de la
    -- transaccion del llamador y responder SYS_001; con ese ajuste un error de ejecucion condena la transaccion externa (XACT_STATE() = -1)
    -- y el CATCH debe relanzarlo, lo que rompe ese contrato.
    BEGIN TRY
        -- PASO 1: Validacion del identificador de correlacion obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio y perfil RBAC COORDINADOR (fail-closed)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'COORDINADOR',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: Parametros obligatorios del plan
        IF @estadoResultado = 1 AND @idPlanEstudioDefecto = @guidDefecto
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idPlanEstudio',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@inp IS NULL OR @inp <= 0)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = N'INP (año de vigencia)',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3b (E2E H-31): el INP es el anio (YYYY) o el anio con su periodo (YYYYP). El anio debe estar entre
        -- PLAN_ESTUDIO/INP_ANIO_MINIMO y el anio actual + PLAN_ESTUDIO/INP_ANIOS_FUTURO; el periodo, entre 1 y PLAN_ESTUDIO/INP_PERIODO_MAXIMO.
        -- Si un parametro falta o no es un entero positivo se rechaza con GEN_001 (fail-closed); nada se escribe.
        IF @estadoResultado = 1
        BEGIN
            DECLARE @inpAnioMinimo    INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_ANIO_MINIMO');
            DECLARE @inpAniosFuturo   INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_ANIOS_FUTURO');
            DECLARE @inpPeriodoMaximo INT = dbo.ufn_obtener_parametro_int(NULL, 'PLAN_ESTUDIO', 'INP_PERIODO_MAXIMO');
            DECLARE @inpAnioMaximo    INT = YEAR(SYSUTCDATETIME()) + @inpAniosFuturo;
            DECLARE @inpAnio          INT = CASE WHEN @inp BETWEEN 1000 AND 9999 THEN @inp
                                                 WHEN @inp BETWEEN 10000 AND 99999 THEN @inp / 10 END;
            DECLARE @inpPeriodo       INT = IIF(@inp BETWEEN 10000 AND 99999, @inp % 10, NULL);

            -- ufn_obtener_parametro_int devuelve 0 (no NULL) si la fila falta: los tres deben ser enteros positivos.
            IF ISNULL(@inpAnioMinimo, 0) <= 0 OR ISNULL(@inpAniosFuturo, 0) <= 0 OR ISNULL(@inpPeriodoMaximo, 0) <= 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = N'PLAN_ESTUDIO/INP_*',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @inpAnio IS NULL OR @inpAnio < @inpAnioMinimo OR @inpAnio > @inpAnioMaximo
                 OR (@inpPeriodo IS NOT NULL AND (@inpPeriodo < 1 OR @inpPeriodo > @inpPeriodoMaximo))
            BEGIN
                DECLARE @inpAnioMinimoTexto NVARCHAR(10) = CONVERT(NVARCHAR(10), @inpAnioMinimo);
                DECLARE @inpAnioMaximoTexto NVARCHAR(10) = CONVERT(NVARCHAR(10), @inpAnioMaximo);
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'PLA_007', @p_param1 = @inpAnioMinimoTexto, @p_param2 = @inpAnioMaximoTexto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: El programa debe existir (uv_programa)
        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_programa p WHERE p.id = @idProgramaDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PROG_001',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: Titularidad: el ejecutor debe ser el coordinador del programa indicado
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idProgramaDefecto,
                @tipoEntidadPadre = 'PROGRAMA',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 6: Transaccion propia (o savepoint) y exclusion mutua por programa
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
                SAVE TRANSACTION sp_plan_estudio;
                SET @savepointCreado = 1;
            END

            -- Exclusion mutua por programa: UPDLOCK + HOLDLOCK sobre la fila del programa hasta el final de la transaccion
            SELECT @programaBloqueado = pr.id
            FROM dbo.Programa pr WITH (UPDLOCK, HOLDLOCK)
            WHERE pr.id = @idProgramaDefecto;
        END

        -- PASO 7: Resolver el registro existente por id (bajo bloqueo)
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1
                @planExiste = 1,
                @programaPlanExistente = pe.idPrograma,
                @inpPlanExistente = pe.inp
            FROM dbo.uv_plan_estudio pe
            WHERE pe.id = @idPlanEstudioDefecto;

            -- Un plan de otro programa nunca se modifica ni se confirma
            IF @planExiste = 1 AND @programaPlanExistente <> @idProgramaDefecto
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SEC_002', @p_param1 = 'Plan de estudio',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 8: Unicidad de negocio (programa + inp) frente a OTROS planes
        IF @estadoResultado = 1
            AND NOT (@planExiste = 1 AND @inpPlanExistente = @inp)
            AND EXISTS (
                SELECT 1 FROM dbo.uv_plan_estudio pe
                WHERE pe.idPrograma = @idProgramaDefecto AND pe.inp = @inp AND pe.id <> @idPlanEstudioDefecto
            )
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003', @p_param1 = 'plan de estudio', @p_param2 = N'INP (año de vigencia)',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 9: Escritura (alta, actualizacion o confirmacion idempotente)
        IF @estadoResultado = 1
        BEGIN
            IF @planExiste = 0
            BEGIN
                INSERT INTO dbo.PlanEstudio (id, programa, inp, estado)
                VALUES (@idPlanEstudioDefecto, @idProgramaDefecto, @inp, 1);

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004', @p_param1 = 'Plan de estudio',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            END
            ELSE
            BEGIN
                IF @inpPlanExistente <> @inp
                BEGIN
                    UPDATE dbo.PlanEstudio
                    SET inp = @inp
                    WHERE id = @idPlanEstudioDefecto AND programa = @idProgramaDefecto;
                END

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005', @p_param1 = 'Plan de estudio',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            END

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

        -- PASO 10: Finalizacion respetando ownership: commit solo si el resultado es exitoso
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
                ROLLBACK TRANSACTION sp_plan_estudio;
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
            ROLLBACK TRANSACTION sp_plan_estudio;
        END

        -- Transaccion externa condenada que no nos pertenece: propagar la excepcion original al propietario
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

    -- BLOQUE FINAL: Retorno unificado de resultados (4 columnas canonicas)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
