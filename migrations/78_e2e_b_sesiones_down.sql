-- ============================================================================
-- MIGRACION DOWN 78: E2E 2026-11-30, paquete B (sesiones extraordinarias)
--   Restaura el texto anterior a la 78 de usp_crear_sesion_interno, usp_actualizar_sesion_interno, usp_aprobar_solicitud_sesion,
--   usp_consultar_resumen_sesiones_grupo_docente y usp_consultar_destinatarios_sesion_cancelada; elimina usp_validar_sesion_extraordinaria_interno,
--   ufn_sesion_inicio_ya_paso, el parametro SESION/DURACION_MAXIMA_HORAS y los mensajes SES_029..SES_031. uv_sesion_estado se conserva
--   (solo agrega una columna al final que el SP del resumen vigente necesita). Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 78 DOWN: sesiones extraordinarias (E2E paquete B)';
GO
-- ---- schema/stored-procedures/usp_crear_sesion_interno.sql (texto anterior a la 78)

-- UTC-D06-POST-FREEZE: nucleo unico de creacion de sesion compartido por
--   * usp_crear_sesion    (v1, firma congelada DB-GP-001C) -> @procedenciaTemporal = NULL
--   * usp_crear_sesion_v2 (v2, instantes UTC confirmados)   -> @procedenciaTemporal = 'UTC_V2'
-- Las horas y la marca se escriben en el MISMO INSERT. Este SP no es publico: el rol runtime
-- tiene DENY EXECUTE directo y solo se alcanza por encadenamiento de propiedad desde los wrappers.
-- UTC_GENERADOR y UTC_OWNER NO se aceptan por esta via (generador y clasificacion propios).
-- CULM-001 A.2-10 (F-DOC-017): dentro de la transaccion y antes del INSERT, una sesion que se cruce con otra del grupo o
-- de otro grupo del mismo docente se rechaza con SES_017 (usp_validar_solape_sesion_interno); el rechazo no escribe.
-- CULM-001 / DEC-065 (2): la sesion creada por el docente nace con una solicitud PENDIENTE (SesionSolicitud, estado con esFinal = 0)
-- de aprobacion del coordinador, en la misma transaccion; el exito es SES_022. El ejecutor siempre es DOCENTE titular (PASOS 0-2.1).
-- DEC-072/DEC-073 (PASO 2.6): una sesion que cruza la medianoche en la zona institucional se rechaza con SES_028, sin escribir.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_sesion_interno]
(
    @idGrupo                 UNIQUEIDENTIFIER,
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
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDefecto            NVARCHAR(50)     = TRIM(@nombre);

    DECLARE @idNuevoSesion   UNIQUEIDENTIFIER = NEWID();
    DECLARE @numeroSiguiente INT = 1;
    DECLARE @numeroSemana    INT;          -- BD-5: semana del periodo en que cae la sesion (no su numero de orden)
    DECLARE @codigoSesion    NVARCHAR(50);
    DECLARE @idEstadoPendiente UNIQUEIDENTIFIER;

    -- Ownership transaccional (propia o savepoint bajo transacción externa)
    DECLARE @transaccionPropia BIT = 0;
    DECLARE @savepointCreado   BIT = 0;

BEGIN
    SET NOCOUNT ON;
    SET @idCorrelacionResultado = @idCorrelacionDefecto;

    BEGIN TRY
        -- PASOS 0-1.6: procedencia, correlacion y seguridad antes de consultar el grupo.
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

        -- PASO 2: Validación de existencia del grupo académico
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_grupo_exista_por_id_interno
                @idGrupo = @idGrupoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.1: Titularidad del docente ejecutor sobre el grupo.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @idEntidadPadre = @idGrupoDefecto,
                @tipoEntidadPadre = 'GRUPO',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.5: conservar la prioridad contractual de entidad antes de fechas.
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

        -- PASO 2.6 (DEC-072/DEC-073): la sesion empieza y termina el mismo dia en la zona institucional (SES_028)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_mismo_dia_interno
                @fechaHoraInicio = @fechaHoraInicio,
                @fechaHoraFin = @fechaHoraFin,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: Cálculo transaccional del correlativo de sesión e inserción
        -- (ownership transaccional: propia o savepoint bajo transacción externa)
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_crear_sesion;
                SET @savepointCreado = 1;
            END

            -- PASO 2.8 (CULM-001 A.2-10): solape con sesiones del grupo o del docente, bajo bloqueo
            EXEC dbo.usp_validar_solape_sesion_interno
                @idGrupo = @idGrupoDefecto,
                @idSesionExcluir = NULL,
                @fechaHoraInicio = @fechaHoraInicio,
                @fechaHoraFin = @fechaHoraFin,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.9 (DEC-065 (2)): estado en espera de la solicitud (catalogo; se resuelve por bandera, no por texto)
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idEstadoPendiente = e.id
            FROM dbo.uv_estado_solicitud_sesion e
            WHERE e.esFinal = 0
            ORDER BY e.orden;

            IF @idEstadoPendiente IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'EstadoSolicitudSesion(esFinal = 0)',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        IF @estadoResultado = 1
        BEGIN
            SELECT @numeroSiguiente = COALESCE(MAX(numero), 0) + 1
            FROM [dbo].[Sesion] WITH (UPDLOCK, HOLDLOCK)
            WHERE grupo = @idGrupoDefecto;

            -- BD-5: numeroSemana = semana del PERIODO (bloques de 7 dias desde fechaInicio, como el generador: SES-GEN-01 B2b) segun la fecha
            -- LOCAL institucional del inicio de la sesion; antes se escribia el numero de orden de la sesion (una extraordinaria del 5-dic
            -- salia en la semana 11 en vez de la 18). Minimo 1 (una fecha anterior al inicio del periodo cae en la semana 1).
            SELECT @numeroSemana = IIF(DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) < 0, 1, DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) / 7 + 1)
            FROM dbo.Grupo g
            INNER JOIN dbo.PeriodoAcademico pa ON pa.id = g.periodoAcademico
            CROSS APPLY (SELECT zona = COALESCE((SELECT TOP 1 valor FROM dbo.CatalogoParametro
                                                 WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1),
                                                'SA Pacific Standard Time')) z
            CROSS APPLY (SELECT fechaLocal = CAST(CAST(@fechaHoraInicio AS DATETIME2) AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE)) f
            WHERE g.id = @idGrupoDefecto;
            SET @numeroSemana = COALESCE(@numeroSemana, @numeroSiguiente);

            SET @codigoSesion = CASE
                WHEN @numeroSiguiente < 100 THEN CONCAT('SES-', RIGHT('0' + CAST(@numeroSiguiente AS VARCHAR(10)), 2))
                ELSE CONCAT('SES-', CAST(@numeroSiguiente AS VARCHAR(10)))
            END;

            -- Horas y procedencia en la MISMA sentencia (UTC-D06).
            INSERT INTO dbo.Sesion (
                id, nombre, numero, codigo, numeroSemana, grupo,
                fechaHoraInicio, fechaHoraFin, procedenciaTemporal
            )
            VALUES (
                @idNuevoSesion,
                CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE CONCAT('Sesión #', @numeroSiguiente) END,
                @numeroSiguiente,
                @codigoSesion,
                @numeroSemana,
                @idGrupoDefecto,
                @fechaHoraInicio,
                @fechaHoraFin,
                @procedenciaTemporal
            );

            INSERT INTO dbo.SesionSolicitud (sesion, idEstado, usuarioSolicitante, fechaSolicitudUtc, idCorrelacion)
            VALUES (@idNuevoSesion, @idEstadoPendiente, @idUsuarioEjecutorDefecto, SYSUTCDATETIME(), @idCorrelacionDefecto);
        END

        -- Cierre de la transaccion propia (el rechazo por solape no escribe)
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
                COMMIT TRANSACTION;
            ELSE IF XACT_STATE() <> 0
                ROLLBACK TRANSACTION;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SES_022', @p_param1 = @idNuevoSesion, @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

    END TRY
    BEGIN CATCH
        -- BLOQUE CATCH: Captura centralizada de excepciones y reversión respetando ownership transaccional
        DECLARE @estadoTransaccionCatch INT = XACT_STATE();

        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
                ROLLBACK TRANSACTION;
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION usp_crear_sesion;
        END

        -- Transacción externa condenada (XACT_STATE = -1) que no nos pertenece: propagar al propietario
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

