-- ============================================================================
-- MIGRACION UP 97: codigo de sesion unico y estado de retiro por parametro (DEUDA-001 P1: TD-085, TD-CULM001-A-01)
--   * TD-085: el codigo de sesion de usp_generar_sesiones_grupo y usp_precargar_sesiones_grupo_interno deja de salir de NEWID() (6 hex,
--     colision posible con 2601/3915) y pasa a GEN-<numero>, unico por construccion dentro del grupo (el correlativo se calcula bajo
--     UPDLOCK, HOLDLOCK). Las sesiones ya creadas conservan su codigo.
--   * TD-CULM001-A-01: usp_retirar_estudiante_grupo resuelve el estado de la matricula retirada con el parametro MATRICULA/ESTADO_RETIRADA.
--   Los bloques de objetos son copia literal de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente. Down: 97_deuda001_p1_codigo_sesion_retiro_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 97 UP: codigo de sesion unico y estado de retiro por parametro (DEUDA-001 P1: TD-085, TD-CULM001-A-01)';
GO
-- >>> schema/stored-procedures/usp_generar_sesiones_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del bloque a la cabecera, PASO n, IF con BEGIN/END y lecturas sin bloqueo de grupo, periodo, zona,
-- horario, dia y sesiones existentes por vistas uv_* (antes, las tablas); el correlativo con UPDLOCK y el INSERT siguen en la tabla.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_generar_sesiones_grupo]
(
    @idGrupo           UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    -- 1. Estandarización e inicialización de variables locales utilizando catálogo de parámetros (Sin ISNULL)
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @idPeriodo            UNIQUEIDENTIFIER;
    DECLARE @fechaInicio          DATE;
    DECLARE @fechaFin             DATE;
    DECLARE @currentDate          DATE;
    DECLARE @sesionesCreadas      INT = 0;
    DECLARE @numeroSesion         INT = 1;
    DECLARE @maxNumeroSesion      INT;

    DECLARE @fechaHoraInicio      DATETIME2;
    DECLARE @fechaHoraFin         DATETIME2;
    DECLARE @fechaHoraInicioLocal DATETIME2;
    DECLARE @fechaHoraFinLocal    DATETIME2;
    DECLARE @zonaHorariaSqlServer SYSNAME;
    DECLARE @numSemana            INT;
    DECLARE @codigoVerif          NVARCHAR(50);
    DECLARE @nombreSesion         NVARCHAR(50);
    DECLARE @codigoDia            NVARCHAR(2);

    DECLARE @idHorario            UNIQUEIDENTIFIER;
    DECLARE @horaInicio           TIME;
    DECLARE @horaFin              TIME;
    DECLARE @hTotal               INT;
    DECLARE @hIterador            INT;
    DECLARE @fechaHoraLocalInexistente DATETIME2;

    -- Tablas temporales locales para resolver franjas horarias por día
    DECLARE @HorariosDelDia TABLE (
        idHorario  UNIQUEIDENTIFIER,
        horaInicio TIME,
        horaFin    TIME
    );

    DECLARE @HorariosOrdenados TABLE (
        secuencia  INT IDENTITY(1,1),
        horaInicio TIME,
        horaFin    TIME
    );

    -- Inicialización interna de variables de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    -- REC3 (auditoria BD 2026-10-28, aprobado por John 2026-10-29): cualquier error o cancelacion del cliente revierte la transaccion completa.
    SET XACT_ABORT ON;
    BEGIN TRY

        -- PASO 1: Validación de presencia del identificador de correlación obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: El ejecutor (Usuario.id) es obligatorio y nunca puede saltar seguridad.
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

        -- PASO 1.6: Validación del usuario ejecutor y perfil docente
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'DOCENTE',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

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

        -- PASO 2.1: Titularidad del docente ejecutor sobre el grupo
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

        -- PASO 3: Validación de existencia de franjas horarias asociadas al grupo
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_horarios_grupo_interno
                @idGrupo = @idGrupoDefecto, 
                @idCorrelacion = @idCorrelacionDefecto, 
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Validación de coherencia y vigencia de fechas del periodo académico
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_fechas_periodo_academico_interno
                @idGrupo = @idGrupoDefecto, 
                @idCorrelacion = @idCorrelacionDefecto, 
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4.5: Zona horaria institucional válida para convertir horario local a UTC.
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @zonaHorariaSqlServer = CONVERT(SYSNAME, valor)
            FROM dbo.uv_parametro
            WHERE grupo = 'TIEMPO'
              AND clave = 'ZONA_HORARIA_SQLSERVER'
              AND estaActivo = 1;

            IF @zonaHorariaSqlServer IS NULL
               OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHorariaSqlServer)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001',
                    @p_param1 = 'TIEMPO/ZONA_HORARIA_SQLSERVER',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4.6 (UTC-D06-POST-FREEZE): la marca UTC_GENERADOR solo se emite si cada hora local del
        -- horario existe en la zona institucional para la fecha concreta. Una hora local inexistente
        -- (salto DST, p. ej. Europe/Berlin 2026-03-29 02:30) es desplazada en silencio por AT TIME ZONE,
        -- por lo que se detecta comparando el reloj local resuelto con el pedido y se aborta la
        -- generacion completa ANTES de abrir la transaccion: cero filas escritas.
        -- Horas ambiguas (solape DST) se resuelven de forma determinista por AT TIME ZONE (primer offset).
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idPeriodo = g.idPeriodoAcademico FROM dbo.uv_grupo_registro g WHERE g.id = @idGrupoDefecto;
            SELECT TOP 1 @fechaInicio = pa.fechaInicio, @fechaFin = pa.fechaFin FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodo;

            WITH fechas AS (
                SELECT fecha = @fechaInicio
                UNION ALL
                SELECT DATEADD(DAY, 1, fecha) FROM fechas WHERE fecha < @fechaFin
            ),
            franjas AS (
                SELECT f.fecha, h.horaInicio, h.horaFin
                FROM fechas f
                INNER JOIN dbo.uv_horario_registro h ON h.idGrupo = @idGrupoDefecto
                INNER JOIN dbo.uv_dia d ON d.id = h.idDia
                WHERE d.codigo =
                    CASE LTRIM(RTRIM(LOWER(DATENAME(dw, f.fecha))))
                        WHEN 'monday' THEN 'LU' WHEN 'lunes' THEN 'LU'
                        WHEN 'tuesday' THEN 'MA' WHEN 'martes' THEN 'MA'
                        WHEN 'wednesday' THEN 'MI' WHEN 'miércoles' THEN 'MI' WHEN 'miercoles' THEN 'MI'
                        WHEN 'thursday' THEN 'JU' WHEN 'jueves' THEN 'JU'
                        WHEN 'friday' THEN 'VI' WHEN 'viernes' THEN 'VI'
                        WHEN 'saturday' THEN 'SA' WHEN 'sábado' THEN 'SA' WHEN 'sabado' THEN 'SA'
                        WHEN 'sunday' THEN 'DO' WHEN 'domingo' THEN 'DO'
                    END
            ),
            relojes AS (
                SELECT horaLocal = CAST(CONCAT(CONVERT(CHAR(10), fecha, 23), 'T', CONVERT(CHAR(8), horaInicio, 108)) AS DATETIME2) FROM franjas
                UNION ALL
                SELECT CAST(CONCAT(CONVERT(CHAR(10), fecha, 23), 'T', CONVERT(CHAR(8), horaFin, 108)) AS DATETIME2) FROM franjas
            )
            SELECT TOP 1 @fechaHoraLocalInexistente = horaLocal
            FROM relojes
            WHERE CAST(horaLocal AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2) <> horaLocal
            ORDER BY horaLocal
            OPTION (MAXRECURSION 0);

            IF @fechaHoraLocalInexistente IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_005',
                    @p_param1 = @zonaHorariaSqlServer,
                    @p_param2 = @fechaHoraLocalInexistente,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 5: Generación recurrente de sesiones de clase según el periodo académico y franjas horarias
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idPeriodo = g.idPeriodoAcademico FROM dbo.uv_grupo_registro g WHERE g.id = @idGrupoDefecto;
            SELECT TOP 1 @fechaInicio = pa.fechaInicio, @fechaFin = pa.fechaFin FROM dbo.uv_periodo_academico_fechas pa WHERE pa.id = @idPeriodo;

            SET @currentDate = @fechaInicio;
            SET @sesionesCreadas = 0;

            BEGIN TRANSACTION;

            -- Correlativo protegido dentro de la transacción para evitar carreras con usp_crear_sesion
            SELECT @maxNumeroSesion = MAX(numero)
            FROM dbo.Sesion WITH (UPDLOCK, HOLDLOCK)
            WHERE grupo = @idGrupoDefecto;

            IF @maxNumeroSesion IS NULL
            BEGIN
                SET @numeroSesion = 1;
            END
            ELSE
            BEGIN
                SET @numeroSesion = @maxNumeroSesion + 1;
            END

            WHILE @currentDate <= @fechaFin
            BEGIN
                -- Mapeo estandarizado del día de la semana (LU, MA, MI, JU, VI, SA, DO)
                SET @codigoDia = 
                    CASE LTRIM(RTRIM(LOWER(DATENAME(dw, @currentDate))))
                        WHEN 'monday' THEN 'LU' WHEN 'lunes' THEN 'LU'
                        WHEN 'tuesday' THEN 'MA' WHEN 'martes' THEN 'MA'
                        WHEN 'wednesday' THEN 'MI' WHEN 'miércoles' THEN 'MI' WHEN 'miercoles' THEN 'MI'
                        WHEN 'thursday' THEN 'JU' WHEN 'jueves' THEN 'JU'
                        WHEN 'friday' THEN 'VI' WHEN 'viernes' THEN 'VI'
                        WHEN 'saturday' THEN 'SA' WHEN 'sábado' THEN 'SA' WHEN 'sabado' THEN 'SA'
                        WHEN 'sunday' THEN 'DO' WHEN 'domingo' THEN 'DO'
                    END;

                DELETE FROM @HorariosDelDia;
                DELETE FROM @HorariosOrdenados;

                INSERT INTO @HorariosDelDia (idHorario, horaInicio, horaFin)
                SELECT h.id, h.horaInicio, h.horaFin
                FROM dbo.uv_horario_registro h
                INNER JOIN dbo.uv_dia d ON h.idDia = d.id
                WHERE h.idGrupo = @idGrupoDefecto AND d.codigo = @codigoDia;

                IF EXISTS (SELECT 1 FROM @HorariosDelDia)
                BEGIN
                    INSERT INTO @HorariosOrdenados (horaInicio, horaFin)
                    SELECT horaInicio, horaFin FROM @HorariosDelDia ORDER BY horaInicio;

                    SELECT @hTotal = COUNT(1) FROM @HorariosOrdenados;
                    SET @hIterador = 1;

                    WHILE @hIterador <= @hTotal
                    BEGIN
                        SELECT 
                            @horaInicio = horaInicio,
                            @horaFin = horaFin
                        FROM @HorariosOrdenados
                        WHERE secuencia = @hIterador;

                        SET @fechaHoraInicioLocal = CAST(CONCAT(CONVERT(CHAR(10), @currentDate, 23), 'T', CONVERT(CHAR(8), @horaInicio, 108)) AS DATETIME2);
                        SET @fechaHoraFinLocal = CAST(CONCAT(CONVERT(CHAR(10), @currentDate, 23), 'T', CONVERT(CHAR(8), @horaFin, 108)) AS DATETIME2);
                        SET @fechaHoraInicio = CAST(@fechaHoraInicioLocal AT TIME ZONE @zonaHorariaSqlServer AT TIME ZONE 'UTC' AS DATETIME2);
                        SET @fechaHoraFin = CAST(@fechaHoraFinLocal AT TIME ZONE @zonaHorariaSqlServer AT TIME ZONE 'UTC' AS DATETIME2);

                        -- Inserción controlada evitando duplicación de fechas/horas
                        IF NOT EXISTS (
                            SELECT 1 FROM dbo.uv_sesion_registro s
                            WHERE s.idGrupo = @idGrupoDefecto
                              AND s.fechaHoraInicio = @fechaHoraInicio
                              AND s.fechaHoraFin = @fechaHoraFin
                        )
                        BEGIN
                            SET @numSemana = DATEDIFF(week, @fechaInicio, @currentDate) + 1;
                            -- TD-085: codigo unico por construccion en el grupo (derivado del correlativo, que se calcula bajo UPDLOCK, HOLDLOCK); sin azar.
                            SET @codigoVerif = CONCAT(N'GEN-', @numeroSesion);
                            SET @nombreSesion = CONCAT('Sesión ', @numeroSesion);

                            -- UTC-D06: horas convertidas desde la zona institucional validada (PASO 4.5/4.6)
                            -- y marca UTC_GENERADOR en la MISMA sentencia.
                            INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
                            VALUES (NEWID(), @nombreSesion, @numeroSesion, @codigoVerif, @numSemana, @idGrupoDefecto, @fechaHoraInicio, @fechaHoraFin, N'UTC_GENERADOR');

                            SET @sesionesCreadas = @sesionesCreadas + 1;
                            SET @numeroSesion = @numeroSesion + 1;
                        END

                        SET @hIterador = @hIterador + 1;
                    END
                END

                SET @currentDate = DATEADD(day, 1, @currentDate);
            END

            COMMIT TRANSACTION;
        END

        -- PASO 6: Evaluación de resultado final y generación de mensaje de éxito desde el Catálogo de Mensajes
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'GeneracionSesionesGrupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

    END TRY
    BEGIN CATCH
        -- PASO 7: captura centralizada de excepciones e inicio de reversión transaccional
        -- REC3: solo se revierte si hay una transaccion viva (XACT_STATE <> 0); evita un segundo error en el CATCH.
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = [dbo].[ufn_obtener_detalle_error](@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    -- PASO 8: retorno unificado de resultados garantizando el nombre de columna idCorrelacion
    SELECT 
        idCorrelacion = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_precargar_sesiones_grupo_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- F2 (2026-11-02): nucleo atomico de usp_precargar_sesiones_grupo. Alinea las sesiones FUTURAS del grupo con su horario:
--   * crea las sesiones que faltan, desde hoy (hora institucional) o desde el inicio del periodo si aun no empieza,
--     hasta el fin del periodo, sin duplicar las que ya existen (mismo grupo, inicio y fin);
--   * elimina las sesiones futuras GENERADAS (procedenciaTemporal = UTC_GENERADOR) que ya no encajan en el horario y no
--     tienen asistencia ni clasificacion. Nunca toca sesiones del pasado ni las creadas a mano por el docente.
-- No abre transaccion: la controla el SP publico (propia o savepoint). No modifica usp_generar_sesiones_grupo (congelado).
-- CULM-001 B.1 (CONTRACT §2.7.6): al final aplica los festivos (usp_aplicar_festivos_grupo_interno, @soloFuturas = 0)
-- en la misma transaccion del llamador: toda sesion creada en un dia festivo nace cancelada. Una sesion futura que se
-- borra porque ya no encaja en el horario pierde antes su SesionCancelacion. Las canceladas que siguen encajando no se
-- borran ni se recrean (idempotencia por grupo, inicio y fin).
-- DEC-081: despues de los festivos aplica los dias de receso academico del periodo (usp_cancelar_sesiones_receso_interno). B.2 agrega la condicion NOT EXISTS TomaAsistencia.
-- SKILLS-BD lote 13 (2026-11-26): la inicializacion de las salidas pasa de la cabecera al cuerpo (PASO 0), PASO n, IF con
-- BEGIN/END, IIF en lugar de COALESCE y lecturas sin bloqueo por vistas uv_* (antes, las tablas). La lectura con UPDLOCK, HOLDLOCK
-- del correlativo y las escrituras (DELETE de SesionCancelacion y Sesion, INSERT en Sesion) siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_precargar_sesiones_grupo_interno]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @sesionesCreadas         INT OUTPUT,
    @sesionesEliminadas      INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @zonaHorariaSqlServer SYSNAME;
    DECLARE @ahoraUtc             DATETIME2 = SYSUTCDATETIME();
    DECLARE @fechaInicio          DATE;
    DECLARE @fechaFin             DATE;
    DECLARE @fechaHoy             DATE;
    DECLARE @fechaDesde           DATE;
    DECLARE @maxNumeroSesion      INT;
    DECLARE @fechaHoraLocalInexistente DATETIME2;
    DECLARE @sesionesCanceladasFestivo INT = 0;
    DECLARE @sesionesFestivoConAsistencia INT = 0;
    DECLARE @sesionesCanceladasReceso INT = 0;
    DECLARE @sesionesRecesoConAsistencia INT = 0;
    DECLARE @mensajeUsuarioReceso NVARCHAR(4000);
    DECLARE @mensajeTecnicoReceso NVARCHAR(4000);
    DECLARE @estadoReceso BIT;
    DECLARE @sesionesEliminables TABLE (id UNIQUEIDENTIFIER NOT NULL PRIMARY KEY);

    DECLARE @slots TABLE (
        fecha       DATE      NOT NULL,
        inicioLocal DATETIME2 NOT NULL,
        finLocal    DATETIME2 NOT NULL,
        inicioUtc   DATETIME2 NULL,
        finUtc      DATETIME2 NULL
    );
