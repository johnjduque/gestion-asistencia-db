-- ============================================================================
-- MIGRACION UP 78: E2E 2026-11-30, paquete B (sesiones extraordinarias)
--   H-02: crear una sesion con inicio pasado (SES_029) y aprobar una solicitud vencida (SES_031) se rechazan.
--   H-21: duracion maxima SESION/DURACION_MAXIMA_HORAS (SES_030) al crear y al reprogramar.
--   H-22: los contadores del resumen del docente no cuentan solicitudes pendientes.
--   H-23: usp_consultar_destinatarios_sesion_cancelada admite @estaCancelada = 0 (aviso de reprogramacion).
--   Objetos nuevos: ufn_sesion_inicio_ya_paso, usp_validar_sesion_extraordinaria_interno (DENY al rol runtime).
--   uv_sesion_estado se recompila con su texto vigente (columna solicitudRechazada al final, BD-6, que ninguna migracion anterior
--   entregaba y que usp_consultar_resumen_sesiones_grupo_docente necesita). Sin cambios de columnas de tablas. Idempotente.
--   Down: 78_e2e_b_sesiones_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 78 UP: sesiones extraordinarias (E2E paquete B)';
GO
-- ---- schema/seed/77_e2e_b_sesiones.sql

-- E2E 2026-11-30, paquete B (sesiones extraordinarias). Migracion 78. Idempotente; no pisa el valor administrado del parametro.
--   SESION/DURACION_MAXIMA_HORAS: una sesion creada o reprogramada a mano no puede durar mas de este numero de horas (H-21).
--   SES_029: la sesion solicitada ya empezo (H-02).   SES_030: la sesion supera la duracion maxima ({} = horas) (H-21).
--   SES_031: la solicitud venció antes de aprobarse (H-02).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('SESION', 'DURACION_MAXIMA_HORAS', N'6', 'INT', N'6')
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
    ('SES_029', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe empezar en una fecha y hora futuras; no se puede programar ni mover una sesión a un momento que ya pasó.'),
    ('SES_030', 'BUSINESS_ERROR', 'MEDIO', N'La sesión no puede durar más de {} horas.'),
    ('SES_031', 'BUSINESS_ERROR', 'MEDIO', N'La solicitud venció porque la sesión ya empezó; el docente debe solicitar una nueva fecha.')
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
    ('SES_029', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-02: fechaHoraInicio es anterior o igual a la hora actual (usp_validar_sesion_extraordinaria_interno); la sesion no se crea ni se reprograma.'),
    ('SES_030', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-21: la duracion de la sesion supera SESION/DURACION_MAXIMA_HORAS ({} horas); la sesion no se crea ni se reprograma.'),
    ('SES_031', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-02: usp_aprobar_solicitud_sesion con la sesion {} sin cambios; la solicitud pendiente tiene fechaHoraInicio anterior o igual a la hora actual.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

-- ---- schema/functions/ufn_sesion_inicio_ya_paso.sql

-- E2E H-02 (paquete B): 1 si el inicio de una sesion ya paso (inicio <= ahora), 0 si aun no empieza, NULL si no se puede decidir.
-- Una sesion con procedencia UTC_V2 guarda instantes UTC y se compara con SYSUTCDATETIME(). Una sesion v1 (procedencia NULL) guarda
-- la hora local de la institucion sin zona y se compara con la hora actual en TIEMPO/ZONA_HORARIA_SQLSERVER. Fail-closed: una zona
-- ausente o desconocida (solo necesaria para v1) o un inicio NULL devuelven NULL. Sin acceso a tablas de negocio.
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_inicio_ya_paso]
(
    @fechaHoraInicio     DATETIME2,
    @procedenciaTemporal NVARCHAR(24)
)
RETURNS BIT
AS
BEGIN
    DECLARE @zonaHoraria SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @ahora       DATETIME2 = SYSUTCDATETIME();

    IF @fechaHoraInicio IS NULL
        RETURN NULL;

    IF @procedenciaTemporal IS NOT NULL
        RETURN IIF(@fechaHoraInicio <= @ahora, 1, 0);

    IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        RETURN NULL;

    RETURN IIF(@fechaHoraInicio <= CAST(@ahora AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2), 1, 0);
END;
GO

-- ---- schema/stored-procedures/usp_validar_sesion_extraordinaria_interno.sql

-- E2E H-02 / H-21 (paquete B): reglas de la sesion extraordinaria que el docente solicita o reprograma a mano.
--   * @exigirInicioFuturo = 1: el inicio debe ser posterior a ahora (SES_029). Solo al crear: la actualizacion puede corregir sesiones antiguas.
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

-- ---- schema/security/rol_asistencias_runtime_e2e_b.sql

-- E2E 2026-11-30, paquete B: el validador interno de la sesion extraordinaria solo se alcanza por encadenamiento de propiedad
-- desde usp_crear_sesion_interno y usp_actualizar_sesion_interno; el rol runtime no lo ejecuta directo.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO
IF OBJECT_ID(N'dbo.usp_validar_sesion_extraordinaria_interno', N'P') IS NULL
    THROW 52781, 'E2E_B_RUNTIME: usp_validar_sesion_extraordinaria_interno requerido ausente.', 1;
GO
DENY EXECUTE ON [dbo].[usp_validar_sesion_extraordinaria_interno] TO [rol_asistencias_runtime];
GO

-- ---- schema/views/uv_sesion_estado.sql

-- CULM-001 B.1 (CONTRACT §2.5): una fila por sesion (sobre uv_sesion_v2, que no se modifica) con su estado de
-- cancelacion (dbo.SesionCancelacion, LEFT) y la ventana de registro con tolerancia:
--   ventanaAperturaUtc = inicio - ASISTENCIA/TOLERANCIA_MINUTOS (NULL si la procedencia temporal es INDETERMINADA)
--   ventanaCierreUtc   = fin + ASISTENCIA/MARGEN_RETARDO_MINUTOS
--   ventanaAbierta     = no cancelada, procedencia confirmada y apertura <= SYSUTCDATETIME() < cierre
-- Los dos parametros se leen una sola vez (CROSS APPLY); un parametro ausente o negativo vale 0 (regla estricta).
-- horasSesion = minutos de la sesion / 60 (0 si fin <= inicio).
-- CULM-001 / DEC-065 (2): estadoSolicitud (codigo de EstadoSolicitudSesion; NULL si la sesion no tiene solicitud: generadas y manuales
-- anteriores a DEC-065) y pendienteAprobacion (solicitud en espera): una sesion pendiente no tiene ventana abierta ni admite tomas.
-- BD-6 (columna AL FINAL): solicitudRechazada = la solicitud de sesion extraordinaria fue RECHAZADA (estado final no aprobado): la sesion nunca
-- existio como clase, por eso las consultas del cronograma la excluyen de listados y conteos (queda solo en las solicitudes de sesion).
-- CULM-001 B.2 (CONTRACT §2.5): totalTomas (tomas de la sesion), tieneTomaAbierta e idTomaAbierta (la toma sin fechaCierreUtc).
CREATE OR ALTER VIEW [dbo].[uv_sesion_estado]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        numero = s.numero,
        nombre = s.nombre,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        procedenciaTemporal = s.procedenciaTemporal,
        estaCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT),
        idTipoCancelacion = tc.id,
        codigoTipoCancelacion = tc.codigo,
        nombreTipoCancelacion = tc.nombre,
        esCancelacionAutomatica = tc.esAutomatica,
        motivoCancelacion = sc.motivo,
        idDiaFestivo = sc.diaFestivo,
        nombreDiaFestivo = df.nombre,
        fechaCancelacionUtc = sc.fechaCancelacionUtc,
        idUsuarioCancelacion = sc.usuarioEjecutor,
        ventanaAperturaUtc = IIF(s.procedenciaTemporal IS NULL, NULL, DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio)),
        ventanaCierreUtc = DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin),
        ventanaAbierta = CAST(IIF(sc.sesion IS NULL
                                  AND s.procedenciaTemporal IS NOT NULL
                                  AND (esol.esFinal IS NULL OR esol.esFinal = 1)
                                  AND DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio) <= SYSUTCDATETIME()
                                  AND SYSUTCDATETIME() < DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin), 1, 0) AS BIT),
        horasSesion = CAST(IIF(s.fechaHoraFin > s.fechaHoraInicio,
                               CAST(DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin) AS DECIMAL(12,6)) / 60, 0) AS DECIMAL(12,6)),
        totalTomas = tm.totalTomas,
        tieneTomaAbierta = CAST(IIF(tm.idTomaAbierta IS NULL, 0, 1) AS BIT),
        idTomaAbierta = tm.idTomaAbierta,
        estadoSolicitud = esol.codigo,
        pendienteAprobacion = CAST(IIF(esol.esFinal = 0, 1, 0) AS BIT),
        solicitudRechazada = CAST(IIF(esol.esFinal = 1 AND esol.esAprobada = 0, 1, 0) AS BIT)