-- ---- schema/stored-procedures/usp_actualizar_sesion_interno.sql (texto anterior a la 78)

-- UTC-D06-POST-FREEZE: nucleo unico de actualizacion de sesion compartido por
--   * usp_actualizar_sesion    (v1, firma congelada DB-GP-001C) -> @procedenciaTemporal = NULL
--   * usp_actualizar_sesion_v2 (v2, instantes UTC confirmados)   -> @procedenciaTemporal = 'UTC_V2'
-- PUT completo de horas: horas y marca se escriben en el MISMO UPDATE. Una actualizacion v1 de una
-- sesion confirmada la vuelve INDETERMINADA aunque el valor temporal sea identico, porque v1 no
-- declara zona. Solo NULL o UTC_V2 se aceptan por esta via.
-- CULM-001 A.2-10 (F-DOC-017): si cambian fechaHoraInicio o fechaHoraFin respecto de la fila guardada (N6), la sesion no
-- puede cruzarse con otra del grupo o de otro grupo del mismo docente (SES_017, excluida ella misma); un cambio de solo
-- nombre no se valida, asi una sesion con un solape heredado puede seguir renombrandose. Transaccion propia o savepoint.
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

-- ---- schema/stored-procedures/usp_aprobar_solicitud_sesion.sql (texto anterior a la 78)

