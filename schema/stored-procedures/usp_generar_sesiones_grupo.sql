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
