-- ============================================================================
-- MIGRACION DOWN 87: devuelve usp_registrar_o_actualizar_plan_estudio y usp_buscar_estudiantes_institucion_paginado a su version anterior
--   (sin rango del INP ni columna correoConfirmado) y retira los parametros PLAN_ESTUDIO/INP_* y el mensaje PLA_007. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 87 DOWN: INP del plan y correoConfirmado vuelven a su version anterior';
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
--   * inp debe ser un entero positivo. Programa inexistente => PROG_001.
-- Concurrencia: dbo.PlanEstudio no tiene indice unico de negocio; (programa, inp) se serializa bloqueando la fila del
-- programa (UPDLOCK, HOLDLOCK) durante la transaccion. No se usa sp_getapplock: impide que
-- sys.dm_exec_describe_first_result_set_for_object descubra el resultset canonico de 4 columnas.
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
                @p_codigo = 'GEN_002', @p_param1 = 'inp',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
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
                @programaPlanExistente = pe.programa,
                @inpPlanExistente = pe.inp
            FROM dbo.PlanEstudio pe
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
                SELECT 1 FROM dbo.PlanEstudio pe
                WHERE pe.programa = @idProgramaDefecto AND pe.inp = @inp AND pe.id <> @idPlanEstudioDefecto
            )
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003', @p_param1 = 'plan de estudio', @p_param2 = 'inp',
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
                    COMMIT TRANSACTION;
                ELSE
                    ROLLBACK TRANSACTION;
            END
            ELSE IF XACT_STATE() = -1
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1
        BEGIN
            IF XACT_STATE() = 1 AND @estadoResultado = 0
                ROLLBACK TRANSACTION sp_plan_estudio;
        END
    END TRY
    BEGIN CATCH
        DECLARE @estadoTransaccionCatch INT = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
                ROLLBACK TRANSACTION;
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
GO
-- ============================================================================
-- usp_buscar_estudiantes_institucion_paginado (HU157 buscador de estudiantes del administrador)
--
-- Una fila por estudiante de la institucion del administrador ejecutor con las facultades y programas en que esta
-- matriculado y su numero de grupos. Es la entrada a la ficha unificada (usp_consultar_historial_estudiante).
-- @busqueda compara contra nombre, documento y correo, sin distinguir mayusculas ni tildes (H-28, H-30); @idFacultad y @estaActivo acotan el resultado.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil ADMINISTRADOR; filas de uv_auth_estudiante (fail-closed) restringidas a la institucion que
-- administra (uv_administrador). El decano usa su propio directorio (/decano/estudiantes).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- P3 regresion 2026-11-22 (D1): facultades y programas salen solo de los EstudiantePrograma del estudiante (tieneVinculoPrograma = 1);
-- uv_estudiante expande cada grupo a TODOS los programas de su asignatura compartida y inflaba la lista. totalGrupos sigue contando sus grupos.
-- H-24 (E2E 2026-11-30): el universo es todo estudiante con EstudiantePrograma en la institucion, tenga o no grupos (uv_estudiante aporta una
-- fila sin grupo por cada programa donde el estudiante no tiene matriculas); un estudiante sin grupos aparece con totalGrupos = 0.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_buscar_estudiantes_institucion_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idFacultad         UNIQUEIDENTIFIER = NULL,
    @estaActivo         BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil ADMINISTRADOR y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'ADMINISTRADOR',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados
        WITH matriculas AS (
            SELECT  e.id, e.idUsuario, e.numeroIdentificacion, e.nombreCompleto, e.estaActivoUsuario,
                    e.idFacultad, e.nombreFacultad, e.nombrePrograma, e.idGrupo, e.tieneVinculoPrograma
            FROM    dbo.uv_auth_estudiante e
            WHERE   e.idInstitucion IN (SELECT a.idInstitucion FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuario)
        ),
        candidatos AS (
            SELECT  m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario,
                    totalGrupos = COUNT(DISTINCT m.idGrupo)
            FROM    matriculas m
            WHERE   (@idFacultad IS NULL OR EXISTS (SELECT 1 FROM matriculas mf WHERE mf.id = m.id AND mf.idFacultad = @idFacultad AND mf.tieneVinculoPrograma = 1))
            GROUP BY m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario
        )
        SELECT
            idEstudiante          = c.id,
            idUsuario             = c.idUsuario,
            numeroIdentificacion  = c.numeroIdentificacion,
            nombreCompleto        = c.nombreCompleto,
            correo                = u.correo,
            estaActivoUsuario     = c.estaActivoUsuario,
            facultades            = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombreFacultad), N', ') WITHIN GROUP (ORDER BY x.nombreFacultad)
                                     FROM (SELECT DISTINCT nombreFacultad FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            programas             = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombrePrograma), N', ') WITHIN GROUP (ORDER BY x.nombrePrograma)
                                     FROM (SELECT DISTINCT nombrePrograma FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            totalGrupos           = c.totalGrupos,
            totalRegistros        = COUNT(*) OVER(),
            -- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
            primerNombre          = u.primerNombre,
            segundoNombre         = u.segundoNombre,
            primerApellido        = u.primerApellido,
            segundoApellido       = u.segundoApellido,
            -- Tipo de documento (codigo corto: CC, TI...), al final para no mover las columnas previas
            tipoIdentificacion    = u.TipoIdentificacion
        FROM candidatos c
        LEFT JOIN dbo.uv_usuario u ON u.id = c.idUsuario
        WHERE
            (@estaActivo IS NULL OR c.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, c.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), c.numeroIdentificacion)) > 0
                OR CHARINDEX(@busquedaFiltro, u.correo COLLATE Latin1_General_100_CI_AI) > 0
            )
        ORDER BY c.nombreCompleto ASC, c.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
GO
DELETE FROM dbo.CatalogoParametro WHERE grupo = 'PLAN_ESTUDIO' AND clave IN ('INP_ANIO_MINIMO', 'INP_ANIOS_FUTURO', 'INP_PERIODO_MAXIMO');
GO
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'PLA_007';
GO
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'PLA_007';
GO