-- ============================================================================
-- usp_aprobar_solicitud_sesion (CULM-001 / DEC-065 (2); HU030, HU047)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la tupla canonica (idCorrelacion, mensajeUsuarioResultado,
-- mensajeTecnicoResultado, estadoResultado) + idSesion, idGrupo, fechaHoraInicio, totalEstudiantesActivos (NULL si estadoResultado = 0).
--
-- El coordinador del programa aprueba la solicitud de una sesion extraordinaria creada por el docente. Reglas:
--   * RBAC COORDINADOR (SEC_001); sesion existente (SES_001); ambito = programa del grupo INTERSECT programas del coordinador
--     (SEC_002) - usp_validar_coordinador_sesion_interno;
--   * observacion opcional recortada <= SESION/OBSERVACION_CANCELACION_COORDINADOR_MAXIMA (SES_021);
--   * la sesion debe tener una solicitud (SES_025), en estado en espera (SES_024 si ya fue resuelta) y no estar cancelada (SES_011);
--   * la solicitud pasa al estado final con esAprobada = 1 (catalogo EstadoSolicitudSesion), con usuario, fecha y observacion.
--     Desde ese momento la sesion admite tomas y asistencia, y los estudiantes la ven. El aviso a los estudiantes y al docente lo
--     publica el backend (usp_consultar_destinatarios_solicitud_sesion).
-- Transaccion propia o SAVE TRANSACTION; la fila de dbo.Sesion se bloquea (UPDLOCK, HOLDLOCK) antes de leer la solicitud.
-- Las ramas de rechazo no escriben: solo confirman la transaccion propia (compatible con INSERT ... EXEC).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_aprobar_solicitud_sesion]
(
    @idSesion          UNIQUEIDENTIFIER,
    @observacion       NVARCHAR(500) = NULL,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @observacionLimpia NVARCHAR(500) = NULLIF(LTRIM(RTRIM(@observacion)), N'');
    DECLARE @observacionMaxima INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'OBSERVACION_CANCELACION_COORDINADOR_MAXIMA');
    DECLARE @observacionMaximaTexto NVARCHAR(20);
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @fechaHoraInicio   DATETIME2;
    DECLARE @existeSolicitud   BIT = 0;
    DECLARE @solicitudFinal    BIT = 0;
    DECLARE @idEstadoAprobada  UNIQUEIDENTIFIER;
    DECLARE @totalActivos      INT = NULL;
    DECLARE @codigoRechazo     VARCHAR(20) = NULL;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASOS 1-4: correlacion, ejecutor, RBAC COORDINADOR, sesion existente y ambito (compartido)
        EXEC dbo.usp_validar_coordinador_sesion_interno
            @idSesion = @idSesionDefecto,
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT,
            @idGrupo = @idGrupo OUTPUT;

        -- PASO 5: observacion recortada dentro del maximo parametrizado (SES_021)
        IF @estadoResultado = 1
           AND (@observacionMaxima IS NULL OR LEN(@observacionLimpia) > @observacionMaxima)
        BEGIN
            SET @observacionMaximaTexto = CONVERT(NVARCHAR(20), @observacionMaxima);
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SES_021', @p_param1 = @observacionMaximaTexto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: estado final de aprobacion del catalogo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idEstadoAprobada = e.id
            FROM dbo.uv_estado_solicitud_sesion e
            WHERE e.esFinal = 1 AND e.esAprobada = 1
            ORDER BY e.orden;

            IF @idEstadoAprobada IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'EstadoSolicitudSesion(esFinal = 1, esAprobada = 1)',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 7: escritura atomica bajo el bloqueo de la sesion
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_aprobar_solicitud_sesion;
                SET @savepointCreado = 1;
            END

            SELECT @fechaHoraInicio = s.fechaHoraInicio
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            SELECT @existeSolicitud = 1, @solicitudFinal = e.esFinal
            FROM dbo.SesionSolicitud ss
            INNER JOIN dbo.EstadoSolicitudSesion e ON e.id = ss.idEstado
            WHERE ss.sesion = @idSesionDefecto;

            IF @existeSolicitud = 0
                SET @codigoRechazo = 'SES_025';
            ELSE IF @solicitudFinal = 1
                SET @codigoRechazo = 'SES_024';
            ELSE IF EXISTS (SELECT 1 FROM dbo.SesionCancelacion sc WHERE sc.sesion = @idSesionDefecto)
                SET @codigoRechazo = 'SES_011';

            IF @codigoRechazo IS NULL
            BEGIN
                UPDATE dbo.SesionSolicitud
                SET idEstado = @idEstadoAprobada,
                    usuarioResolucion = @idUsuarioEjecutorDefecto,
                    fechaResolucionUtc = SYSUTCDATETIME(),
                    observacion = @observacionLimpia
                WHERE sesion = @idSesionDefecto;

                SELECT @totalActivos = COUNT(1)
                FROM dbo.uv_estudiante_grupo eg
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_026', @p_param1 = @idSesionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
            ELSE
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo, @p_param1 = @idSesionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- La rama de rechazo no escribe: solo se confirma la transaccion propia (libera el bloqueo).
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1
                    COMMIT TRANSACTION;
                ELSE IF XACT_STATE() = -1
                    ROLLBACK TRANSACTION;
                SET @transaccionPropia = 0;
            END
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
            ROLLBACK TRANSACTION sp_aprobar_solicitud_sesion;

        -- Transaccion externa condenada que no nos pertenece: se propaga al propietario
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
            THROW;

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
        idSesion                = IIF(@estadoResultado = 1, @idSesionDefecto, NULL),
        idGrupo                 = IIF(@estadoResultado = 1, @idGrupo, NULL),
        fechaHoraInicio         = IIF(@estadoResultado = 1, @fechaHoraInicio, NULL),
        totalEstudiantesActivos = IIF(@estadoResultado = 1, @totalActivos, NULL);