FROM    dbo.uv_sesion_v2 s
CROSS APPLY (
        SELECT  toleranciaMinutos = IIF(t.valor IS NULL OR t.valor < 0, 0, t.valor),
                margenMinutos = IIF(m.valor IS NULL OR m.valor < 0, 0, m.valor)
        FROM    (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS')) t
        CROSS JOIN (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS')) m
) p
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = s.id
LEFT JOIN dbo.uv_tipo_cancelacion_sesion tc
ON      tc.id = sc.tipoCancelacion
LEFT JOIN dbo.DiaFestivo df
ON      df.id = sc.diaFestivo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
OUTER APPLY (
        SELECT  totalTomas = COUNT(1),
                idTomaAbierta = MAX(IIF(t.fechaCierreUtc IS NULL, CAST(t.id AS NVARCHAR(36)), NULL))
        FROM    dbo.TomaAsistencia t
        WHERE   t.sesion = s.id
) tm0
CROSS APPLY (SELECT totalTomas = ISNULL(tm0.totalTomas, 0), idTomaAbierta = CAST(tm0.idTomaAbierta AS UNIQUEIDENTIFIER)) tm;
GO

-- ---- schema/stored-procedures/usp_crear_sesion_interno.sql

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
-- E2E H-02 / H-21 (PASO 2.7): una sesion que ya empezo se rechaza con SES_029 y una que supera SESION/DURACION_MAXIMA_HORAS con SES_030, sin escribir.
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

        -- PASO 2.7 (E2E H-02 / H-21): la sesion extraordinaria empieza en el futuro (SES_029) y no dura mas de SESION/DURACION_MAXIMA_HORAS (SES_030)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_extraordinaria_interno
                @fechaHoraInicio = @fechaHoraInicio,
                @fechaHoraFin = @fechaHoraFin,
                @procedenciaTemporal = @procedenciaTemporal,
                @exigirInicioFuturo = 1,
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

-- ---- schema/stored-procedures/usp_actualizar_sesion_interno.sql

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

                -- E2E H-21: el horario nuevo no supera SESION/DURACION_MAXIMA_HORAS (SES_030). No exige inicio futuro: corregir una sesion antigua es valido.
                IF @estadoResultado = 1
                EXEC dbo.usp_validar_sesion_extraordinaria_interno
                    @fechaHoraInicio = @fechaHoraInicio,
                    @fechaHoraFin = @fechaHoraFin,
                    @procedenciaTemporal = @procedenciaTemporal,
                    @exigirInicioFuturo = 0,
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

-- ---- schema/stored-procedures/usp_aprobar_solicitud_sesion.sql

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
--   * E2E H-02: una solicitud cuyo inicio ya paso esta vencida y no se aprueba (SES_031, sin escribir ni avisar); el docente debe solicitar
--     una nueva fecha. Rechazarla si sigue permitido (usp_rechazar_solicitud_sesion);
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
    DECLARE @procedenciaTemporal NVARCHAR(24);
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

            SELECT @fechaHoraInicio = s.fechaHoraInicio, @procedenciaTemporal = s.procedenciaTemporal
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
            ELSE IF ISNULL(dbo.ufn_sesion_inicio_ya_paso(@fechaHoraInicio, @procedenciaTemporal), 1) = 1
                SET @codigoRechazo = 'SES_031';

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

-- ---- schema/stored-procedures/usp_consultar_resumen_sesiones_grupo_docente.sql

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
--   Grupo: sesionesProgramadas = todas las sesiones APROBADAS (incluye ejecutadas y canceladas; E2E H-22: una solicitud de sesion
--   pendiente de aprobacion sigue en las filas pero NO suma en los contadores ni en idSesionEnCurso/idSesionProxima), sesionesEjecutadas, sesionesCanceladas,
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
        sesionesProgramadas = (SELECT COUNT(1) FROM @sesiones x WHERE ISNULL(x.pendienteAprobacion, 0) = 0),
        sesionesEjecutadas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EJECUTADA' AND ISNULL(x.pendienteAprobacion, 0) = 0),
        sesionesCanceladas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'CANCELADA' AND ISNULL(x.pendienteAprobacion, 0) = 0),
        sesionesEnCurso     = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO' AND ISNULL(x.pendienteAprobacion, 0) = 0),
        idSesionEnCurso     = (SELECT TOP 1 x.idSesion FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO' AND ISNULL(x.pendienteAprobacion, 0) = 0
                               ORDER BY x.fechaHoraInicio ASC, x.numero ASC),
        idSesionProxima     = (SELECT TOP 1 x.idSesion FROM @sesiones x
                               WHERE x.estadoSesion = N'PROGRAMADA' AND x.procedenciaTemporal IS NOT NULL AND x.fechaHoraInicio > @ahora
                                 AND ISNULL(x.pendienteAprobacion, 0) = 0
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

-- ---- schema/stored-procedures/usp_consultar_destinatarios_sesion_cancelada.sql

-- ============================================================================
-- usp_consultar_destinatarios_sesion_cancelada (CULM-001 B.1, HU047; CONTRACT §2.7.3)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET sin paginacion (<= cupo del grupo).
-- Destinatarios de la notificacion SESION_CANCELADA: las matriculas activas (MATRICULA/ESTADO_INSCRITA) del grupo de
-- la sesion, solo si la sesion esta cancelada (si no, 0 filas). RBAC DOCENTE + titularidad 'SESION' dentro del SP
-- (THROW 51000 con el mensaje tecnico si falla). Mismo formato que usp_consultar_destinatarios_reclamo_asistencia: el
-- correo es de uso interno del NotificacionPort; el backend no lo expone por HTTP ni lo escribe en logs.
-- E2E H-23: @estaCancelada = 0 devuelve los mismos destinatarios de una sesion NO cancelada y ya aprobada (aviso SESION_REPROGRAMADA
-- del cambio de fecha u hora; motivoCancelacion llega NULL; una solicitud pendiente no se avisa). El valor por defecto (1) conserva el
-- contrato de la cancelacion.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_destinatarios_sesion_cancelada]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idSesion          UNIQUEIDENTIFIER,
    @estaCancelada     BIT = 1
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
      AND se.estaCancelada = @estaCancelada
      AND (@estaCancelada = 1 OR ISNULL(se.pendienteAprobacion, 0) = 0)
    ORDER BY ei.nombreCompleto, eg.idEstudiante;
END;
GO

