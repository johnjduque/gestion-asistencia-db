-- ============================================================================
-- MIGRACION UP 107: hora local + zona de las sesiones futuras (UTC-ZONA-001)
--   Recomendacion del asesor (2026-12-06): un evento futuro con lugar se guarda como hora local + NOMBRE de la zona
--   (no solo el instante UTC ni el desfase), para recalcular el instante si cambian las reglas de la zona.
--   Crea dbo.SesionHorarioLocal (+ FK a dbo.Sesion), la vista interna dbo.uv_sesion_horario_local y el job
--   dbo.usp_recalcular_sesiones_futuras_zona; concede EXECUTE al rol runtime y niega DML sobre la tabla y SELECT sobre la vista.
--   No altera dbo.Sesion ni los SP congelados de sesion.
--   Down: 107_utc_zona_sesiones_futuras_down.sql.
--   Contrato: docs/work-items/UTC-ZONA-001-sesiones-futuras/CONTRACT.md. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 107 UP: hora local + zona de las sesiones futuras (UTC-ZONA-001)';
GO
-- UTC-ZONA-001 (2026-12-06, docs/work-items/UTC-ZONA-001-sesiones-futuras/CONTRACT.md): hora local y NOMBRE de la zona
-- (IANA y su equivalente de SQL Server) con que se programo cada sesion futura. dbo.Sesion guarda el instante UTC; esta
-- tabla guarda la intencion "09:00 en America/Bogota" para que usp_recalcular_sesiones_futuras_zona vuelva a calcular el
-- instante si cambian las reglas de la zona (tzdata). No altera dbo.Sesion (congelada, DB-GP-001).
--   fechaHoraInicioUtcVigente / fechaHoraFinUtcVigente: instante de dbo.Sesion la ultima vez que se capturo o recalculo.
--   Si dbo.Sesion ya no coincide, la sesion se reprogramo por otro flujo y la hora local se vuelve a capturar.
IF OBJECT_ID('dbo.[SesionHorarioLocal]', 'U') IS NULL
BEGIN
    CREATE TABLE [dbo].[SesionHorarioLocal] (
        [sesion]                    UNIQUEIDENTIFIER NOT NULL,
        [fechaHoraInicioLocal]      DATETIME2(7)     NOT NULL,
        [fechaHoraFinLocal]         DATETIME2(7)     NOT NULL,
        [zonaHorariaIana]           NVARCHAR(64)     NOT NULL,
        [zonaHorariaSqlServer]      NVARCHAR(128)    NOT NULL,
        [fechaHoraInicioUtcVigente] DATETIME2(7)     NOT NULL,
        [fechaHoraFinUtcVigente]    DATETIME2(7)     NOT NULL,
        [fechaRegistroUtc]          DATETIME2(7)     NOT NULL CONSTRAINT [DF_SesionHorarioLocal_fechaRegistroUtc] DEFAULT SYSUTCDATETIME(),
        [fechaRecalculoUtc]         DATETIME2(7)     NULL,
        [idCorrelacion]             UNIQUEIDENTIFIER NOT NULL,
        CONSTRAINT [PK_SesionHorarioLocal] PRIMARY KEY CLUSTERED ([sesion]),
        CONSTRAINT [CK_SesionHorarioLocal_RangoLocal] CHECK ([fechaHoraFinLocal] > [fechaHoraInicioLocal]),
        CONSTRAINT [CK_SesionHorarioLocal_RangoUtc] CHECK ([fechaHoraFinUtcVigente] > [fechaHoraInicioUtcVigente])
    );
END
GO

IF OBJECT_ID('dbo.FK_SesionHorarioLocal_Sesion', 'F') IS NULL
    ALTER TABLE [dbo].[SesionHorarioLocal] WITH CHECK
    ADD CONSTRAINT [FK_SesionHorarioLocal_Sesion] FOREIGN KEY ([sesion]) REFERENCES [dbo].[Sesion] ([id]);
GO

-- UTC-ZONA-001 (2026-12-06): vista delgada de lectura sobre dbo.SesionHorarioLocal (uso interno de los SP; DENY SELECT al
-- rol runtime en zz_rol_asistencias_runtime_skills_bd_vistas_internas.sql). Las escrituras y las lecturas con bloqueo van
-- a la tabla.
CREATE OR ALTER VIEW [dbo].[uv_sesion_horario_local]
AS
SELECT		idSesion = sesion,
			fechaHoraInicioLocal,
			fechaHoraFinLocal,
			zonaHorariaIana,
			zonaHorariaSqlServer,
			fechaHoraInicioUtcVigente,
			fechaHoraFinUtcVigente,
			fechaRegistroUtc,
			fechaRecalculoUtc,
			idCorrelacion