END;
GO

-- ---- schema/stored-procedures/usp_consultar_resumen_sesiones_grupo_docente.sql (texto anterior a la 78)

-- ============================================================================
-- usp_consultar_resumen_sesiones_grupo_docente (CIERRE-W3M, puntos 2 y 3; DEC-066)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- GRU_*, SEC_002). RBAC DOCENTE titular del grupo (el ambito se valida antes de leer filas).
-- Resumen del grupo para el docente, resuelto en la base con la hora actual (SYSUTCDATETIME(): las sesiones se guardan en UTC,
-- igual que uv_cumplimiento_sesion_grupo.estaVencida) y los umbrales de catalogo: una fila por sesion del grupo (orden numero)
-- con su estado temporal y sus conteos sobre las matriculas ACTIVAS, mas columnas del grupo repetidas en cada fila. Un grupo sin
-- sesiones devuelve UNA fila con idSesion NULL (conserva las columnas del grupo). Sin paginacion: las sesiones de un grupo son
-- acotadas (la lista de sesiones del grupo tampoco se pagina).
--   estadoSesion: CANCELADA (SesionCancelacion: incluye festivos; BD-6: las solicitudes de sesion RECHAZADAS se excluyen de filas y conteos); si no, PROGRAMADA cuando el horario
--   no esta confirmado (procedenciaTemporal NULL) o aun no inicia, EN_CURSO si inicio <= ahora < fin, EJECUTADA si fin <= ahora.
--   presentes / parciales / justificadas / ausentes: matriculas activas con codigoEstadoSesionEstudiante PRESENTE / PARCIAL /
--   JUSTIFICADA / AUSENTE (uv_asistencia_sesion_horas); sinRegistro = totalEstudiantes menos esas cuatro (0 si esta cancelada).
--   Grupo: sesionesProgramadas = todas las sesiones (incluye ejecutadas y canceladas), sesionesEjecutadas, sesionesCanceladas,
--   sesionesEnCurso, idSesionEnCurso, idSesionProxima (la PROGRAMADA confirmada con inicio > ahora mas cercana),
--   estudiantesActivos, estudiantesEnRiesgo (codigoPermanencia RIESGO o PERDIDA), promedioAsistencia (promedio de
--   porcentajeAsistenciaHoras de las matriculas activas; NULL si no hay horas dictadas), umbralAdvertencia, umbralPerdida.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_resumen_sesiones_grupo_docente]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @ahora DATETIME2(7) = SYSUTCDATETIME();

    EXEC dbo.usp_validar_consulta_grupo_docente_titular_interno
        @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto, @idGrupo = @idGrupo,
        @validarPaginacion = 0, @numeroPagina = NULL, @tamanoPagina = NULL,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 0
        THROW 51000, @mensajeTecnicoResultado, 1;

    DECLARE @sesiones TABLE (
        idSesion UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, numero INT NULL, nombre NVARCHAR(200) NULL,
        fechaHoraInicio DATETIME2(7) NULL, fechaHoraFin DATETIME2(7) NULL, procedenciaTemporal NVARCHAR(24) NULL,
        estadoSesion NVARCHAR(20) NOT NULL, estadoSolicitud NVARCHAR(50) NULL, pendienteAprobacion BIT NULL,
        presentes INT NOT NULL, parciales INT NOT NULL, justificadas INT NOT NULL, ausentes INT NOT NULL);

    INSERT INTO @sesiones
    SELECT
        s.idSesion, s.numero, s.nombre, s.fechaHoraInicio, s.fechaHoraFin, s.procedenciaTemporal,
        CASE WHEN s.estaCancelada = 1 THEN N'CANCELADA'
             WHEN s.procedenciaTemporal IS NULL THEN N'PROGRAMADA'
             WHEN s.fechaHoraFin <= @ahora THEN N'EJECUTADA'
             WHEN s.fechaHoraInicio <= @ahora THEN N'EN_CURSO'
             ELSE N'PROGRAMADA' END,
        s.estadoSolicitud, s.pendienteAprobacion,
        ISNULL(c.presentes, 0), ISNULL(c.parciales, 0), ISNULL(c.justificadas, 0), ISNULL(c.ausentes, 0)
    FROM dbo.uv_sesion_estado s
    OUTER APPLY (
        SELECT presentes    = SUM(IIF(h.codigoEstadoSesionEstudiante = N'PRESENTE', 1, 0)),
               parciales    = SUM(IIF(h.codigoEstadoSesionEstudiante = N'PARCIAL', 1, 0)),
               justificadas = SUM(IIF(h.codigoEstadoSesionEstudiante = N'JUSTIFICADA', 1, 0)),
               ausentes     = SUM(IIF(h.codigoEstadoSesionEstudiante = N'AUSENTE', 1, 0))
        FROM dbo.uv_asistencia_sesion_horas h
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.id = h.idEstudianteGrupo AND eg.codigoEstadoEstudiante = @codigoInscrita
        WHERE h.idGrupo = @idGrupoDefecto AND h.idSesion = s.idSesion
    ) c
    -- BD-6: una solicitud de sesion RECHAZADA nunca existio como clase: no aparece en el cronograma ni suma en sus conteos
    WHERE s.idGrupo = @idGrupoDefecto AND s.solicitudRechazada = 0;

    SELECT
        idSesion            = s.idSesion,
        numero              = s.numero,
        nombre              = s.nombre,
        fechaHoraInicio     = s.fechaHoraInicio,
        fechaHoraFin        = s.fechaHoraFin,
        procedenciaTemporal = s.procedenciaTemporal,
        estadoSesion        = s.estadoSesion,
        estadoSolicitud     = s.estadoSolicitud,
        pendienteAprobacion = s.pendienteAprobacion,
        totalEstudiantes    = ga.estudiantesActivos,
        presentes           = s.presentes,
        parciales           = s.parciales,
        justificadas        = s.justificadas,
        ausentes            = s.ausentes,
        sinRegistro         = CASE WHEN s.estadoSesion = N'CANCELADA' THEN 0
                                   ELSE IIF(ga.estudiantesActivos - s.presentes - s.parciales - s.justificadas - s.ausentes < 0, 0,
                                            ga.estudiantesActivos - s.presentes - s.parciales - s.justificadas - s.ausentes) END,
        sesionesProgramadas = (SELECT COUNT(1) FROM @sesiones),
        sesionesEjecutadas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EJECUTADA'),
        sesionesCanceladas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'CANCELADA'),
        sesionesEnCurso     = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO'),
        idSesionEnCurso     = (SELECT TOP 1 x.idSesion FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO'
                               ORDER BY x.fechaHoraInicio ASC, x.numero ASC),
        idSesionProxima     = (SELECT TOP 1 x.idSesion FROM @sesiones x
                               WHERE x.estadoSesion = N'PROGRAMADA' AND x.procedenciaTemporal IS NOT NULL AND x.fechaHoraInicio > @ahora
                               ORDER BY x.fechaHoraInicio ASC, x.numero ASC),
        estudiantesActivos  = ga.estudiantesActivos,
        estudiantesEnRiesgo = ga.estudiantesEnRiesgo,
        promedioAsistencia  = ga.promedioAsistencia,
        umbralAdvertencia   = ga.umbralAdvertencia,
        umbralPerdida       = ga.umbralPerdida
    FROM (
        SELECT estudiantesActivos  = COUNT(r.idEstudianteGrupo),
               estudiantesEnRiesgo = ISNULL(SUM(IIF(r.codigoPermanencia IN (N'RIESGO', N'PERDIDA'), 1, 0)), 0),
               promedioAsistencia  = CAST(IIF(ISNULL(SUM(r.horasDictadas), 0) = 0, NULL, AVG(r.porcentajeAsistenciaHoras)) AS DECIMAL(5,2)),
               umbralAdvertencia   = MAX(r.umbralAdvertencia),
               umbralPerdida       = MAX(r.umbralPerdida)
        FROM dbo.uv_resumen_asistencia_estudiante_grupo r
        WHERE r.idGrupo = @idGrupoDefecto AND r.codigoEstadoEstudiante = @codigoInscrita
    ) ga
    LEFT JOIN @sesiones s ON 1 = 1
    ORDER BY s.numero ASC, s.idSesion ASC;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_destinatarios_sesion_cancelada.sql (texto anterior a la 78)

