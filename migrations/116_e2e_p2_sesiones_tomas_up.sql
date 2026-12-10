-- ============================================================================
-- MIGRACION UP 116: sesiones y tomas del paquete P2 (V2B-112, V2B-133 a V2B-135, V2B-187, V2B-093, ola 4 F-05 a F-07, N3)
--   V2B-112: una toma recien abierta no se cierra para abrir otra (TOM_013, TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS).
--   V2B-134/135/133/093, F-05/06/07: ajustar una sesion cancelada, en curso o con tomas se rechaza (SES_038, SES_034); el horario nuevo y la sesion nueva
--   deben caer en el periodo del grupo, fuera de festivos, con la duracion minima y dentro de la ventana de las franjas (usp_validar_sesion_calendario_interno).
--   V2B-187: el ajuste v2 conserva UTC_GENERADOR y UTC_OWNER. N3: el cruce SES_017 no cuenta las sesiones canceladas.
--   Toca la operacion sobre dbo.Sesion (SP). El bloque de datos es copia literal de schema/seed/92_e2e_p2_sesiones_reclamos.sql. Idempotente. Down: 116_e2e_p2_sesiones_tomas_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 116 UP: sesiones y tomas del paquete P2 (V2B-112, V2B-133 a V2B-135, V2B-187, V2B-093, ola 4 F-05 a F-07, N3)';
GO
-- >>> schema/seed/92_e2e_p2_sesiones_reclamos.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E paquete P2 (2026-12-10; migracion 116): parametros y mensajes de las reglas de sesiones, tomas y reclamos.
--   TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS (V2B-112): una toma recien abierta no se cierra para abrir otra antes de estos segundos
--     (el doble clic en "Nueva toma" abria dos tomas y la primera quedaba cerrada con faltas falsas).
--   Mensajes TOM_013 (toma recien abierta), SES_034 (sesion en curso o con tomas no se ajusta), SES_035 (fuera del periodo del grupo),
--   SES_036 (dia festivo), SES_037 (duracion minima), SES_038 (sesion cancelada no se ajusta), REV_030 (con tomas el reclamo exige la toma),
--   REV_031 (reclamo sobre sesion cancelada) y REV_032 (reclamo sobre sesion que no inicio).
-- Idempotente (MERGE por clave natural; los parametros no pisan `valor` si el administrador ya lo cambio).
-- Mismo contenido que migrations/116_e2e_p2_sesiones_tomas_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('TOMA_ASISTENCIA', 'SEGUNDOS_MINIMOS_ENTRE_TOMAS',        N'5',           'INT',    N'5')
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
    ('TOM_013', 'BUSINESS_ERROR', 'BAJO',  N'Acabas de abrir una toma. Espera unos segundos antes de abrir otra.'),
    ('SES_034', 'BUSINESS_ERROR', 'MEDIO', N'No se puede ajustar una sesión que está en curso o que ya tiene tomas de asistencia.'),
    ('SES_035', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe quedar dentro de las fechas del período académico del grupo ({}).'),
    ('SES_036', 'BUSINESS_ERROR', 'MEDIO', N'El {} es un día festivo ({}); no se programan clases ese día.'),
    ('SES_037', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe durar al menos {} minutos.'),
    ('SES_038', 'BUSINESS_ERROR', 'MEDIO', N'La sesión está cancelada; no se puede ajustar su horario.'),
    ('REV_030', 'BUSINESS_ERROR', 'MEDIO', N'Esta sesión tiene tomas de asistencia: indica la toma a la que corresponde tu reclamo.'),
    ('REV_031', 'BUSINESS_ERROR', 'MEDIO', N'La sesión fue cancelada; no admite reclamos de asistencia.'),
    ('REV_032', 'BUSINESS_ERROR', 'MEDIO', N'La sesión aún no ha iniciado; solo puedes reclamar una inasistencia ya registrada.')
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
    ('TOM_013', 'BUSINESS_ERROR', 'BAJO',  N'Regla: la toma abierta [{}] de la sesion [{}] se abrio hace menos de {} s (TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS); sin escrituras.'),
    ('SES_034', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-135: la sesion [{}] esta en curso o ya tiene tomas o asistencia (ufn_sesion_tiene_asistencia); no se cambia su horario; sin escrituras.'),
    ('SES_035', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-133/V2B-093: el periodo del grupo cubre [{}]; la fecha local de la sesion es [{}] y cae fuera del periodo [{}]; sin escrituras.'),
    ('SES_036', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E ola 4 F-05: la fecha local [{}] es el dia festivo activo [{}]; sin escrituras.'),
    ('SES_037', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E ola 4 F-07: HORARIO/DURACION_MINIMA_MINUTOS exige {} min y la sesion dura {} min; sin escrituras.'),
    ('SES_038', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-134: la sesion [{}] esta cancelada (SesionCancelacion existe); no se ajusta su horario; sin escrituras.'),
    ('REV_030', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-158: la sesion [{}] tiene {} toma(s) y el reclamo llego sin toma; sin escrituras.'),
    ('REV_031', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-157: la sesion [{}] esta cancelada (SesionCancelacion existe); no admite reclamos; sin escrituras.'),
    ('REV_032', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-157: la sesion [{}] no ha iniciado (inicio posterior a SYSUTCDATETIME()); no admite reclamos; sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
-- >>> schema/functions/ufn_sesion_esta_en_curso.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E P2 V2B-135 (2026-12-10; migracion 116): 1 si la sesion esta en curso (inicio <= ahora < fin), 0 si aun no empieza o ya termino, NULL si no se
-- puede decidir. Misma convencion de procedencia que ufn_sesion_inicio_ya_paso: con procedencia confirmada los DATETIME2 son instantes UTC y se
-- comparan con SYSUTCDATETIME(); con procedencia NULL (v1) son hora local de TIEMPO/ZONA_HORARIA_SQLSERVER. Fail-closed: zona ausente o
-- desconocida (solo necesaria para v1), inicio o fin NULL devuelven NULL. Sin acceso a tablas de negocio.
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_esta_en_curso]
(
    @fechaHoraInicio     DATETIME2,
    @fechaHoraFin        DATETIME2,
    @procedenciaTemporal NVARCHAR(24)
)
RETURNS BIT
AS
BEGIN
    DECLARE @zonaHoraria SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @ahora       DATETIME2 = SYSUTCDATETIME();

    IF @fechaHoraInicio IS NULL OR @fechaHoraFin IS NULL
        RETURN NULL;

    IF @procedenciaTemporal IS NOT NULL
        RETURN CASE WHEN @fechaHoraInicio <= @ahora AND @ahora < @fechaHoraFin THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END;

    IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        RETURN NULL;

    SET @ahora = CAST(@ahora AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2);
    RETURN CASE WHEN @fechaHoraInicio <= @ahora AND @ahora < @fechaHoraFin THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END;
END;
GO
-- >>> schema/stored-procedures/usp_validar_sesion_calendario_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_sesion_calendario_interno (E2E P2, 2026-12-10; migracion 116; V2B-093, V2B-133, ola 4 F-05, F-06, F-07)
--
-- Interno (DENY EXECUTE al runtime). Reglas de calendario de la sesion que el docente crea o reprograma a mano. La fecha y las horas se evaluan
-- en la zona institucional (TIEMPO/ZONA_HORARIA_SQLSERVER); con procedencia NULL (v1) los valores ya son hora local. Orden; el primer rechazo gana:
--   1. periodo: la fecha local de inicio esta entre fechaInicio y fechaFin del periodo del grupo                         -> SES_035
--   2. festivo: la fecha local no es un DiaFestivo activo (las clases del festivo las cancela el sistema)                  -> SES_036
--   3. duracion minima: HORARIO/DURACION_MINIMA_MINUTOS, la misma de las franjas del grupo                               -> SES_037
--   4. ventana: la sesion cabe en HORARIO/VENTANA_INICIO..VENTANA_FIN, como las franjas del grupo                         -> HOR_008
-- Parametro de zona, de duracion o de ventana ausente o invalido: GEN_001 (falla cerrado). Sin instantes (o fin <= inicio) no hay nada que
-- comparar: los obligatorios y el orden los valida usp_validar_sesion_operacion_interno. No abre ni modifica transacciones ni escribe. Lo llaman
-- usp_crear_sesion_interno (siempre) y usp_actualizar_sesion_interno (solo cuando cambia el horario guardado). Las sesiones que genera el sistema
-- (precarga y generador de sesiones) no pasan por aqui.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_sesion_calendario_interno]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @fechaHoraInicio         DATETIME2,
    @fechaHoraFin            DATETIME2,
    @procedenciaTemporal     NVARCHAR(24),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @zonaHoraria          SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @duracionMinima       INT = dbo.ufn_obtener_parametro_int(NULL, 'HORARIO', 'DURACION_MINIMA_MINUTOS');
    DECLARE @ventanaInicio        TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_INICIO') AS TIME(0));
    DECLARE @ventanaFin           TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_FIN') AS TIME(0));
    DECLARE @inicioLocal          DATETIME2;
    DECLARE @finLocal             DATETIME2;
    DECLARE @fechaLocal           DATE;
    DECLARE @minutos              INT;
    DECLARE @idPeriodo            UNIQUEIDENTIFIER;
    DECLARE @nombrePeriodo        NVARCHAR(500);
    DECLARE @inicioPeriodo        DATE;
    DECLARE @finPeriodo           DATE;
    DECLARE @nombreFestivo        NVARCHAR(200);
    DECLARE @textoFecha           NVARCHAR(10);
    DECLARE @codigoRechazo        VARCHAR(20) = NULL;
    DECLARE @p1                   NVARCHAR(500);
    DECLARE @p2                   NVARCHAR(500);
    DECLARE @p3                   NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;

    -- PASO 0: salidas en exito
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado         = 1;

    BEGIN TRY
        IF @fechaHoraInicio IS NULL OR @fechaHoraFin IS NULL OR @fechaHoraFin <= @fechaHoraInicio
        BEGIN
            RETURN;
        END

        -- PASO 1: zona, duracion minima y ventana configuradas (falla cerrado)
        IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'TIEMPO/ZONA_HORARIA_SQLSERVER';
        END
        ELSE IF @duracionMinima IS NULL OR @duracionMinima <= 0
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'HORARIO/DURACION_MINIMA_MINUTOS';
        END
        ELSE IF @ventanaInicio IS NULL OR @ventanaFin IS NULL OR @ventanaFin <= @ventanaInicio
        BEGIN
            SELECT @codigoRechazo = 'GEN_001', @p1 = N'HORARIO/VENTANA_INICIO..VENTANA_FIN';
        END

        -- PASO 2: horas locales de la institucion
        IF @codigoRechazo IS NULL
        BEGIN
            SET @inicioLocal = CASE WHEN @procedenciaTemporal IS NULL THEN @fechaHoraInicio ELSE CAST(@fechaHoraInicio AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2) END;
            SET @finLocal = CASE WHEN @procedenciaTemporal IS NULL THEN @fechaHoraFin ELSE CAST(@fechaHoraFin AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2) END;
            SET @fechaLocal = CAST(@inicioLocal AS DATE);
            SET @minutos = CAST(DATEDIFF_BIG(MINUTE, @fechaHoraInicio, @fechaHoraFin) AS INT);
            SET @textoFecha = CONVERT(NVARCHAR(10), @fechaLocal, 23);
        END

        -- PASO 3: periodo del grupo (SES_035)
        IF @codigoRechazo IS NULL
        BEGIN
            SELECT TOP 1 @idPeriodo = pa.id, @nombrePeriodo = pa.nombre, @inicioPeriodo = pa.fechaInicio, @finPeriodo = pa.fechaFin
            FROM dbo.uv_grupo_registro g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            WHERE g.id = @idGrupo;

            IF @idPeriodo IS NOT NULL AND (@fechaLocal < @inicioPeriodo OR @fechaLocal > @finPeriodo)
            BEGIN
                SET @codigoRechazo = 'SES_035';
                SET @p1 = CONCAT(CONVERT(NVARCHAR(10), @inicioPeriodo, 23), N' a ', CONVERT(NVARCHAR(10), @finPeriodo, 23));
                SET @p2 = @textoFecha;
                SET @p3 = @nombrePeriodo;
            END
        END

        -- PASO 4: festivo (SES_036)
        IF @codigoRechazo IS NULL
        BEGIN
            SELECT TOP 1 @nombreFestivo = df.nombre
            FROM dbo.uv_dia_festivo df
            WHERE df.fecha = @fechaLocal AND df.estaActivo = 1
            ORDER BY df.id;

            IF @nombreFestivo IS NOT NULL
            BEGIN
                SET @codigoRechazo = 'SES_036';
                SET @p1 = @textoFecha;
                SET @p2 = @nombreFestivo;
            END
        END

        -- PASO 5: duracion minima (SES_037; p1 = minimo, p2 = duracion pedida)
        IF @codigoRechazo IS NULL AND @minutos < @duracionMinima
        BEGIN
            SET @codigoRechazo = 'SES_037';
            SET @p1 = CONVERT(NVARCHAR(20), @duracionMinima);
            SET @p2 = CONVERT(NVARCHAR(20), @minutos);
        END

        -- PASO 6: ventana horaria permitida (HOR_008; p1 = franja pedida, p2 = ventana)
        IF @codigoRechazo IS NULL AND (CAST(@inicioLocal AS TIME(0)) < @ventanaInicio OR CAST(@finLocal AS TIME(0)) > @ventanaFin)
        BEGIN
            SET @codigoRechazo = 'HOR_008';
            SET @p1 = CONCAT(LEFT(CONVERT(NVARCHAR(8), CAST(@inicioLocal AS TIME(0)), 108), 5), N'-', LEFT(CONVERT(NVARCHAR(8), CAST(@finLocal AS TIME(0)), 108), 5));
            SET @p2 = CONCAT(LEFT(CONVERT(NVARCHAR(8), @ventanaInicio, 108), 5), N'-', LEFT(CONVERT(NVARCHAR(8), @ventanaFin, 108), 5));
        END

        -- PASO 7: rechazo con el mensaje del catalogo (usuario y tecnico con los mismos parametros)
        IF @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
    END TRY
    BEGIN CATCH
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_validar_solape_sesion_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_solape_sesion_interno (CULM-001 A.2-10; F-DOC-017; CONTRACT §8.2.3 A2-DB-2)
--
-- Interno (DENY EXECUTE al runtime). Rechaza con SES_017 una sesion [@fechaHoraInicio, @fechaHoraFin) que se cruce con
-- otra sesion (s.fechaHoraInicio < @fechaHoraFin AND s.fechaHoraFin > @fechaHoraInicio; los bordes iguales NO solapan)
-- del MISMO grupo o de OTRO grupo del mismo docente (Grupo.docente del grupo), excluida @idSesionExcluir (la propia
-- sesion al actualizar). Lee con UPDLOCK, HOLDLOCK las sesiones de los grupos del docente para serializar creaciones
-- concurrentes: lo llaman usp_crear_sesion_interno y usp_actualizar_sesion_interno DENTRO de su transaccion, antes de
-- escribir. No escribe. E2E P2 N3 (2026-12-10, migracion 116): no cuenta las sesiones canceladas (SesionCancelacion): una clase cancelada ya no ocupa la franja.
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): PASO 0, IF con BEGIN/END y grupo por uv_grupo_registro (antes, la tabla). La lectura con
-- UPDLOCK, HOLDLOCK de dbo.Sesion sigue en la tabla. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_solape_sesion_interno]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idSesionExcluir         UNIQUEIDENTIFIER = NULL,
    @fechaHoraInicio         DATETIME2,
    @fechaHoraFin            DATETIME2,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDocente            UNIQUEIDENTIFIER;
    DECLARE @idSesionConflicto    UNIQUEIDENTIFIER;
BEGIN
    SET NOCOUNT ON;

    -- PASO 0: inicializacion de las salidas desde el catalogo
    SELECT @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
           @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
           @estadoResultado = 1;

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: sesion del mismo grupo o de otro grupo del mismo docente que se cruce (bordes iguales no solapan)
        IF @estadoResultado = 1 AND @fechaHoraInicio IS NOT NULL AND @fechaHoraFin IS NOT NULL
        BEGIN
            SELECT @idDocente = g.idDocente FROM dbo.uv_grupo_registro g WHERE g.id = @idGrupo;

            SELECT TOP 1 @idSesionConflicto = s.id
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_grupo_registro g ON g.id = s.grupo
            WHERE (s.grupo = @idGrupo OR (@idDocente IS NOT NULL AND g.idDocente = @idDocente))
              AND s.fechaHoraInicio < @fechaHoraFin
              AND s.fechaHoraFin > @fechaHoraInicio
              AND (@idSesionExcluir IS NULL OR s.id <> @idSesionExcluir)
              AND NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = s.id)
            ORDER BY s.fechaHoraInicio, s.id;

            IF @idSesionConflicto IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_017',
                    @p_param1 = @idSesionConflicto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 3: transaccion condenada: relanza; si no, SYS_001. Sin transaccion propia: la revierte el llamador
        IF XACT_STATE() = -1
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
-- >>> schema/stored-procedures/usp_crear_sesion_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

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
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del CATCH a la cabecera, PASO n, IF con BEGIN/END, IIF en lugar de COALESCE sobre variables y grupo, periodo y
-- zona horaria por vistas uv_* (antes, las tablas); el correlativo con UPDLOCK y los INSERT siguen en las tablas.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
-- E2E P2 (2026-12-10, migracion 116; toca dbo.Sesion): PASO 2.7b rechaza una sesion fuera del periodo del grupo (SES_035), en un festivo (SES_036), con menos de la duracion
-- minima de una franja (SES_037) o fuera de la ventana horaria de las franjas (HOR_008) con usp_validar_sesion_calendario_interno, sin escribir.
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
    DECLARE @estadoTransaccionCatch INT;
    DECLARE @zona              NVARCHAR(100);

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

        -- PASO 2.7b (E2E P2: V2B-093, F-05, F-06, F-07): periodo del grupo, festivo, duracion minima y ventana horaria (SES_035, SES_036, SES_037, HOR_008)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_calendario_interno
                @idGrupo = @idGrupoDefecto,
                @fechaHoraInicio = @fechaHoraInicio,
                @fechaHoraFin = @fechaHoraFin,
                @procedenciaTemporal = @procedenciaTemporal,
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

        -- PASO 3.1: correlativo bajo bloqueo (COALESCE sobre agregacion, permitido), semana del periodo e insercion
        IF @estadoResultado = 1
        BEGIN
            SELECT @numeroSiguiente = COALESCE(MAX(numero), 0) + 1
            FROM [dbo].[Sesion] WITH (UPDLOCK, HOLDLOCK)
            WHERE grupo = @idGrupoDefecto;

            -- BD-5: numeroSemana = semana del PERIODO (bloques de 7 dias desde fechaInicio, como el generador: SES-GEN-01 B2b) segun la fecha
            -- LOCAL institucional del inicio de la sesion; antes se escribia el numero de orden de la sesion (una extraordinaria del 5-dic
            -- salia en la semana 11 en vez de la 18). Minimo 1 (una fecha anterior al inicio del periodo cae en la semana 1).
            -- Zona horaria institucional del catalogo (por defecto, SA Pacific Standard Time)
            SELECT TOP 1 @zona = valor FROM dbo.uv_parametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1;
            SET @zona = IIF(@zona IS NULL, 'SA Pacific Standard Time', @zona);

            SELECT @numeroSemana = IIF(DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) < 0, 1, DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) / 7 + 1)
            FROM dbo.uv_grupo_registro g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            CROSS APPLY (SELECT fechaLocal = CAST(CAST(@fechaHoraInicio AS DATETIME2) AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE)) f
            WHERE g.id = @idGrupoDefecto;
            SET @numeroSemana = IIF(@numeroSemana IS NULL, @numeroSiguiente, @numeroSemana);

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

        -- PASO 4: cierre de la transaccion propia (el rechazo por solape no escribe)
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                COMMIT TRANSACTION;
            END
            ELSE IF XACT_STATE() <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END

        -- PASO 5: mensaje de exito (SES_022)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SES_022', @p_param1 = @idNuevoSesion, @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: captura centralizada de excepciones y reversión respetando ownership transaccional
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
-- >>> schema/stored-procedures/usp_actualizar_sesion_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-D06-POST-FREEZE: nucleo unico de actualizacion de sesion compartido por
--   * usp_actualizar_sesion    (v1, firma congelada DB-GP-001C) -> @procedenciaTemporal = NULL
--   * usp_actualizar_sesion_v2 (v2, instantes UTC confirmados)   -> @procedenciaTemporal = 'UTC_V2'
-- PUT completo de horas: horas y marca se escriben en el MISMO UPDATE. Una actualizacion v1 de una
-- sesion confirmada la vuelve INDETERMINADA aunque el valor temporal sea identico, porque v1 no
-- declara zona. Solo NULL o UTC_V2 se aceptan por esta via.
-- CULM-001 A.2-10 (F-DOC-017): si cambian fechaHoraInicio o fechaHoraFin respecto de la fila guardada (N6), la sesion no
-- puede cruzarse con otra del grupo o de otro grupo del mismo docente (SES_017, excluida ella misma); un cambio de solo
-- nombre no se valida, asi una sesion con un solape heredado puede seguir renombrandose. Transaccion propia o savepoint.
-- E2E P2 (2026-12-10, migracion 116; toca dbo.Sesion): una sesion cancelada no se ajusta (SES_038, V2B-134); una en curso o con tomas o asistencia no cambia de
-- horario (SES_034, V2B-135; el cambio de solo nombre se permite); el horario nuevo pasa usp_validar_sesion_calendario_interno (periodo, festivo, duracion minima y
-- ventana: SES_035, SES_036, SES_037, HOR_008; V2B-133, F-05, F-06, F-07); un ajuste v2 conserva UTC_GENERADOR y UTC_OWNER en lugar de pasarlas a UTC_V2 (V2B-187).
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO n, IF con BEGIN/END y lectura sin bloqueo de la sesion por uv_sesion_registro; el UPDLOCK y el UPDATE siguen en la tabla.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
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
    DECLARE @procedenciaActual  NVARCHAR(24);
    DECLARE @procedenciaNueva   NVARCHAR(24);
    DECLARE @p1                 NVARCHAR(500);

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
                @idGrupoSesion = s.idGrupo
            FROM dbo.uv_sesion_registro s
            WHERE s.id = @idSesionDefecto;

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

            SELECT @inicioActual = s.fechaHoraInicio, @finActual = s.fechaHoraFin, @procedenciaActual = s.procedenciaTemporal
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            -- PASO 5.1 (V2B-134): una sesion cancelada no se ajusta (SES_038), ni siquiera para renombrarla
            IF EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesionDefecto)
            BEGIN
                SET @p1 = CONVERT(NVARCHAR(36), @idSesionDefecto);
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_038', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- PASO 5.2 (V2B-135): una sesion en curso o con tomas o asistencia no cambia de horario (SES_034). Un cambio de solo nombre si se permite.
            IF @estadoResultado = 1
               AND (@inicioActual <> @fechaHoraInicio OR @finActual <> @fechaHoraFin)
               AND (dbo.ufn_sesion_tiene_asistencia(@idSesionDefecto) = 1
                    OR dbo.ufn_sesion_esta_en_curso(@inicioActual, @finActual, @procedenciaActual) = 1)
            BEGIN
                SET @p1 = CONVERT(NVARCHAR(36), @idSesionDefecto);
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_034', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            IF @estadoResultado = 1
               AND (@inicioActual IS NULL OR @finActual IS NULL OR @inicioActual <> @fechaHoraInicio OR @finActual <> @fechaHoraFin)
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

                -- E2E P2 (V2B-133, F-05, F-06, F-07): periodo del grupo, festivo, duracion minima y ventana horaria
                IF @estadoResultado = 1
                BEGIN
                    EXEC dbo.usp_validar_sesion_calendario_interno
                        @idGrupo = @idGrupoSesion,
                        @fechaHoraInicio = @fechaHoraInicio,
                        @fechaHoraFin = @fechaHoraFin,
                        @procedenciaTemporal = @procedenciaTemporal,
                        @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;
                END

                IF @estadoResultado = 1
                BEGIN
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
        END

        -- PASO 6: escritura de la sesion
        IF @estadoResultado = 1
        BEGIN
            -- V2B-187: una sesion generada por el sistema (UTC_GENERADOR) o clasificada por el propietario (UTC_OWNER) ya guarda instantes UTC;
            -- un ajuste v2 (instantes UTC) conserva esa procedencia. Con otra, o con v1, se reafirma la que declara el llamador.
            SET @procedenciaNueva = CASE WHEN @procedenciaTemporal = N'UTC_V2' AND @procedenciaActual IN (N'UTC_GENERADOR', N'UTC_OWNER')
                                         THEN @procedenciaActual ELSE @procedenciaTemporal END;
            -- Horas y procedencia en la MISMA sentencia (UTC-D06).
            UPDATE dbo.Sesion
            SET nombre = CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE nombre END,
                fechaHoraInicio = @fechaHoraInicio,
                fechaHoraFin = @fechaHoraFin,
                procedenciaTemporal = @procedenciaNueva
            WHERE id = @idSesionDefecto;
        END

        -- PASO 7: cierre de la transaccion propia (el rechazo por solape o por SES_028 no escribe)
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                COMMIT TRANSACTION;
            END
            ELSE IF XACT_STATE() <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END

        -- PASO 8: mensaje de exito
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_004', @p_param1 = 'Sesion', @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

    END TRY
    BEGIN CATCH
        -- PASO 9: deshacer lo propio, relanzar si la transaccion externa quedo condenada y si no SYS_001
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
-- >>> schema/stored-procedures/usp_abrir_toma_asistencia.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_abrir_toma_asistencia (CULM-001 B.2, HU175; CONTRACT §2.8.2, DEC-013, DEC-014, [SUPUESTO-B-07])
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con tupla canonica + idToma, numero, codigoModo, usaCodigoQr,
-- fechaAperturaUtc, ventanaCierreUtc, totalTomasSesion, horasToma, idTomaCerradaAnterior, numeroTomaCerradaAnterior,
-- totalAusentesMarcadosAnterior (NULL si estadoResultado = 0; las tres ultimas tambien NULL si no habia toma abierta).
--
-- El docente titular abre una toma MANUAL o QR en una sesion dentro de la ventana [inicio - ASISTENCIA/TOLERANCIA_MINUTOS,
-- fin + ASISTENCIA/MARGEN_RETARDO_MINUTOS). Como maximo TOMA_ASISTENCIA/MAXIMO_TOMAS_POR_SESION (TOM_004, sin cerrar nada). ATA D9: si la
-- sesion tiene una toma abierta, esta se cierra con usp_cerrar_toma_interno (@marcarAusentes NULL => segun el modo) en la misma
-- transaccion y se abre la siguiente (TOM_003 ya no se emite; se conserva en el catalogo). Orden: titularidad, modo, ventana, TOM_004,
-- cierre de la anterior, insercion. El modo se resuelve contra ModoTomaAsistencia.codigo (TOM_002); el estado ABIERTA por la bandera
-- estaAbierta = 1. Bloqueos: Sesion (ventana) -> TomaAsistencia -> TokenAsistenciaToma. Las ramas de rechazo no escriben y
-- solo confirman la transaccion propia (compatible con INSERT ... EXEC). Exito TOM_008.
-- ============================================================================
-- E2E P2 V2B-112 (2026-12-10, migracion 116; toca la operacion sobre dbo.Sesion/TomaAsistencia): si la toma abierta se abrio hace menos de
-- TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS segundos, la apertura se rechaza con TOM_013 sin cerrarla (el doble clic abria dos tomas y la
-- primera quedaba cerrada en el mismo segundo con todos los estudiantes en falta). Con 0 o sin parametro no hay minimo.
-- SKILLS-BD lote 12 (2026-11-26): PASO n, IF con BEGIN/END y lecturas sin bloqueo por vistas uv_* (antes, las tablas).
-- Las lecturas con UPDLOCK/HOLDLOCK y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_abrir_toma_asistencia]
(
    @idSesion          UNIQUEIDENTIFIER,
    @codigoModo        NVARCHAR(20),
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeDescartado       NVARCHAR(4000);
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @toleranciaMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @maximoTomas       INT = dbo.ufn_obtener_parametro_int(NULL, 'TOMA_ASISTENCIA', 'MAXIMO_TOMAS_POR_SESION');
    DECLARE @segundosMinimos   INT = dbo.ufn_obtener_parametro_int(NULL, 'TOMA_ASISTENCIA', 'SEGUNDOS_MINIMOS_ENTRE_TOMAS');
    DECLARE @fechaAperturaAnterior DATETIME2(0);
    DECLARE @codigoModoLimpio  NVARCHAR(20) = UPPER(TRIM(@codigoModo));
    DECLARE @idModo            UNIQUEIDENTIFIER;
    DECLARE @codigoModoResuelto NVARCHAR(20);
    DECLARE @usaCodigoQr       BIT;
    DECLARE @idEstadoAbierta   UNIQUEIDENTIFIER;
    DECLARE @idDocente         UNIQUEIDENTIFIER;
    DECLARE @idTomaAbierta     UNIQUEIDENTIFIER;
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @numeroAnterior    SMALLINT;
    DECLARE @marcadosAnterior  INT;
    DECLARE @fechaCierreAnterior DATETIME2(0);
    DECLARE @totalTomas        INT;
    DECLARE @numero            SMALLINT;
    DECLARE @idToma            UNIQUEIDENTIFIER;
    DECLARE @fechaApertura     DATETIME2(0);
    DECLARE @ventanaCierre     DATETIME2(0);
    DECLARE @horasToma         DECIMAL(12,6);
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500), @p3 NVARCHAR(500);
    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete de usp_cerrar_toma_interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: correlacion y ejecutor obligatorio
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

        -- PASO 2: RBAC (DOCENTE), sesion existente y titularidad
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'DO', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_exista_por_id_interno
                @idSesion = @idSesionDefecto, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @idEntidadPadre = @idSesionDefecto, @tipoEntidadPadre = 'SESION',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: modo de la toma (TOM_002) y estado ABIERTA por bandera
        IF @estadoResultado = 1
        BEGIN
            SELECT @idModo = m.id, @codigoModoResuelto = m.codigo, @usaCodigoQr = m.usaCodigoQr
            FROM dbo.uv_modo_toma_asistencia m
            WHERE m.codigo = @codigoModoLimpio;
            SELECT @idEstadoAbierta = e.id FROM dbo.uv_estado_toma_asistencia e WHERE e.estaAbierta = 1;
            SELECT @idDocente = d.id FROM dbo.uv_docente_identidad d WHERE d.idUsuario = @idUsuarioEjecutorDefecto;

            IF @idModo IS NULL
            BEGIN
                SET @p1 = IIF(@codigoModo IS NULL, N'NULL', @codigoModo);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_002', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @idEstadoAbierta IS NULL OR @maximoTomas IS NULL
            BEGIN
                THROW 52510, 'DBCODE=CAT_001|CULM001_B2_CATALOGO_INCONSISTENTE: falta EstadoTomaAsistencia(estaAbierta = 1) o TOMA_ASISTENCIA/MAXIMO_TOMAS_POR_SESION.', 1;
            END
        END

        -- PASO 4: escritura atomica bajo el bloqueo de la sesion
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_abrir_toma;
                SET @savepointCreado = 1;
            END

            -- Ventana con tolerancia y margen (bloquea Sesion; SES_007/008/009/010)
            EXEC dbo.usp_validar_sesion_ventana_registro_interno
                @idSesion = @idSesionDefecto, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos;

            IF @estadoResultado = 1
            BEGIN
                SELECT @totalTomas = COUNT(1), @numero = ISNULL(MAX(t.numero), 0) + 1, -- ISNULL sobre agregacion (permitido): MAX
                       @idTomaAbierta = CAST(MAX(IIF(t.fechaCierreUtc IS NULL, CAST(t.id AS NVARCHAR(36)), NULL)) AS UNIQUEIDENTIFIER)
                FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK)
                WHERE t.sesion = @idSesionDefecto;

                IF @totalTomas >= @maximoTomas
                BEGIN
                    SET @p1 = CONVERT(NVARCHAR(20), @maximoTomas);
                    SET @p2 = CONVERT(NVARCHAR(36), @idSesionDefecto);
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_004', @p_param1 = @p1,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeDescartado OUTPUT;
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_004', @p_param1 = @p2,
                        @mensajeUsuarioResultado = @mensajeDescartado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
                ELSE
                BEGIN
                    IF @idTomaAbierta IS NOT NULL
                    BEGIN
                        SELECT @numeroAnterior = t.numero, @idGrupo = s.idGrupo, @fechaAperturaAnterior = t.fechaAperturaUtc
                        FROM dbo.uv_toma_asistencia_registro t INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
                        WHERE t.id = @idTomaAbierta;

                        -- PASO 4.1 (V2B-112): una toma recien abierta no se cierra para abrir otra (TOM_013)
                        IF @segundosMinimos IS NOT NULL AND @segundosMinimos > 0
                           AND DATEDIFF_BIG(SECOND, @fechaAperturaAnterior, SYSUTCDATETIME()) < @segundosMinimos
                        BEGIN
                            SET @p1 = CONVERT(NVARCHAR(36), @idTomaAbierta);
                            SET @p2 = CONVERT(NVARCHAR(36), @idSesionDefecto);
                            SET @p3 = CONVERT(NVARCHAR(20), @segundosMinimos);
                            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_013', @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                            SET @estadoResultado = 0;
                        END
                        ELSE
                        BEGIN
                            EXEC dbo.usp_cerrar_toma_interno
                                @idToma = @idTomaAbierta, @idSesion = @idSesionDefecto, @idGrupo = @idGrupo, @marcarAusentes = NULL,
                                @idCorrelacion = @idCorrelacionDefecto, @totalAusentesMarcados = @marcadosAnterior OUTPUT,
                                @fechaCierreUtc = @fechaCierreAnterior OUTPUT,
                                @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT,
                                @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                                @estadoResultado = @estadoInterno OUTPUT;
                            IF @estadoInterno = 0
                            BEGIN
                                SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                                THROW 52522, @mensajeErrorInterno, 1;
                            END
                        END
                    END

                    IF @estadoResultado = 1
                    BEGIN
                    SET @idToma = NEWID();
                    SET @fechaApertura = SYSUTCDATETIME();
                    INSERT INTO dbo.TomaAsistencia (id, sesion, numero, modo, estado, esImplicita, docenteApertura, fechaAperturaUtc,
                                                    fechaCierreUtc, totalAusentesMarcados, idCorrelacionApertura, idCorrelacionCierre)
                    VALUES (@idToma, @idSesionDefecto, @numero, @idModo, @idEstadoAbierta, 0, @idDocente, @fechaApertura, NULL, 0,
                            @idCorrelacionDefecto, NULL);

                    SELECT @ventanaCierre = CAST(DATEADD(MINUTE, IIF(@margenMinutos IS NULL OR @margenMinutos < 0, 0, @margenMinutos), s.fechaHoraFin) AS DATETIME2(0))
                    FROM dbo.uv_sesion_registro s WHERE s.id = @idSesionDefecto;
                    SET @totalTomas = @totalTomas + 1;
                    SET @horasToma = dbo.ufn_horas_toma(@idSesionDefecto);

                    SET @p1 = CONVERT(NVARCHAR(20), @numero);
                    SET @p2 = CONVERT(NVARCHAR(36), @idToma);
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_008', @p_param1 = @p1,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeDescartado OUTPUT;
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_008', @p_param1 = @p2, @p_param2 = @codigoModoResuelto,
                        @mensajeUsuarioResultado = @mensajeDescartado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    END
                END
            END

            -- Las ramas de rechazo no escriben: solo se confirma la transaccion propia (libera el bloqueo)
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
                SET @transaccionPropia = 0;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 5: error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_abrir_toma;
        END

        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idToma                  = IIF(@estadoResultado = 1, @idToma, NULL),
        numero                  = IIF(@estadoResultado = 1, @numero, NULL),
        codigoModo              = IIF(@estadoResultado = 1, @codigoModoResuelto, NULL),
        usaCodigoQr             = IIF(@estadoResultado = 1, @usaCodigoQr, NULL),
        fechaAperturaUtc        = IIF(@estadoResultado = 1, @fechaApertura, NULL),
        ventanaCierreUtc        = IIF(@estadoResultado = 1, @ventanaCierre, NULL),
        totalTomasSesion        = IIF(@estadoResultado = 1, @totalTomas, NULL),
        horasToma               = IIF(@estadoResultado = 1, @horasToma, NULL),
        idTomaCerradaAnterior       = IIF(@estadoResultado = 1, @idTomaAbierta, NULL),
        numeroTomaCerradaAnterior   = IIF(@estadoResultado = 1, @numeroAnterior, NULL),
        totalAusentesMarcadosAnterior = IIF(@estadoResultado = 1, @marcadosAnterior, NULL);
END;
GO
PRINT 'MIGRACION 116 UP: completada';
GO