FROM		dbo.SesionHorarioLocal
GO

-- ============================================================================
-- usp_recalcular_sesiones_futuras_zona (UTC-ZONA-001, docs/work-items/UTC-ZONA-001-sesiones-futuras/CONTRACT.md)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION. Job diario del servidor (sin usuario, como usp_cerrar_tomas_vencidas).
-- Resultset: una fila por sesion cuyo instante UTC se recalculo en esta pasada:
--   idSesion, idGrupo, fechaHoraInicioAnteriorUtc, fechaHoraFinAnteriorUtc, fechaHoraInicioUtc, fechaHoraFinUtc.
--
-- Regla (recomendacion del asesor, 2026-12-06): lo que ya paso se guarda como instante UTC; un evento FUTURO con lugar se
-- guarda como hora local + NOMBRE de la zona, porque las reglas de la zona (tzdata) cambian y un instante calculado hoy
-- puede dejar de caer a la hora pactada. Las sesiones se dictan en la institucion, asi que su zona es la institucional
-- (TIEMPO/ZONA_HORARIA_IANA y TIEMPO/ZONA_HORARIA_SQLSERVER).
--
-- Sesiones candidatas: futuras (fechaHoraInicio > ahora), con procedenciaTemporal confirmada en UTC (no las v1 sin zona,
-- que son ambiguas), no canceladas y sin tomas ni registros de asistencia.
--   PASO 2: captura la hora local de las candidatas sin fila en dbo.SesionHorarioLocal y vuelve a capturarla si dbo.Sesion
--           cambio por otro flujo (reprogramacion) desde la ultima pasada. La captura usa la zona vigente del parametro.
--   PASO 3: con la hora local y la zona guardadas de cada fila, vuelve a convertir a UTC con las reglas actuales de SQL
--           Server. Si el instante cambio, actualiza dbo.Sesion (reafirmando procedenciaTemporal, tr_Sesion_procedencia_temporal)
--           y la fila. Omite la sesion si la hora local ya no existe en la zona (salto de reloj) o si quedaria en el pasado.
--   PASO 4: un evento de auditoria por sesion recalculada.
-- Lecturas a la tabla con bloqueo (excepcion de lecturas con bloqueo): dbo.Sesion y dbo.SesionHorarioLocal se leen con
-- UPDLOCK/HOLDLOCK dentro de la transaccion para no pisar una reprogramacion concurrente. El resto se lee por vistas.
-- Transaccion propia o savepoint (REC4 §4), sin XACT_ABORT para no condenar la transaccion de un llamador.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_recalcular_sesiones_futuras_zona]
(
    @idCorrelacion UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @zonaHorariaIana      NVARCHAR(64);
    DECLARE @zonaHorariaSqlServer NVARCHAR(128);
    DECLARE @ahora                DATETIME2(7) = SYSUTCDATETIME();
    DECLARE @transaccionPropia    BIT = 0;
    DECLARE @savepointCreado      BIT = 0;
    DECLARE @estadoTransaccion    INT;

    DECLARE @candidatas TABLE (
        idSesion        UNIQUEIDENTIFIER PRIMARY KEY,
        idGrupo         UNIQUEIDENTIFIER NOT NULL,
        fechaHoraInicio DATETIME2(7)     NOT NULL,
        fechaHoraFin    DATETIME2(7)     NOT NULL
    );
    DECLARE @recalculadas TABLE (
        idSesion                   UNIQUEIDENTIFIER PRIMARY KEY,
        idGrupo                    UNIQUEIDENTIFIER NOT NULL,
        fechaHoraInicioAnteriorUtc DATETIME2(7)     NOT NULL,
        fechaHoraFinAnteriorUtc    DATETIME2(7)     NOT NULL,
        fechaHoraInicioUtc         DATETIME2(7)     NOT NULL,
        fechaHoraFinUtc            DATETIME2(7)     NOT NULL,
        fechaHoraInicioLocal       DATETIME2(7)     NOT NULL,
        zonaHorariaIana            NVARCHAR(64)     NOT NULL
    );

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: zona institucional (nombre IANA y nombre de SQL Server) valida
        SELECT TOP 1 @zonaHorariaIana = TRIM(CONVERT(NVARCHAR(64), p.valor))
        FROM dbo.uv_parametro p
        WHERE p.grupo = 'TIEMPO' AND p.clave = 'ZONA_HORARIA_IANA' AND p.estaActivo = 1;

        SELECT TOP 1 @zonaHorariaSqlServer = TRIM(CONVERT(NVARCHAR(128), p.valor))
        FROM dbo.uv_parametro p
        WHERE p.grupo = 'TIEMPO' AND p.clave = 'ZONA_HORARIA_SQLSERVER' AND p.estaActivo = 1;

        IF @zonaHorariaIana IS NULL OR @zonaHorariaIana = N''
        BEGIN
            THROW 52901, 'DBCODE=GEN_001|UTC_ZONA_001_PARAMETRO_AUSENTE: falta TIEMPO/ZONA_HORARIA_IANA.', 1;
        END

        IF @zonaHorariaSqlServer IS NULL
           OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHorariaSqlServer)
        BEGIN
            THROW 52902, 'DBCODE=GEN_001|UTC_ZONA_001_PARAMETRO_INVALIDO: TIEMPO/ZONA_HORARIA_SQLSERVER ausente o no reconocida por sys.time_zone_info.', 1;
        END

        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @transaccionPropia = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION sp_recalculo_zona;
            SET @savepointCreado = 1;
        END

        -- PASO 1.1: candidatas (futuras, en UTC confirmado, sin cancelacion, sin tomas ni asistencias), bloqueadas
        INSERT INTO @candidatas (idSesion, idGrupo, fechaHoraInicio, fechaHoraFin)
        SELECT s.id, s.grupo, s.fechaHoraInicio, s.fechaHoraFin
        FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
        WHERE s.fechaHoraInicio > @ahora
          AND s.procedenciaTemporal IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = s.id)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_toma_asistencia_registro t WHERE t.idSesion = s.id)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_asistencia a WHERE a.idSesion = s.id);

        -- PASO 2: capturar la hora local de las candidatas nuevas o reprogramadas por otro flujo
        UPDATE h
        SET fechaHoraInicioLocal      = CAST((c.fechaHoraInicio AT TIME ZONE 'UTC') AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2(7)),
            fechaHoraFinLocal         = CAST((c.fechaHoraFin AT TIME ZONE 'UTC') AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2(7)),
            zonaHorariaIana           = @zonaHorariaIana,
            zonaHorariaSqlServer      = @zonaHorariaSqlServer,
            fechaHoraInicioUtcVigente = c.fechaHoraInicio,
            fechaHoraFinUtcVigente    = c.fechaHoraFin,
            fechaRegistroUtc          = @ahora,
            fechaRecalculoUtc         = NULL,
            idCorrelacion             = @idCorrelacionDefecto
        FROM dbo.SesionHorarioLocal h WITH (UPDLOCK, HOLDLOCK)
        INNER JOIN @candidatas c ON c.idSesion = h.sesion
        WHERE h.fechaHoraInicioUtcVigente <> c.fechaHoraInicio
           OR h.fechaHoraFinUtcVigente <> c.fechaHoraFin;

        INSERT INTO dbo.SesionHorarioLocal (sesion, fechaHoraInicioLocal, fechaHoraFinLocal, zonaHorariaIana, zonaHorariaSqlServer,
                                            fechaHoraInicioUtcVigente, fechaHoraFinUtcVigente, fechaRegistroUtc, idCorrelacion)
        SELECT c.idSesion,
               CAST((c.fechaHoraInicio AT TIME ZONE 'UTC') AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2(7)),
               CAST((c.fechaHoraFin AT TIME ZONE 'UTC') AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2(7)),
               @zonaHorariaIana, @zonaHorariaSqlServer, c.fechaHoraInicio, c.fechaHoraFin, @ahora, @idCorrelacionDefecto
        FROM @candidatas c
        WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_horario_local h WHERE h.idSesion = c.idSesion);

        -- PASO 3: volver a convertir la hora local guardada con las reglas actuales de su zona
        INSERT INTO @recalculadas (idSesion, idGrupo, fechaHoraInicioAnteriorUtc, fechaHoraFinAnteriorUtc, fechaHoraInicioUtc,
                                   fechaHoraFinUtc, fechaHoraInicioLocal, zonaHorariaIana)
        SELECT x.idSesion, x.idGrupo, x.fechaHoraInicio, x.fechaHoraFin, x.inicioUtc, x.finUtc, x.fechaHoraInicioLocal, x.zonaHorariaIana
        FROM (
            SELECT c.idSesion, c.idGrupo, c.fechaHoraInicio, c.fechaHoraFin, h.fechaHoraInicioLocal, h.fechaHoraFinLocal,
                   h.zonaHorariaIana, h.zonaHorariaSqlServer,
                   inicioUtc = CAST((h.fechaHoraInicioLocal AT TIME ZONE h.zonaHorariaSqlServer) AT TIME ZONE 'UTC' AS DATETIME2(7)),
                   finUtc    = CAST((h.fechaHoraFinLocal AT TIME ZONE h.zonaHorariaSqlServer) AT TIME ZONE 'UTC' AS DATETIME2(7))
            FROM @candidatas c
            INNER JOIN dbo.uv_sesion_horario_local h ON h.idSesion = c.idSesion
            WHERE EXISTS (SELECT 1 FROM sys.time_zone_info z WHERE z.[name] = h.zonaHorariaSqlServer)
        ) x
        WHERE (x.inicioUtc <> x.fechaHoraInicio OR x.finUtc <> x.fechaHoraFin)
          AND x.inicioUtc > @ahora
          AND x.finUtc > x.inicioUtc
          -- la hora local debe seguir existiendo en la zona (un salto de reloj la desplazaria)
          AND CAST((x.inicioUtc AT TIME ZONE 'UTC') AT TIME ZONE x.zonaHorariaSqlServer AS DATETIME2(7)) = x.fechaHoraInicioLocal
          AND CAST((x.finUtc AT TIME ZONE 'UTC') AT TIME ZONE x.zonaHorariaSqlServer AS DATETIME2(7)) = x.fechaHoraFinLocal;

        UPDATE s
        SET fechaHoraInicio     = r.fechaHoraInicioUtc,
            fechaHoraFin        = r.fechaHoraFinUtc,
            procedenciaTemporal = s.procedenciaTemporal
        FROM dbo.Sesion s
        INNER JOIN @recalculadas r ON r.idSesion = s.id;

        UPDATE h
        SET fechaHoraInicioUtcVigente = r.fechaHoraInicioUtc,
            fechaHoraFinUtcVigente    = r.fechaHoraFinUtc,
            fechaRecalculoUtc         = @ahora,
            idCorrelacion             = @idCorrelacionDefecto
        FROM dbo.SesionHorarioLocal h
        INNER JOIN @recalculadas r ON r.idSesion = h.sesion;

        -- PASO 4: auditoria de cada sesion recalculada
        INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId,
                                         httpMethod, path, httpStatus, metadata)
        SELECT NEWID(), SYSDATETIMEOFFSET(), N'SISTEMA', 'SYSTEM', 'SESION_RECALCULADA_ZONA', 'Sesion', CONVERT(NVARCHAR(36), r.idSesion),
               'SUCCESS', @idCorrelacionDefecto, 'JOB', N'/jobs/recalculo-sesiones-futuras-zona', 200,
               (SELECT inicioAnteriorUtc = r.fechaHoraInicioAnteriorUtc, inicioUtc = r.fechaHoraInicioUtc,
                       inicioLocal = r.fechaHoraInicioLocal, zonaHoraria = r.zonaHorariaIana
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
        FROM @recalculadas r;

        IF @transaccionPropia = 1
        BEGIN
            COMMIT TRANSACTION;
        END

        -- PASO 5: resultset del job (una fila por sesion recalculada)
        SELECT idSesion, idGrupo, fechaHoraInicioAnteriorUtc, fechaHoraFinAnteriorUtc, fechaHoraInicioUtc, fechaHoraFinUtc
        FROM @recalculadas
        ORDER BY fechaHoraInicioUtc, idSesion;
    END TRY
    BEGIN CATCH
        -- PASO 6: error: se revierte la pasada completa, se arma SYS_001 y se propaga el error al job
        SET @estadoTransaccion = XACT_STATE();
        IF @transaccionPropia = 1 AND @estadoTransaccion <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccion = 1
        BEGIN
            ROLLBACK TRANSACTION sp_recalculo_zona;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        THROW;
    END CATCH;
END;
GO
-- UTC-ZONA-001 (2026-12-06): el job diario del backend (RecalculoSesionesFuturasZonaScheduler) ejecuta
-- usp_recalcular_sesiones_futuras_zona. Sin DML directo sobre dbo.SesionHorarioLocal: solo escribe el SP.
-- La vista uv_sesion_horario_local es interna (DENY SELECT en zz_rol_asistencias_runtime_skills_bd_vistas_internas.sql).
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_recalcular_sesiones_futuras_zona', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_recalcular_sesiones_futuras_zona] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.SesionHorarioLocal', N'U') IS NOT NULL
    DENY INSERT, UPDATE, DELETE ON [dbo].[SesionHorarioLocal] TO [rol_asistencias_runtime];
GO
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NOT NULL AND OBJECT_ID(N'dbo.uv_sesion_horario_local', N'V') IS NOT NULL
    DENY SELECT ON [dbo].[uv_sesion_horario_local] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 107 UP: completada';
GO