-- ============================================================================
-- usp_consultar_destinatarios_sesion_cancelada (CULM-001 B.1, HU047; CONTRACT §2.7.3)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET sin paginacion (<= cupo del grupo).
-- Destinatarios de la notificacion SESION_CANCELADA: las matriculas activas (MATRICULA/ESTADO_INSCRITA) del grupo de
-- la sesion, solo si la sesion esta cancelada (si no, 0 filas). RBAC DOCENTE + titularidad 'SESION' dentro del SP
-- (THROW 51000 con el mensaje tecnico si falla). Mismo formato que usp_consultar_destinatarios_reclamo_asistencia: el
-- correo es de uso interno del NotificacionPort; el backend no lo expone por HTTP ni lo escribe en logs.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_destinatarios_sesion_cancelada]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idSesion          UNIQUEIDENTIFIER
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idSesionDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoMatriculaActiva NVARCHAR(10)    = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000);
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000);
    DECLARE @estadoResultado BIT;

    -- Correlacion, ejecutor y sesion obligatorios, RBAC DOCENTE y titularidad 'SESION' (validacion compartida)
    EXEC dbo.usp_validar_docente_titular_sesion_interno
        @idSesion = @idSesion,
        @idUsuarioEjecutor = @idUsuarioEjecutor,
        @idCorrelacion = @idCorrelacion,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;

    IF @estadoResultado = 0
        THROW 51000, @mensajeTecnicoResultado, 1;

    SELECT
        idEstudiante      = eg.idEstudiante,
        idUsuario         = ei.idUsuario,
        nombreCompleto    = CAST(ei.nombreCompleto AS NVARCHAR(400)),
        correo            = u.correo,
        nombreAsignatura  = g.nombreAsignatura,
        nombreGrupo       = CAST(CONCAT(N'G', FORMAT(g.codigo, '00'), N' de ', g.nombreAsignatura) AS NVARCHAR(300)),
        nombreDocente     = CAST(di.nombreCompleto AS NVARCHAR(400)),
        fechaHoraInicio   = se.fechaHoraInicio,
        fechaHoraFin      = se.fechaHoraFin,
        motivoCancelacion = se.motivoCancelacion
    FROM dbo.uv_sesion_estado se
    INNER JOIN dbo.uv_grupo g               ON g.id = se.idGrupo
    INNER JOIN dbo.uv_docente_identidad di  ON di.id = g.idDocente
    INNER JOIN dbo.uv_estudiante_grupo eg   ON eg.idGrupo = se.idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva
    INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
    INNER JOIN dbo.uv_usuario u             ON u.id = ei.idUsuario
    WHERE se.idSesion = @idSesionDefecto
      AND se.estaCancelada = 1
    ORDER BY ei.nombreCompleto, eg.idEstudiante;
END;
GO

-- ---- objetos y datos nuevos de la 78
IF OBJECT_ID(N'dbo.usp_validar_sesion_extraordinaria_interno', N'P') IS NOT NULL DROP PROCEDURE [dbo].[usp_validar_sesion_extraordinaria_interno];
GO
IF OBJECT_ID(N'dbo.ufn_sesion_inicio_ya_paso', N'FN') IS NOT NULL DROP FUNCTION [dbo].[ufn_sesion_inicio_ya_paso];
GO
DELETE FROM dbo.CatalogoParametro WHERE grupo = 'SESION' AND clave = 'DURACION_MAXIMA_HORAS';
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('SES_029', 'SES_030', 'SES_031');
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('SES_029', 'SES_030', 'SES_031');
GO