BEGIN
    SET NOCOUNT ON;
    -- PASO 0: inicializacion de las salidas desde el catalogo (antes, entre AS y BEGIN)
    SELECT
        @sesionesCreadas = 0,
        @sesionesEliminadas = 0,
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;
    BEGIN TRY
        -- PASO 1: Validacion del identificador de correlacion obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Zona horaria institucional valida para convertir el horario local a UTC
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @zonaHorariaSqlServer = CONVERT(SYSNAME, valor)
            FROM dbo.uv_parametro
            WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1;

            IF @zonaHorariaSqlServer IS NULL
               OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHorariaSqlServer)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'TIEMPO/ZONA_HORARIA_SQLSERVER',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 3: Franjas futuras del horario del grupo, desde hoy (o desde el inicio del periodo) hasta el fin del periodo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @fechaInicio = pa.fechaInicio, @fechaFin = pa.fechaFin
            FROM dbo.uv_grupo_registro g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            WHERE g.id = @idGrupoDefecto;

            SET @fechaHoy = CAST(@ahoraUtc AT TIME ZONE 'UTC' AT TIME ZONE @zonaHorariaSqlServer AS DATE);
            SET @fechaDesde = IIF(@fechaHoy > @fechaInicio, @fechaHoy, @fechaInicio);

            -- 1900-01-01 fue lunes: el resto de dividir los dias desde esa fecha entre 7 da el dia de la semana sin depender del idioma
            WITH fechas AS (
                SELECT fecha = @fechaDesde
                WHERE @fechaDesde <= @fechaFin
                UNION ALL
                SELECT DATEADD(DAY, 1, fecha) FROM fechas WHERE fecha < @fechaFin
            )
            INSERT INTO @slots (fecha, inicioLocal, finLocal)
            SELECT f.fecha,
                   CAST(CONCAT(CONVERT(CHAR(10), f.fecha, 23), 'T', CONVERT(CHAR(8), h.horaInicio, 108)) AS DATETIME2),
                   CAST(CONCAT(CONVERT(CHAR(10), f.fecha, 23), 'T', CONVERT(CHAR(8), h.horaFin, 108)) AS DATETIME2)
            FROM fechas f
            INNER JOIN dbo.uv_horario_registro h ON h.idGrupo = @idGrupoDefecto
            INNER JOIN dbo.uv_dia d ON d.id = h.idDia
            WHERE d.codigo = CASE DATEDIFF(DAY, '19000101', f.fecha) % 7
                                 WHEN 0 THEN 'LU' WHEN 1 THEN 'MA' WHEN 2 THEN 'MI' WHEN 3 THEN 'JU'
                                 WHEN 4 THEN 'VI' WHEN 5 THEN 'SA' ELSE 'DO' END
            OPTION (MAXRECURSION 0);

            -- Una hora local inexistente (salto de horario de verano) se desplaza en silencio: se aborta antes de escribir
            SELECT TOP 1 @fechaHoraLocalInexistente = x.horaLocal
            FROM (SELECT horaLocal = inicioLocal FROM @slots UNION ALL SELECT finLocal FROM @slots) x
            WHERE CAST(x.horaLocal AT TIME ZONE @zonaHorariaSqlServer AS DATETIME2) <> x.horaLocal
            ORDER BY x.horaLocal;

            IF @fechaHoraLocalInexistente IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_005', @p_param1 = @zonaHorariaSqlServer, @p_param2 = @fechaHoraLocalInexistente,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: franjas a UTC; solo lo que aun no empezo
        IF @estadoResultado = 1
        BEGIN
            UPDATE @slots
            SET inicioUtc = CAST(inicioLocal AT TIME ZONE @zonaHorariaSqlServer AT TIME ZONE 'UTC' AS DATETIME2),
                finUtc = CAST(finLocal AT TIME ZONE @zonaHorariaSqlServer AT TIME ZONE 'UTC' AS DATETIME2);

            -- Solo lo que aun no empezo: el pasado no se genera ni se toca
            DELETE FROM @slots WHERE inicioUtc <= @ahoraUtc;

            -- PASO 5: Sesiones futuras generadas que ya no encajan en el horario y no tienen asistencia ni clasificacion.
            --         CULM-001 B.1: antes se borra su SesionCancelacion (una sesion que deja de existir pierde su cancelacion).
            INSERT INTO @sesionesEliminables (id)
            SELECT s.id
            FROM dbo.uv_sesion_registro s
            WHERE s.idGrupo = @idGrupoDefecto
              AND s.fechaHoraInicio > @ahoraUtc
              AND s.procedenciaTemporal = N'UTC_GENERADOR'
              AND NOT EXISTS (SELECT 1 FROM @slots x WHERE x.inicioUtc = s.fechaHoraInicio AND x.finUtc = s.fechaHoraFin)
              AND NOT EXISTS (SELECT 1 FROM dbo.uv_asistencia_registro a WHERE a.idSesion = s.id)
              AND NOT EXISTS (SELECT 1 FROM dbo.uv_toma_asistencia_registro t WHERE t.idSesion = s.id)
              AND NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_procedencia_clasificacion_registro c WHERE c.idSesion = s.id);

            DELETE sc
            FROM dbo.SesionCancelacion sc
            INNER JOIN @sesionesEliminables e ON e.id = sc.sesion;

            DELETE s
            FROM dbo.Sesion s
            INNER JOIN @sesionesEliminables e ON e.id = s.id;
            SET @sesionesEliminadas = @@ROWCOUNT;

            -- PASO 6: Sesiones que faltan, con correlativo protegido contra carreras con usp_crear_sesion
            SELECT @maxNumeroSesion = MAX(numero) FROM dbo.Sesion WITH (UPDLOCK, HOLDLOCK) WHERE grupo = @idGrupoDefecto;

            INSERT INTO dbo.Sesion (id, nombre, numero, codigo, numeroSemana, grupo, fechaHoraInicio, fechaHoraFin, procedenciaTemporal)
            SELECT NEWID(),
                   CONCAT(N'Sesi', NCHAR(243), N'n ', CAST(n.numero AS NVARCHAR(10))),
                   n.numero,
                   CONCAT(N'GEN-', n.numero), -- TD-085: unico por construccion en el grupo (correlativo bajo UPDLOCK, HOLDLOCK)
                   -- SES-GEN-01 B2b: semana en bloques de 7 dias desde el inicio del periodo (1..16 en 112 dias);
                   -- DATEDIFF(WEEK, ...) cuenta cruces de semana de calendario y daba 17 si el periodo no empieza en lunes.
                   DATEDIFF(DAY, @fechaInicio, n.fecha) / 7 + 1,
                   @idGrupoDefecto,
                   n.inicioUtc,
                   n.finUtc,
                   N'UTC_GENERADOR'
            FROM (
                SELECT x.fecha, x.inicioUtc, x.finUtc,
                       numero = IIF(@maxNumeroSesion IS NULL, 0, @maxNumeroSesion) + ROW_NUMBER() OVER (ORDER BY x.inicioUtc)
                FROM @slots x
                WHERE NOT EXISTS (
                    SELECT 1 FROM dbo.uv_sesion_registro e
                    WHERE e.idGrupo = @idGrupoDefecto AND e.fechaHoraInicio = x.inicioUtc AND e.fechaHoraFin = x.finUtc)
            ) n;
            SET @sesionesCreadas = @@ROWCOUNT;

            -- PASO 7 (CULM-001 B.1): festivos de las sesiones del grupo, en la misma transaccion del llamador
            EXEC dbo.usp_aplicar_festivos_grupo_interno
                @idGrupo = @idGrupoDefecto,
                @soloFuturas = 0,
                @idCorrelacion = @idCorrelacionDefecto,
                @idUsuarioEjecutor = NULL,
                @sesionesCanceladas = @sesionesCanceladasFestivo OUTPUT,
                @sesionesConAsistencia = @sesionesFestivoConAsistencia OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            -- PASO 8 (DEC-081): dias de receso academico activos del periodo; un festivo ya aplicado gana. Si falla, informa su mensaje
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_cancelar_sesiones_receso_interno
                    @idGrupo = @idGrupoDefecto,
                    @idReceso = NULL,
                    @soloFuturas = 0,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @idUsuarioEjecutor = NULL,
                    @sesionesCanceladas = @sesionesCanceladasReceso OUTPUT,
                    @sesionesConAsistencia = @sesionesRecesoConAsistencia OUTPUT,
                    @mensajeUsuarioResultado = @mensajeUsuarioReceso OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoReceso OUTPUT,
                    @estadoResultado = @estadoReceso OUTPUT;

                IF @estadoReceso = 0
                BEGIN
                    SELECT @mensajeUsuarioResultado = @mensajeUsuarioReceso, @mensajeTecnicoResultado = @mensajeTecnicoReceso, @estadoResultado = 0;
                END
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 9: error no controlado (SYS_001). Sin transaccion propia: la revierte el llamador
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_retirar_estudiante_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_retirar_estudiante_grupo  (HU051)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con resultset canonico de 4 columnas.
-- El DOCENTE TITULAR (Grupo.docente -> Docente.usuario = ejecutor) retira a un estudiante de su grupo:
--   - la matricula activa (EstudianteGrupo estado A) pasa al estado del parametro MATRICULA/ESTADO_RETIRADA (hoy I, inactivo); no se borra nada;
--   - las asistencias del estudiante se conservan como historial;
--   - el cupo se libera solo (uv_grupo.cuposDisponibles = capacidad - matriculas activas);
--   - el motivo es obligatorio (1..500 caracteres, sin espacios extremos) y queda en dbo.AuditoriaEvento;
--   - se rechaza si el periodo del grupo ya termino (fecha local segun TIEMPO.ZONA_HORARIA_SQLSERVER).
-- Codigos: GEN_002 ejecutor nulo, RET_004 motivo, RET_001 grupo inexistente o no titular (indistinguibles),
-- RET_003 periodo terminado, RET_002 sin matricula activa, RET_005 exito.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): catalogo de estados por uv_estado_estudiante_grupo; docente/periodo por uv_docente_identidad/uv_periodo_academico; el bloqueo UPDLOCK/HOLDLOCK sigue en tabla base. Comportamiento sin cambio.
CREATE OR ALTER PROCEDURE [dbo].[usp_retirar_estudiante_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idEstudiante            UNIQUEIDENTIFIER,
    @motivo                  NVARCHAR(MAX),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstudianteDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idEstudiante, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @motivoNormalizado        NVARCHAR(MAX) = NULLIF(TRIM(@motivo), N'');
    DECLARE @zonaHoraria              NVARCHAR(100) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(100));
    DECLARE @hoyLocal                 DATE;
    DECLARE @grupoBloqueado           UNIQUEIDENTIFIER;
    DECLARE @fechaFinPeriodo          DATE;
    DECLARE @idEstudianteGrupo        UNIQUEIDENTIFIER;
    DECLARE @estadoActivo             UNIQUEIDENTIFIER = (SELECT id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = 'A');
    DECLARE @estadoInactivo           UNIQUEIDENTIFIER = (SELECT id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = UPPER(TRIM(CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(10)))));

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
        SET @hoyLocal = CAST(SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATE);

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

        -- PASO 3: Validar la accion y el motivo (codigo de rechazo)
        IF @estadoResultado = 1 AND (@motivoNormalizado IS NULL OR LEN(@motivoNormalizado) > 500)
        BEGIN
            SET @codigoRechazo = 'RET_004';
        END

        -- PASO 4: Bloquear grupo y matricula (lectura con UPDLOCK/HOLDLOCK en tabla base), retirar y auditar
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SET @conteoTransaccionesInicial = @@TRANCOUNT;
            IF @conteoTransaccionesInicial = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_retirar_estudiante_grupo;
                SET @savepointCreado = 1;
            END

            -- Titularidad: un grupo ajeno es indistinguible de uno inexistente (RET_001). El bloqueo (UPDLOCK/HOLDLOCK)
            -- se toma sobre la tabla base Grupo; docente y periodo se leen por sus vistas.
            SELECT @grupoBloqueado = g.id, @fechaFinPeriodo = pa.fechaFin
            FROM dbo.Grupo g WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_docente_identidad d ON d.id = g.docente
            INNER JOIN dbo.uv_periodo_academico pa ON pa.id = g.periodoAcademico
            WHERE g.id = @idGrupoDefecto AND d.idUsuario = @idUsuarioEjecutorDefecto;

            IF @grupoBloqueado IS NOT NULL
            BEGIN
                SELECT @idEstudianteGrupo = eg.id
                FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
                WHERE eg.grupo = @idGrupoDefecto AND eg.estudiante = @idEstudianteDefecto AND eg.estado = @estadoActivo;
            END

            SET @codigoRechazo =
                CASE
                    WHEN @grupoBloqueado IS NULL THEN 'RET_001'
                    WHEN @fechaFinPeriodo < @hoyLocal THEN 'RET_003'
                    WHEN @idEstudianteGrupo IS NULL THEN 'RET_002'
                END;

            IF @codigoRechazo IS NULL
            BEGIN
                UPDATE dbo.EstudianteGrupo SET estado = @estadoInactivo WHERE id = @idEstudianteGrupo;

                INSERT INTO dbo.AuditoriaEvento (
                    id, occurredAt, actorId, actorType, action,
                    resourceType, resourceId, result, correlationId,
                    httpMethod, path, httpStatus, metadata
                ) VALUES (
                    NEWID(),
                    SYSDATETIMEOFFSET(),
                    CAST(@idUsuarioEjecutorDefecto AS NVARCHAR(120)),
                    'USER',
                    'RETIRO_ESTUDIANTE_GRUPO',
                    'EstudianteGrupo',
                    CAST(@idEstudianteGrupo AS NVARCHAR(120)),
                    'SUCCESS',
                    @idCorrelacionDefecto,
                    'POST',
                    N'/api/v1/docente/grupos/{grupoId}/estudiantes/{estudianteId}/retiro',
                    200,
                    (SELECT idGrupo = CAST(@idGrupoDefecto AS NVARCHAR(36)),
                            idEstudiante = CAST(@idEstudianteDefecto AS NVARCHAR(36)),
                            motivo = @motivoNormalizado
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                );

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'RET_005',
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

        -- PASO 5: Traducir el codigo de rechazo a su mensaje de catalogo
        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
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
            ROLLBACK TRANSACTION sp_retirar_estudiante_grupo;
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
PRINT 'MIGRACION 97 UP: completada';
GO
