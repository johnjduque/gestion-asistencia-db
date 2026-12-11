-- ============================================================================
-- MIGRACION UP 144: decision 10B parte 2, procedimientos sin ISNULL, COALESCE ni IIF
--   Reescribe 27 objetos con CASE (semantica identica; misma firma y mismas columnas).
--   Decision 10B (2026-12-10): ISNULL, COALESCE e IIF prohibidos en la BD en todo caso, tambien en agregaciones.
--   Down: 144_sin_isnull_procedimientos_parte2_down.sql.
--   Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 144 UP: decision 10B parte 2, procedimientos sin ISNULL, COALESCE ni IIF';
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
                SET @p1 = CASE WHEN @codigoModo IS NULL THEN N'NULL' ELSE @codigoModo END;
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
                SELECT @totalTomas = COUNT(1), @numero = CASE WHEN MAX(t.numero) IS NULL THEN 0 ELSE MAX(t.numero) END + 1, -- CASE sobre agregacion (decision 10B): MAX
                       @idTomaAbierta = CAST(MAX(CASE WHEN t.fechaCierreUtc IS NULL THEN CAST(t.id AS NVARCHAR(36)) ELSE NULL END) AS UNIQUEIDENTIFIER)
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

                    SELECT @ventanaCierre = CAST(DATEADD(MINUTE, CASE WHEN @margenMinutos IS NULL OR @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, s.fechaHoraFin) AS DATETIME2(0))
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
        idToma                  = CASE WHEN @estadoResultado = 1 THEN @idToma ELSE NULL END,
        numero                  = CASE WHEN @estadoResultado = 1 THEN @numero ELSE NULL END,
        codigoModo              = CASE WHEN @estadoResultado = 1 THEN @codigoModoResuelto ELSE NULL END,
        usaCodigoQr             = CASE WHEN @estadoResultado = 1 THEN @usaCodigoQr ELSE NULL END,
        fechaAperturaUtc        = CASE WHEN @estadoResultado = 1 THEN @fechaApertura ELSE NULL END,
        ventanaCierreUtc        = CASE WHEN @estadoResultado = 1 THEN @ventanaCierre ELSE NULL END,
        totalTomasSesion        = CASE WHEN @estadoResultado = 1 THEN @totalTomas ELSE NULL END,
        horasToma               = CASE WHEN @estadoResultado = 1 THEN @horasToma ELSE NULL END,
        idTomaCerradaAnterior       = CASE WHEN @estadoResultado = 1 THEN @idTomaAbierta ELSE NULL END,
        numeroTomaCerradaAnterior   = CASE WHEN @estadoResultado = 1 THEN @numeroAnterior ELSE NULL END,
        totalAusentesMarcadosAnterior = CASE WHEN @estadoResultado = 1 THEN @marcadosAnterior ELSE NULL END;
END;
GO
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
                SET @parametroRechazo2 = CASE WHEN @codigoRechazo = 'PER_011' THEN CONVERT(NVARCHAR(10), @fechaFinCalculada, 23) ELSE NULL END;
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
                    codigo = YEAR(@fechaInicio) * 10 + CASE WHEN MONTH(@fechaInicio) <= 6 THEN 1 ELSE 2 END,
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
-- sin ISNULL, con condiciones IS NULL equivalentes y TRY/CATCH de lectura que relanza. Mismo resultado.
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
            tasaAforo = CAST(CASE WHEN g.capacidadMaximaPermitida IS NULL OR g.capacidadMaximaPermitida = 0 THEN NULL ELSE 100.0 * g.estudiantesActivos / g.capacidadMaximaPermitida END AS DECIMAL(7,2)),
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
        ORDER BY CASE WHEN g.capacidadMaximaPermitida IS NULL OR g.capacidadMaximaPermitida = 0 THEN 1 ELSE 0 END ASC,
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
            codigoMensajeUsuario = CASE WHEN tp.nivel IS NOT NULL AND a.nivel < tp.nivel AND r.porcentajeInasistencia >= r.umbralPerdida THEN tp.codigoMensajeUsuario ELSE a.codigoMensajeUsuario END,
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
            CAST(CASE WHEN d.idDetalle IS NULL OR rc.codigo = N'SJC' THEN 1 ELSE 0 END AS BIT),
            CAST(CASE WHEN d.idDetalle IS NOT NULL AND rc.codigo = N'SJC' AND d.registradoPorEstudiante = 0
                     AND t.fechaCierreUtc IS NOT NULL AND d.fechaRegistroUtc = t.fechaCierreUtc THEN 1 ELSE 0 END AS BIT)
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
GO
-- >>> schema/stored-procedures/usp_consultar_audiencias_realtime_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_audiencias_realtime_grupo (CULM-001 C.1, F-TRX-006; CONTRACT §2.5.10, SUPUESTO-C-11, O-11)
--
-- Audiencias del SSE de un grupo para el usuario autenticado, en una fila: esDocenteTitular (Grupo.docente), esEstudianteActivo
-- (matricula MATRICULA/ESTADO_INSCRITA), esAmbitoLectura (programas del grupo en ufn_programas_ambito_ejecutor: coordinador -> sus
-- programas, decano -> los de su facultad; o administrador activo de la institucion del periodo). Sin RBAC por perfil: un grupo
-- inexistente o ajeno devuelve los tres en 0. THROW 51000 solo si faltan la correlacion o el ejecutor.
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, TRY/CATCH de lectura y lecturas por
-- uv_grupo/uv_docente_identidad/uv_estudiante_grupo/uv_periodo_academico (antes, las tablas); mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_audiencias_realtime_grupo]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion y los parametros obligatorios
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idGrupo IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/idGrupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 2: Resolver las tres audiencias del ejecutor sobre el grupo
        SELECT
            esDocenteTitular = CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.uv_grupo g INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                                                WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioEjecutor) THEN 1 ELSE 0 END AS BIT),
            esEstudianteActivo = CAST(CASE WHEN EXISTS (
                SELECT 1 FROM dbo.uv_estudiante_grupo eg
                INNER JOIN dbo.uv_estudiante_identidad e ON e.id = eg.idEstudiante
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoInscrita AND e.idUsuario = @idUsuarioEjecutor) THEN 1 ELSE 0 END AS BIT),
            esAmbitoLectura = CAST(CASE WHEN -- E2E P3 (V2B-106, Ola 3 F-07): el coordinador solo entra por el programa RESPONSABLE del grupo (DEC-077); el de otro
                -- programa de una asignatura compartida (o ajeno) no tiene ambito. El decano conserva todos los programas de su facultad.
                EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo_responsable(@idGrupo) r INNER JOIN dbo.ufn_programas_ambito_ejecutor(@idUsuarioEjecutor) a
                        ON a.idPrograma = r.idPrograma AND a.rol = N'COORDINADOR')
                OR EXISTS (SELECT 1 FROM dbo.ufn_programas_grupo(@idGrupo) pg INNER JOIN dbo.ufn_programas_ambito_ejecutor(@idUsuarioEjecutor) a
                           ON a.idPrograma = pg.idPrograma AND a.rol = N'DECANO')
                OR EXISTS (SELECT 1 FROM dbo.uv_grupo g INNER JOIN dbo.uv_periodo_academico pa ON pa.id = g.idPeriodoAcademico
                           INNER JOIN dbo.uv_administrador ad ON ad.idInstitucion = pa.idInstitucion
                           WHERE g.id = @idGrupo AND ad.idUsuario = @idUsuarioEjecutor AND ad.estaActivoAdministrador = 1) THEN 1 ELSE 0 END AS BIT);
    END TRY
    BEGIN CATCH
        -- PASO 3: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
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
            SELECT TOP 1 asistio = CAST(CASE WHEN h.codigoRazonCausaConsolidado = N'AN' THEN 1 ELSE 0 END AS BIT),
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
-- SKILLS-BD lote 9 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH de lectura que relanza (los rechazos siguen saliendo como THROW 51000); sin ISNULL, con un CASE equivalente. Mismo resultado.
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
    DECLARE @incluir              BIT = CASE WHEN @incluirInactivos IS NULL THEN 0 ELSE @incluirInactivos END;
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
            SET @p1 = CASE WHEN @anio IS NULL THEN N'NULL' ELSE CONVERT(NVARCHAR(20), @anio) END;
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
GO
-- >>> schema/stored-procedures/usp_consultar_directorio_estudiantes_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_directorio_estudiantes_paginado (CULM-001 A.2-1; F-COO-001, F-COO-002, F-DOC-013; CONTRACT §8.2.1)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET + totalRegistros (THROW ante ejecutor nulo).
-- Directorio de estudiantes de GET /api/v1/estudiantes y /{id} con el AMBITO DENTRO DEL SP (union si el ejecutor
-- tiene varios roles; el ejecutor debe ser un usuario activo):
--   * ADMINISTRADOR: solo su institucion (DEC-031 §3): estudiantes con EstudiantePrograma en un programa de su
--     institucion o con EstudianteGrupo en un grupo de su institucion. Un estudiante sin ningun vinculo no tiene
--     institucion resoluble y no aparece (fail-closed).
--   * COORDINADOR activo: estudiantes con EstudiantePrograma en sus programas.
--   * DOCENTE: estudiantes con alguna matricula (en cualquier estado: padron historico) en sus grupos.
--   * Cualquier otro rol: ambito vacio.
-- Modo listado (@idEstudiante NULL): 12 columnas + idPrograma, nombrePrograma y semestreActual al final (migracion 63; 15), orden primerApellido, primerNombre, numeroIdentificacion, id;
-- paginacion protegida (pagina >= 1, tamano 1..100). Los filtros solo restringen dentro del ambito: igualdad para tipo
-- y numero de documento, LIKE con escape de %, _ y \ sobre UPPER(nombreCompleto) y LOWER(correo), y EXISTS sobre
-- uv_estudiante para los academicos.
-- Modo detalle (@idEstudiante no nulo): las 11 columnas del estudiante mas 12 de contexto academico (institucion,
-- facultad, programa, plan, asignatura y grupo, con id y nombre) LIMITADAS AL AMBITO del ejecutor: una fila por
-- contexto visible o una sola con contexto NULL. Fuera de ambito: 0 filas (el backend responde 404). Solo lectura.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): ambito y contexto por uv_administrador, uv_coordinador_identidad, uv_docente_identidad,
-- uv_programa, uv_asignatura_plan_estudio, uv_grupo, uv_estudiante_grupo, uv_estudiante_programa y la vista nueva
-- uv_estudiante_programa_semestre (antes, las tablas), IF con BEGIN/END y TRY/CATCH de lectura; mismo resultado.
-- E2E P3 V2B-229: @busqueda (una sola caja) busca por nombre, correo o numero de documento (parcial, sin tildes en el nombre); se suma a los
-- filtros @nombre, @correo y @numeroIdentificacion, que siguen exactos como antes. Parametro opcional al final: los llamadores existentes no cambian.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_directorio_estudiantes_paginado]
(
    @idUsuarioEjecutor    UNIQUEIDENTIFIER,
    @idCorrelacion        UNIQUEIDENTIFIER,
    @idEstudiante         UNIQUEIDENTIFIER = NULL,
    @idTipoIdentificacion UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion INT              = NULL,
    @nombre               NVARCHAR(100)    = NULL,
    @correo               NVARCHAR(100)    = NULL,
    @idInstitucion        UNIQUEIDENTIFIER = NULL,
    @idFacultad           UNIQUEIDENTIFIER = NULL,
    @idPrograma           UNIQUEIDENTIFIER = NULL,
    @idGrupo              UNIQUEIDENTIFIER = NULL,
    @activo               BIT              = NULL,
    @numeroPagina         INT              = 1,
    @tamanoPagina         INT              = 20,
    @busqueda             NVARCHAR(100)    = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 20 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @textoNombre NVARCHAR(100) = NULLIF(TRIM(@nombre), N'');
    DECLARE @textoCorreo NVARCHAR(100) = NULLIF(TRIM(@correo), N'');
    DECLARE @patronNombre NVARCHAR(320) = CASE WHEN @textoNombre IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoNombre), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronCorreo NVARCHAR(320) = CASE WHEN @textoCorreo IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoCorreo), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @textoBusqueda NVARCHAR(100) = NULLIF(TRIM(@busqueda), N'');
    DECLARE @patronBusquedaMay NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronBusquedaMin NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @filtroAcademico BIT = CASE WHEN @idInstitucion IS NULL AND @idFacultad IS NULL AND @idPrograma IS NULL AND @idGrupo IS NULL THEN 0 ELSE 1 END;
    DECLARE @ejecutorActivo BIT = 0;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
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

        -- PASO 2: ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001', @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2.1 (CULM-001 B2NM, S4/A.2): un programa fuera de la coordinacion del ejecutor -> COO_003 (403); no aplica a administrador ni docente.
        IF @estadoResultado = 1 AND @idPrograma IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor))
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = @idPrograma)
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_administrador ad WHERE ad.idUsuario = @idUsuarioEjecutor)
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_docente_identidad dd WHERE dd.idUsuario = @idUsuarioEjecutor)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'COO_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SET @ejecutorActivo = CASE WHEN EXISTS (SELECT 1 FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEjecutor AND u.estaActivoUsuario = 1) THEN 1 ELSE 0 END;

        -- PASO 3: modo listado
        IF @idEstudiante IS NULL
        BEGIN
            ;WITH ambito AS (
                -- ADMINISTRADOR: matriculas en grupos de su institucion
                SELECT eg.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_asignatura_plan_estudio v ON v.idInstitucion = ad.idInstitucion AND v.estaActivoVinculo = 1
                INNER JOIN dbo.uv_grupo g ON g.idAsignatura = v.idAsignatura
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
                UNION
                -- ADMINISTRADOR: inscripciones en programas de su institucion
                SELECT ep.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_programa p ON p.idInstitucion = ad.idInstitucion
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
                UNION
                -- COORDINADOR activo: inscripciones en sus programas
                SELECT ep.idEstudiante
                FROM dbo.uv_coordinador_identidad c
                INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND @ejecutorActivo = 1
                UNION
                -- DOCENTE: matriculas (cualquier estado) en sus grupos
                SELECT eg.idEstudiante
                FROM dbo.uv_docente_identidad d
                INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE d.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
            )
            SELECT
                id                   = e.id,
                idUsuario            = u.id,
                tipoIdentificacionId = u.idTipoIdentificacion,
                numeroIdentificacion = u.numeroIdentificacion,
                primerApellido       = u.primerApellido,
                segundoApellido      = u.segundoApellido,
                primerNombre         = u.primerNombre,
                segundoNombre        = u.segundoNombre,
                nombreCompleto       = CAST(u.nombreCompleto AS NVARCHAR(400)),
                correo               = u.correo,
                estaActivoUsuario    = u.estaActivoUsuario,
                totalRegistros       = COUNT(*) OVER(),
                idPrograma           = pr.idPrograma,
                nombrePrograma       = pr.nombrePrograma,
                semestreActual       = pr.semestreActual
            FROM dbo.uv_estudiante_identidad e
            INNER JOIN dbo.uv_usuario u ON u.id = e.idUsuario
            -- Programa del estudiante dentro del ambito del ejecutor (coordinador: los que coordina; administrador: su institucion) y,
            -- con @idPrograma, solo ese; si hay varios, el de menor nombre. Docente: sin programa.
            OUTER APPLY (
                SELECT TOP (1) idPrograma = p.id, nombrePrograma = p.nombrePrograma, semestreActual = CAST(ep.semestreActual AS INT)
                FROM dbo.uv_estudiante_programa_semestre ep
                INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                WHERE ep.idEstudiante = e.id
                  AND (@idPrograma IS NULL OR ep.idPrograma = @idPrograma)
                  AND (EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = p.id)
                       OR EXISTS (SELECT 1 FROM dbo.uv_administrador ad
                                  WHERE ad.idUsuario = @idUsuarioEjecutor AND ad.idInstitucion = p.idInstitucion))
                ORDER BY p.nombrePrograma ASC, p.id ASC
            ) pr
            WHERE e.id IN (SELECT amb.idEstudiante FROM ambito amb)
              AND (@idTipoIdentificacion IS NULL OR u.idTipoIdentificacion = @idTipoIdentificacion)
              AND (@numeroIdentificacion IS NULL OR u.numeroIdentificacion = @numeroIdentificacion)
              AND (@patronNombre IS NULL OR UPPER(u.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patronNombre ESCAPE N'\')
              AND (@patronCorreo IS NULL OR LOWER(u.correo) LIKE @patronCorreo ESCAPE N'\')
              AND (@activo IS NULL OR u.estaActivoUsuario = @activo)
              AND (@textoBusqueda IS NULL
                   OR UPPER(u.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patronBusquedaMay ESCAPE N'\'
                   OR LOWER(u.correo) LIKE @patronBusquedaMin ESCAPE N'\'
                   OR CAST(u.numeroIdentificacion AS NVARCHAR(20)) LIKE @patronBusquedaMin ESCAPE N'\')
              AND (@filtroAcademico = 0 OR EXISTS (
                    SELECT 1 FROM dbo.uv_estudiante x
                    WHERE x.id = e.id
                      AND (@idInstitucion IS NULL OR x.idInstitucion = @idInstitucion)
                      AND (@idFacultad IS NULL OR x.idFacultad = @idFacultad)
                      AND (@idPrograma IS NULL OR (x.idPrograma = @idPrograma AND x.tieneVinculoPrograma = 1))
                      AND (@idGrupo IS NULL OR x.idGrupo = @idGrupo)))
            ORDER BY u.primerApellido ASC, u.primerNombre ASC, u.numeroIdentificacion ASC, e.id ASC
            OFFSET @offset ROWS
            FETCH NEXT @tamano ROWS ONLY;
        END
        ELSE
        BEGIN
            -- PASO 4: modo detalle (contextos limitados al ambito del ejecutor)
            ;WITH ambito AS (
                -- ADMINISTRADOR: matriculas en grupos de su institucion
                SELECT eg.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_asignatura_plan_estudio v ON v.idInstitucion = ad.idInstitucion AND v.estaActivoVinculo = 1
                INNER JOIN dbo.uv_grupo g ON g.idAsignatura = v.idAsignatura
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.idEstudiante = @idEstudiante
                UNION
                -- ADMINISTRADOR: inscripciones en programas de su institucion
                SELECT ep.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_programa p ON p.idInstitucion = ad.idInstitucion
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND ep.idEstudiante = @idEstudiante
                UNION
                -- COORDINADOR activo: inscripciones en sus programas
                SELECT ep.idEstudiante
                FROM dbo.uv_coordinador_identidad c
                INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND @ejecutorActivo = 1 AND ep.idEstudiante = @idEstudiante
                UNION
                -- DOCENTE: matriculas (cualquier estado) en sus grupos
                SELECT eg.idEstudiante
                FROM dbo.uv_docente_identidad d
                INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE d.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.idEstudiante = @idEstudiante
            ),
            contexto AS (
                SELECT DISTINCT
                    x.idInstitucion, x.nombreInstitucion, x.idFacultad, x.nombreFacultad, x.idPrograma, x.nombrePrograma,
                    x.idPlanEstudio, inpPlanEstudio = CAST(x.inpPlanEstudio AS NVARCHAR(20)), x.idAsignatura, x.nombreAsignatura,
                    x.idGrupo, x.nombreGrupo
                FROM dbo.uv_estudiante x
                WHERE x.id = @idEstudiante
                  AND @ejecutorActivo = 1
                  AND (EXISTS (SELECT 1 FROM dbo.uv_administrador ad WHERE ad.idUsuario = @idUsuarioEjecutor AND ad.idInstitucion = x.idInstitucion)
                       OR EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad c INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                                  WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND p.id = x.idPrograma AND x.tieneVinculoPrograma = 1)
                       OR EXISTS (SELECT 1 FROM dbo.uv_docente_identidad d INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                                  WHERE d.idUsuario = @idUsuarioEjecutor AND g.id = x.idGrupo))
            )
            SELECT
                id                   = e.id,
                idUsuario            = u.id,
                tipoIdentificacionId = u.idTipoIdentificacion,
                numeroIdentificacion = u.numeroIdentificacion,
                primerApellido       = u.primerApellido,
                segundoApellido      = u.segundoApellido,
                primerNombre         = u.primerNombre,
                segundoNombre        = u.segundoNombre,
                nombreCompleto       = CAST(u.nombreCompleto AS NVARCHAR(400)),
                correo               = u.correo,
                estaActivoUsuario    = u.estaActivoUsuario,
                idInstitucion        = c.idInstitucion,
                nombreInstitucion    = c.nombreInstitucion,
                idFacultad           = c.idFacultad,
                nombreFacultad       = c.nombreFacultad,
                idPrograma           = c.idPrograma,
                nombrePrograma       = c.nombrePrograma,
                idPlanEstudio        = c.idPlanEstudio,
                inpPlanEstudio       = c.inpPlanEstudio,
                idAsignatura         = c.idAsignatura,
                nombreAsignatura     = c.nombreAsignatura,
                idGrupo              = c.idGrupo,
                nombreGrupo          = c.nombreGrupo
            FROM dbo.uv_estudiante_identidad e
            INNER JOIN dbo.uv_usuario u ON u.id = e.idUsuario
            LEFT JOIN contexto c ON 1 = 1
            WHERE e.id = @idEstudiante
              AND e.id IN (SELECT amb.idEstudiante FROM ambito amb)
            ORDER BY c.nombreInstitucion ASC, c.nombreFacultad ASC, c.nombrePrograma ASC, c.nombreAsignatura ASC, c.nombreGrupo ASC, c.idGrupo ASC;
        END
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_consultar_kpis_coordinador.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_coordinador (HU065, HU070). READ_QUERY_RESULTSET (1 fila). Solo lectura: sin XACT_ABORT.
-- Ambito: el programa que coordina el ejecutor. Todas las cifras salen de las vistas de resumen (ver CONTRACT §1).
-- CIERRE-W3I: columnas nuevas AL FINAL para que el tablero no cuente en el cliente: totalDocentes (vinculos activos del programa,
-- sin repetir al docente), gruposActivos / cupoTotal / matriculadosActivos / tasaAforo (grupos habilitados del programa en el periodo
-- resuelto) y estudiantesRegistrados (padron del programa: estudiantes con EstudiantePrograma, sin filtrar por matricula).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas OPTION (RECOMPILE). Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_coordinador]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @programadas INT = 0, @vencidas INT = 0, @ejecutadas INT = 0, @sinRegistro INT = 0, @sinProcedencia INT = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @docentes INT;
    DECLARE @estudiantesRegistrados INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idPrograma = @idPrograma AND dp.estaActivoDocentePrograma = 1);
        SET @estudiantesRegistrados = (SELECT COUNT(DISTINCT ep.idEstudiante) FROM dbo.uv_estudiante_programa ep WHERE ep.idPrograma = @idPrograma);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = COUNT(CASE WHEN x.peor = 1 THEN 1 END),
                    @riesgo = COUNT(CASE WHEN x.peor = 2 THEN 1 END),
                    @perdida = COUNT(CASE WHEN x.peor = 3 THEN 1 END)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
                    WHERE   r.idPrograma = @idPrograma AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (RECOMPILE); -- @idPrograma/@idPeriodo se resuelven en los pasos 1 y 2: sin RECOMPILE el plan cacheado queda mal (~130 s con 5000 estudiantes)

            SELECT  @programadas = COUNT(*),
                    @vencidas = COUNT(CASE WHEN c.estaVencida = 1 THEN 1 END),
                    @ejecutadas = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1 THEN 1 END),
                    @sinRegistro = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 0 THEN 1 END),
                    @sinProcedencia = COUNT(CASE WHEN c.procedenciaIndeterminada = 1 THEN 1 END)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = c.idGrupo AND gp.idPrograma = @idPrograma) AND c.idPeriodoAcademico = @idPeriodo
            OPTION (RECOMPILE);

            SELECT  @grupos = COUNT(*),
                    @cupo = CASE WHEN SUM(g.capacidadMaximaPermitida) IS NULL THEN 0 ELSE SUM(g.capacidadMaximaPermitida) END,
                    @matriculados = CASE WHEN SUM(g.estudiantesActivos) IS NULL THEN 0 ELSE SUM(g.estudiantesActivos) END
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp WHERE gp.idGrupo = g.id AND gp.idPrograma = @idPrograma)
                    AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1
            OPTION (RECOMPILE);
        END

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idPrograma = p.id,
            nombrePrograma = p.nombrePrograma,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaPermanencia = CAST(CASE WHEN @total = 0 THEN NULL ELSE 100.0 * (@regulares + @riesgo) / @total END AS DECIMAL(5,2)),
            sesionesProgramadas = @programadas,
            sesionesVencidas = @vencidas,
            sesionesEjecutadas = @ejecutadas,
            sesionesVencidasSinRegistro = @sinRegistro,
            sesionesSinProcedenciaTemporal = @sinProcedencia,
            porcentajeCumplimiento = CAST(CASE WHEN @vencidas = 0 THEN NULL ELSE 100.0 * @ejecutadas / @vencidas END AS DECIMAL(5,2)),
            porcentajeProgresoCalendario = CAST(CASE WHEN @programadas = 0 THEN NULL ELSE 100.0 * @vencidas / @programadas END AS DECIMAL(5,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            totalDocentes = @docentes,
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(CASE WHEN @cupo = 0 THEN NULL ELSE 100.0 * @matriculados / @cupo END AS DECIMAL(7,2)),
            estudiantesRegistrados = @estudiantesRegistrados
        FROM dbo.uv_programa p
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE p.id = @idPrograma;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_consultar_kpis_decano.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_decano (HU102, HU106, HU144). READ_QUERY_RESULTSET de una fila. Solo lectura.
-- Estudiante = persona con la peor clasificacion de sus matriculas activas de la facultad (D3).
-- Retencion = (regular + riesgo) / total (D2). Ausentismo = faltas / sesiones ejecutadas, ponderado por matricula activa (D1).
-- sesionesEjecutadas = suma por matricula activa (denominador del ausentismo). Aforo = matriculados activos / cupo de los grupos habilitados (D4).
-- Lo que no puede calcularse es NULL; nunca un valor por defecto.
-- CIERRE-W3I: columnas nuevas AL FINAL: totalCoordinadores (coordinadores activos de la facultad) y totalDocentes (docentes con vinculo
-- activo en algun programa de la facultad, contados una sola vez aunque esten en varios programas).
-- BD-7 (2026-11-22): columna AL FINAL horasPeriodo = base real del porcentaje (ATA D2): porcentajeAusentismo = 100 x horasFalta / horasPeriodo. La etiqueta
-- de la interfaz debe decir 'X h de falta sobre Y h del periodo' con horasPeriodo; horasDictadas es solo lo dictado hasta hoy.
-- E2E H-17 (2026-12-03, migracion 94): columna AL FINAL estudiantesCanceladosInasistencia = personas de la facultad con al menos una matricula
-- en estado MATRICULA/ESTADO_CANCELADA_INASISTENCIA en el periodo resuelto. No entran en 'En perdida' (esa cifra sigue contando solo matriculas activas).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas de consulta. Mismo resultado.
-- E2E P3 N9: las personas, sesiones y faltas se ligan a la facultad por los programas del GRUPO (como el aforo), no por EstudiantePrograma: una matricula
-- activa de un estudiante sin vinculo al programa contaba en el aforo (3/30) pero no en 'estudiantes con matricula activa' (0).
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_decano]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idFacultad UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @sesiones INT = 0, @faltas INT = 0;
    DECLARE @tomasDictadas INT = 0, @horasDictadas DECIMAL(12,6) = 0, @horasFalta DECIMAL(12,6) = 0, @horasPeriodo DECIMAL(12,6) = 0;
    DECLARE @grupos INT = 0, @cupo INT = 0, @matriculados INT = 0;
    DECLARE @programas INT;
    DECLARE @coordinadores INT;
    DECLARE @docentes INT;
    DECLARE @cancelados INT = 0;
    DECLARE @codigoCancelada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @ausentismo DECIMAL(5,2);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_facultad_decano_interno)
        EXEC dbo.usp_resolver_facultad_decano_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idFacultad = @idFacultad OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_facultad_interno)
        EXEC dbo.usp_resolver_periodo_kpi_facultad_interno @idFacultad = @idFacultad, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @programas = (SELECT COUNT(*) FROM dbo.uv_programa p WHERE p.idFacultad = @idFacultad);
        SET @coordinadores = (SELECT COUNT(DISTINCT c.id) FROM dbo.uv_coordinador c WHERE c.idFacultad = @idFacultad AND c.estaActivoCoordinador = 1);
        SET @docentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp WHERE dp.idFacultad = @idFacultad AND dp.estaActivoDocentePrograma = 1);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = COUNT(CASE WHEN x.peor = 1 THEN 1 END),
                    @riesgo = COUNT(CASE WHEN x.peor = 2 THEN 1 END),
                    @perdida = COUNT(CASE WHEN x.peor = 3 THEN 1 END)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: las seis sumas en UNA sentencia llevan al optimizador a un plan de ~120 s con 6.3 mil matriculas (la vista recalcula las horas por fila);
            -- cada grupo por separado tarda ~0.1 s. Se parten en dos sentencias con el mismo filtro y el mismo resultado.
            SELECT  @sesiones = CASE WHEN SUM(r.sesionesEjecutadas) IS NULL THEN 0 ELSE SUM(r.sesionesEjecutadas) END,
                    @faltas = CASE WHEN SUM(r.faltasSinJustaCausa) IS NULL THEN 0 ELSE SUM(r.faltasSinJustaCausa) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = CASE WHEN SUM(r.tomasDictadas) IS NULL THEN 0 ELSE SUM(r.tomasDictadas) END,
                    @horasDictadas = CASE WHEN SUM(r.horasDictadas) IS NULL THEN 0 ELSE SUM(r.horasDictadas) END,
                    @horasFalta = CASE WHEN SUM(r.horasFalta) IS NULL THEN 0 ELSE SUM(r.horasFalta) END,
                    @horasPeriodo = CASE WHEN SUM(r.horasPeriodo) IS NULL THEN 0 ELSE SUM(r.horasPeriodo) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = r.idGrupo AND p.idFacultad = @idFacultad) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @grupos = COUNT(*),
                    @cupo = CASE WHEN SUM(g.capacidadMaximaPermitida) IS NULL THEN 0 ELSE SUM(g.capacidadMaximaPermitida) END,
                    @matriculados = CASE WHEN SUM(g.estudiantesActivos) IS NULL THEN 0 ELSE SUM(g.estudiantesActivos) END
            FROM    dbo.uv_grupo g
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad) AND g.idPeriodoAcademico = @idPeriodo AND g.grupoEstaHablitado = 1;

            -- E2E H-17: personas (no matriculas) con alguna matricula cancelada por inasistencia en el periodo, de los programas de la facultad
            SELECT  @cancelados = COUNT(DISTINCT eg.idEstudiante)
            FROM    dbo.uv_estudiante_grupo eg
            INNER JOIN dbo.uv_grupo g ON g.id = eg.idGrupo
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad)
              AND   g.idPeriodoAcademico = @idPeriodo AND eg.codigoEstadoEstudiante = @codigoCancelada;
        END

        -- CULM-001 B.2 (CONTRACT §2.9, DEC-012/DEC-024): ausentismo por horas = 100 * Sigma horasFalta / Sigma horasDictadas de las
        -- matriculas A (antes faltas / sesiones); con sesiones de igual duracion y una toma, identico.
        -- ATA D2: el denominador es Sigma horasPeriodo (horas de todas las sesiones del periodo, no solo las ya dictadas).
        SET @ausentismo = CAST(CASE WHEN @horasPeriodo = 0 THEN NULL ELSE 100.0 * @horasFalta / @horasPeriodo END AS DECIMAL(5,2));

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idFacultad = f.id,
            nombreFacultad = f.nombreFacultad,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalProgramas = @programas,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaRetencion = CAST(CASE WHEN @total = 0 THEN NULL ELSE 100.0 * (@regulares + @riesgo) / @total END AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(CASE WHEN @ausentismo IS NULL THEN NULL ELSE 100.0 - @ausentismo END AS DECIMAL(5,2)),
            gruposActivos = @grupos,
            cupoTotal = @cupo,
            matriculadosActivos = @matriculados,
            tasaAforo = CAST(CASE WHEN @cupo = 0 THEN NULL ELSE 100.0 * @matriculados / @cupo END AS DECIMAL(7,2)),
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            tomasDictadas = @tomasDictadas,
            horasDictadas = @horasDictadas,
            horasFalta = @horasFalta,
            totalCoordinadores = @coordinadores,
            totalDocentes = @docentes,
            horasPeriodo = @horasPeriodo,
            estudiantesCanceladosInasistencia = @cancelados
        FROM dbo.uv_facultad f
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE f.id = @idFacultad;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_consultar_kpis_institucion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_kpis_institucion (HU133, HU135, HU136, HU138). READ_QUERY_RESULTSET de una fila. Solo lectura.
-- Mismas definiciones que las olas 1 y 2: persona = peor clasificacion de sus matriculas activas; ausentismo ponderado por
-- matricula activa (sesionesEjecutadas = suma por matricula); retencion = (regular + riesgo) / total.
-- Cumplimiento (HU138) = sesiones vencidas con registro / sesiones vencidas. Censo (HU135/HU136): con matricula o grupo activo
-- en el periodo y registrados (H-59: el universo de su listado, activos e inactivos; estudiantes = con programa; docentes = con vinculo activo a un programa).
-- Lo que no puede calcularse es NULL; nunca un valor por defecto.
-- CIERRE-W3I: columnas nuevas AL FINAL: facultadesActivas, totalDecanos y decanosActivos (decanos de las facultades de la institucion; H-59: tambien
-- los decanos aun sin facultad, porque Personas > Decanos los lista).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los que dependen del ambito resuelto se asignan con SET en su paso) y
-- TRY/CATCH de lectura que relanza. Mismas consultas y mismas pistas de consulta. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_kpis_institucion]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @codigoFinalizada NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10)); -- E2E P3 N8: un periodo cerrado tiene sus matriculas en F
    DECLARE @idInstitucion UNIQUEIDENTIFIER, @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @total INT = 0, @regulares INT = 0, @riesgo INT = 0, @perdida INT = 0;
    DECLARE @sesiones INT = 0, @faltas INT = 0;
    DECLARE @tomasDictadas INT = 0, @horasDictadas DECIMAL(12,6) = 0, @horasFalta DECIMAL(12,6) = 0, @horasPeriodo DECIMAL(12,6) = 0;
    DECLARE @vencidas INT = 0, @conRegistro INT = 0;
    DECLARE @docentesActivos INT = 0;
    DECLARE @facultades INT;
    DECLARE @programas INT;
    DECLARE @estudiantesRegistrados INT;
    DECLARE @docentesRegistrados INT;
    DECLARE @totalDecanos INT;
    DECLARE @facultadesActivas INT;
    DECLARE @decanosActivos INT;
    DECLARE @ausentismo DECIMAL(5,2);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_institucion_administrador_interno)
        EXEC dbo.usp_resolver_institucion_administrador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idInstitucion = @idInstitucion OUTPUT;
        -- PASO 2: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_institucion_interno)
        EXEC dbo.usp_resolver_periodo_kpi_institucion_interno @idInstitucion = @idInstitucion, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        SET @facultades = (SELECT COUNT(*) FROM dbo.uv_facultad f WHERE f.idInstitucion = @idInstitucion);
        SET @programas = (SELECT COUNT(*) FROM dbo.uv_programa p WHERE p.idInstitucion = @idInstitucion);
        SET @estudiantesRegistrados = (
            SELECT COUNT(DISTINCT ep.idEstudiante)
            FROM dbo.uv_estudiante_programa ep
            INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
            INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = ep.idEstudiante
            WHERE p.idInstitucion = @idInstitucion);
        -- H-59: la base de cada tarjeta es el universo de su listado (Personas > Estudiantes / Docentes / Decanos). Estudiantes: con vinculo a un
        -- programa (EstudiantePrograma); docentes: con vinculo activo a un programa (DocentePrograma.estado = 1, el listado por defecto); en ambos,
        -- activos e inactivos (el listado los muestra con su estado). Decanos: todos los de la institucion y los aun sin facultad (el listado los incluye).
        SET @docentesRegistrados = (
            SELECT COUNT(DISTINCT dp.idDocente)
            FROM dbo.uv_docente_programa dp
            WHERE dp.idInstitucion = @idInstitucion AND dp.estaActivoVinculacion = 1);

        SET @totalDecanos = (SELECT COUNT(DISTINCT d.id) FROM dbo.uv_decano d WHERE d.idInstitucion = @idInstitucion OR d.idInstitucion IS NULL);
        SET @facultadesActivas = (SELECT COUNT(*) FROM dbo.uv_facultad f WHERE f.idInstitucion = @idInstitucion AND f.estaActivaFacultad = 1);
        SET @decanosActivos = (SELECT COUNT(DISTINCT d.id) FROM dbo.uv_decano d WHERE (d.idInstitucion = @idInstitucion OR d.idInstitucion IS NULL) AND d.estaActivoDecano = 1);

        -- PASO 3: Calcular los indicadores del periodo (ISNULL sobre agregacion (permitido): SUM sin filas es NULL y el KPI es 0)
        IF @idPeriodo IS NOT NULL
        BEGIN
            SELECT  @total = COUNT(*),
                    @regulares = COUNT(CASE WHEN x.peor = 1 THEN 1 END),
                    @riesgo = COUNT(CASE WHEN x.peor = 2 THEN 1 END),
                    @perdida = COUNT(CASE WHEN x.peor = 3 THEN 1 END)
            FROM (
                    SELECT  r.idEstudiante,
                            peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
                    FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
                    WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
                    GROUP BY r.idEstudiante
                 ) x
            OPTION (NO_PERFORMANCE_SPOOL); -- 2026-11-24: sin esta opcion el plan re-evalua las horas por matricula con un spool (~240 s con 6.3 mil matriculas; ~3 s con ella)

            -- 2026-11-30: ver usp_consultar_kpis_decano; las seis sumas juntas llevan a un plan de ~120 s, por separado ~0.1 s cada grupo.
            SELECT  @sesiones = CASE WHEN SUM(r.sesionesEjecutadas) IS NULL THEN 0 ELSE SUM(r.sesionesEjecutadas) END,
                    @faltas = CASE WHEN SUM(r.faltasSinJustaCausa) IS NULL THEN 0 ELSE SUM(r.faltasSinJustaCausa) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @tomasDictadas = CASE WHEN SUM(r.tomasDictadas) IS NULL THEN 0 ELSE SUM(r.tomasDictadas) END,
                    @horasDictadas = CASE WHEN SUM(r.horasDictadas) IS NULL THEN 0 ELSE SUM(r.horasDictadas) END,
                    @horasFalta = CASE WHEN SUM(r.horasFalta) IS NULL THEN 0 ELSE SUM(r.horasFalta) END,
                    @horasPeriodo = CASE WHEN SUM(r.horasPeriodo) IS NULL THEN 0 ELSE SUM(r.horasPeriodo) END
            FROM    dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_programa egp INNER JOIN dbo.uv_programa p ON p.id = egp.idPrograma WHERE egp.id = r.idEstudianteGrupo AND p.idInstitucion = @idInstitucion) AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante IN (N'A', @codigoFinalizada)
            OPTION (NO_PERFORMANCE_SPOOL);

            SELECT  @vencidas = COUNT(CASE WHEN c.estaVencida = 1 THEN 1 END),
                    @conRegistro = COUNT(CASE WHEN c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1 THEN 1 END)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma WHERE gp.idGrupo = c.idGrupo AND p.idInstitucion = @idInstitucion) AND c.idPeriodoAcademico = @idPeriodo;

            SELECT  @docentesActivos = COUNT(DISTINCT g.idDocente)
            FROM    dbo.uv_grupo g
            INNER JOIN dbo.uv_grupo_programa gp ON gp.idGrupo = g.id
            INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
            INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
            WHERE   p.idInstitucion = @idInstitucion AND gp.idPeriodoAcademico = @idPeriodo AND gp.grupoEstaHablitado = 1 AND di.estaActivoUsuario = 1;
        END

        -- CULM-001 B.2 (CONTRACT §2.9, DEC-012/DEC-024): ausentismo por horas = 100 * Sigma horasFalta / Sigma horasDictadas de las
        -- matriculas A (antes faltas / sesiones); con sesiones de igual duracion y una toma, identico.
        -- ATA D2: el denominador es Sigma horasPeriodo (horas de todas las sesiones del periodo, no solo las ya dictadas).
        SET @ausentismo = CAST(CASE WHEN @horasPeriodo = 0 THEN NULL ELSE 100.0 * @horasFalta / @horasPeriodo END AS DECIMAL(5,2));

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idInstitucion = i.id,
            nombreInstitucion = i.nombre,
            idPeriodoAcademico = pa.id,
            nombrePeriodoAcademico = pa.nombre,
            totalFacultades = @facultades,
            totalProgramas = @programas,
            totalEstudiantes = @total,
            estudiantesRegulares = @regulares,
            estudiantesRiesgo = @riesgo,
            estudiantesPerdida = @perdida,
            tasaRetencion = CAST(CASE WHEN @total = 0 THEN NULL ELSE 100.0 * (@regulares + @riesgo) / @total END AS DECIMAL(5,2)),
            sesionesEjecutadas = @sesiones,
            faltasSinJustaCausa = @faltas,
            porcentajeAusentismo = @ausentismo,
            porcentajeAsistencia = CAST(CASE WHEN @ausentismo IS NULL THEN NULL ELSE 100.0 - @ausentismo END AS DECIMAL(5,2)),
            sesionesVencidas = @vencidas,
            sesionesConRegistro = @conRegistro,
            porcentajeCumplimiento = CAST(CASE WHEN @vencidas = 0 THEN NULL ELSE 100.0 * @conRegistro / @vencidas END AS DECIMAL(5,2)),
            estudiantesConMatriculaActiva = @total,
            estudiantesRegistrados = @estudiantesRegistrados,
            docentesConGrupoActivo = @docentesActivos,
            docentesRegistrados = @docentesRegistrados,
            umbralAdvertencia = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA')), '') AS DECIMAL(5,2)),
            umbralPerdida = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA')), '') AS DECIMAL(5,2)),
            tomasDictadas = @tomasDictadas,
            horasDictadas = @horasDictadas,
            horasFalta = @horasFalta,
            totalDecanos = @totalDecanos,
            decanosActivos = @decanosActivos,
            facultadesActivas = @facultadesActivas
        FROM dbo.uv_institucion i
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = @idPeriodo
        WHERE i.id = @idInstitucion;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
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
        SET @patron = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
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
            esVigente         = CAST(CASE WHEN pa.fechaInicio <= @hoy AND pa.fechaFin >= @hoy THEN 1 ELSE 0 END AS BIT),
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
GO
-- >>> schema/stored-procedures/usp_consultar_resumen_sesiones_grupo_docente.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_resumen_sesiones_grupo_docente (CIERRE-W3M, puntos 2 y 3; DEC-066)
-- SKILLS-BD lote 2 (2026-11-25): DECLARE en la cabecera, PASO n, TRY/CATCH (relanza), sin ISNULL; mismo resultset.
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
--   Grupo: sesionesProgramadas = todas las sesiones APROBADAS (incluye ejecutadas y canceladas, salvo las que el sistema cancelo por un dia festivo: E2E P2 ola 4, migracion 119; E2E H-22: una solicitud de sesion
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
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita          NVARCHAR(10);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000);
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000);
    DECLARE @estadoResultado         BIT;
    DECLARE @ahora                   DATETIME2(7);
    DECLARE @sesiones TABLE (
        idSesion UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, numero INT NULL, nombre NVARCHAR(200) NULL,
        fechaHoraInicio DATETIME2(7) NULL, fechaHoraFin DATETIME2(7) NULL, procedenciaTemporal NVARCHAR(24) NULL,
        estadoSesion NVARCHAR(20) NOT NULL, estadoSolicitud NVARCHAR(50) NULL, pendienteAprobacion BIT NULL,
        presentes INT NOT NULL, parciales INT NOT NULL, justificadas INT NOT NULL, ausentes INT NOT NULL,
        canceladaPorFestivo BIT NOT NULL);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- PASO 1: respuesta inicial, codigo de matricula activa y hora actual
    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;
    SET @codigoInscrita = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    SET @ahora = SYSUTCDATETIME();

    BEGIN TRY
        -- PASO 2: ejecutor DOCENTE titular del grupo (THROW 51000 con el mensaje tecnico si no)
        EXEC dbo.usp_validar_consulta_grupo_docente_titular_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto, @idGrupo = @idGrupo,
            @validarPaginacion = 0, @numeroPagina = NULL, @tamanoPagina = NULL,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: sesiones del grupo con su estado temporal y sus conteos sobre las matriculas activas
        INSERT INTO @sesiones
        SELECT
            s.idSesion, s.numero, s.nombre, s.fechaHoraInicio, s.fechaHoraFin, s.procedenciaTemporal,
            CASE WHEN s.estaCancelada = 1 THEN N'CANCELADA'
                 WHEN s.procedenciaTemporal IS NULL THEN N'PROGRAMADA'
                 WHEN s.fechaHoraFin <= @ahora THEN N'EJECUTADA'
                 WHEN s.fechaHoraInicio <= @ahora THEN N'EN_CURSO'
                 ELSE N'PROGRAMADA' END,
            s.estadoSolicitud, s.pendienteAprobacion,
            CASE WHEN c.presentes IS NULL THEN 0 ELSE c.presentes END, CASE WHEN c.parciales IS NULL THEN 0 ELSE c.parciales END,
            CASE WHEN c.justificadas IS NULL THEN 0 ELSE c.justificadas END, CASE WHEN c.ausentes IS NULL THEN 0 ELSE c.ausentes END,
            CASE WHEN s.idDiaFestivo IS NULL THEN CAST(0 AS BIT) ELSE CAST(1 AS BIT) END
        FROM dbo.uv_sesion_estado s
        OUTER APPLY (
            SELECT presentes    = SUM(CASE WHEN h.codigoEstadoSesionEstudiante = N'PRESENTE' THEN 1 ELSE 0 END),
                   parciales    = SUM(CASE WHEN h.codigoEstadoSesionEstudiante = N'PARCIAL' THEN 1 ELSE 0 END),
                   justificadas = SUM(CASE WHEN h.codigoEstadoSesionEstudiante = N'JUSTIFICADA' THEN 1 ELSE 0 END),
                   ausentes     = SUM(CASE WHEN h.codigoEstadoSesionEstudiante = N'AUSENTE' THEN 1 ELSE 0 END)
            FROM dbo.uv_asistencia_sesion_horas h
            INNER JOIN dbo.uv_estudiante_grupo eg ON eg.id = h.idEstudianteGrupo AND eg.codigoEstadoEstudiante = @codigoInscrita
            WHERE h.idGrupo = @idGrupoDefecto AND h.idSesion = s.idSesion
        ) c
        -- BD-6: una solicitud de sesion RECHAZADA nunca existio como clase: no aparece en el cronograma ni suma en sus conteos
        WHERE s.idGrupo = @idGrupoDefecto AND s.solicitudRechazada = 0;

        -- PASO 4: una fila por sesion con las columnas del grupo (una sola fila con idSesion NULL si no hay sesiones)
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
                                       ELSE CASE WHEN ga.estudiantesActivos - s.presentes - s.parciales - s.justificadas - s.ausentes < 0 THEN 0 ELSE ga.estudiantesActivos - s.presentes - s.parciales - s.justificadas - s.ausentes END END,
            sesionesProgramadas = (SELECT COUNT(1) FROM @sesiones x WHERE (x.pendienteAprobacion IS NULL OR x.pendienteAprobacion = 0) AND x.canceladaPorFestivo = 0),
            sesionesEjecutadas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EJECUTADA' AND CASE WHEN x.pendienteAprobacion IS NULL THEN 0 ELSE x.pendienteAprobacion END = 0),
            sesionesCanceladas  = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'CANCELADA' AND CASE WHEN x.pendienteAprobacion IS NULL THEN 0 ELSE x.pendienteAprobacion END = 0),
            sesionesEnCurso     = (SELECT COUNT(1) FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO' AND CASE WHEN x.pendienteAprobacion IS NULL THEN 0 ELSE x.pendienteAprobacion END = 0),
            idSesionEnCurso     = (SELECT TOP 1 x.idSesion FROM @sesiones x WHERE x.estadoSesion = N'EN_CURSO' AND CASE WHEN x.pendienteAprobacion IS NULL THEN 0 ELSE x.pendienteAprobacion END = 0
                                   ORDER BY x.fechaHoraInicio ASC, x.numero ASC),
            idSesionProxima     = (SELECT TOP 1 x.idSesion FROM @sesiones x
                                   WHERE x.estadoSesion = N'PROGRAMADA' AND x.procedenciaTemporal IS NOT NULL AND x.fechaHoraInicio > @ahora
                                     AND CASE WHEN x.pendienteAprobacion IS NULL THEN 0 ELSE x.pendienteAprobacion END = 0
                                   ORDER BY x.fechaHoraInicio ASC, x.numero ASC),
            estudiantesActivos  = ga.estudiantesActivos,
            estudiantesEnRiesgo = CASE WHEN ga.estudiantesEnRiesgo IS NULL THEN 0 ELSE ga.estudiantesEnRiesgo END,
            promedioAsistencia  = ga.promedioAsistencia,
            umbralAdvertencia   = ga.umbralAdvertencia,
            umbralPerdida       = ga.umbralPerdida
        FROM (
            SELECT estudiantesActivos  = COUNT(r.idEstudianteGrupo),
                   estudiantesEnRiesgo = SUM(CASE WHEN r.codigoPermanencia IN (N'RIESGO', N'PERDIDA') THEN 1 ELSE 0 END),
                   promedioAsistencia  = CAST(CASE WHEN SUM(r.horasDictadas) IS NULL OR SUM(r.horasDictadas) = 0 THEN NULL ELSE AVG(r.porcentajeAsistenciaHoras) END AS DECIMAL(5,2)),
                   umbralAdvertencia   = MAX(r.umbralAdvertencia),
                   umbralPerdida       = MAX(r.umbralPerdida)
            FROM dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE r.idGrupo = @idGrupoDefecto AND r.codigoEstadoEstudiante = @codigoInscrita
        ) ga
        LEFT JOIN @sesiones s ON 1 = 1
        ORDER BY s.numero ASC, s.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de solo lectura: el rechazo de validacion (51000) y cualquier error llegan tal cual al llamador
        THROW;
    END CATCH
END;
GO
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
            accionesPermitidas = CASE WHEN res.esResolutor = 1 AND rv.codigoEstadoMatricula = @codigoInscrita THEN CASE WHEN acc.acciones IS NULL THEN N'' ELSE acc.acciones END ELSE N'' END, -- CASE sobre agregacion (decision 10B): STRING_AGG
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
            SELECT esResolutor = CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.ufn_revision_cancelacion_resolutores(rv.idEstudianteGrupo, rv.idUsuarioDecisionDocente) f WHERE f.idUsuario = @idUsuarioDefecto) THEN 1 ELSE 0 END AS BIT)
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
            accionesPermitidas = CAST(CASE WHEN rv.codigoEstadoMatricula = @codigoInscrita THEN CASE WHEN acc.acciones IS NULL THEN N'' ELSE acc.acciones END ELSE N'' END AS NVARCHAR(200)), -- CASE sobre agregacion (decision 10B): STRING_AGG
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
            plazoJustificacionVigente   = CAST(CASE WHEN pag.estaCancelada = 0 AND lim.fechaLimiteUtc IS NOT NULL
                                                   AND SYSUTCDATETIME() <= lim.fechaLimiteUtc THEN 1 ELSE 0 END AS BIT),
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
GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_pendientes_aviso_falta.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_pendientes_aviso_falta (ATA D1, ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS C; HU175)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando de sistema (sin usuario, como usp_cerrar_tomas_vencidas). Resultset:
-- idSesion, idGrupo, fechaHoraFinUtc de las sesiones que el job debe avisar en esta pasada (orden fechaHoraFin, id).
-- Una sesion esta pendiente cuando: no esta cancelada, tiene procedencia temporal confirmada, tiene al menos una toma y todas estan
-- cerradas, su ventana de registro ya cerro (ventanaCierreUtc <= ahora), no cerro hace mas de AVISO_FALTA_SESION/HORAS_MAXIMAS_ATRASO
-- horas (evita correos masivos al desplegar o recargar datos) y no tiene fila en AvisoFaltaSesion.
-- Lote: @tamanoLote o, si es NULL, AVISO_FALTA_SESION/LOTE. Con AVISO_FALTA_SESION/HABILITADO = false devuelve 0 filas.
-- ============================================================================
-- SKILLS-BD lote 8 (2026-11-26): PASO n, IF con BEGIN/END, sin ISNULL, con CASE e IF equivalentes, avisos por uv_aviso_falta_sesion (antes, la tabla) y TRY/CATCH de lectura que relanza. Mismo resultado.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_pendientes_aviso_falta]
(
    @idCorrelacion UNIQUEIDENTIFIER,
    @tamanoLote    INT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @habilitado NVARCHAR(20) = LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('AVISO_FALTA_SESION', 'HABILITADO') AS NVARCHAR(20))));
    DECLARE @lote INT = CASE WHEN @tamanoLote IS NULL THEN dbo.ufn_obtener_parametro_int(NULL, 'AVISO_FALTA_SESION', 'LOTE') ELSE @tamanoLote END;
    DECLARE @horasAtraso INT = dbo.ufn_obtener_parametro_int(NULL, 'AVISO_FALTA_SESION', 'HORAS_MAXIMAS_ATRASO');
    DECLARE @margenMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'AVISO_CIERRE_MINUTOS') -- E2E P3 decision 3A: parametro propio (antes MARGEN_RETARDO_MINUTOS, que es del margen de registro);
    DECLARE @ahora DATETIME2(7) = SYSUTCDATETIME();
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Sin margen configurado se usa 0
        IF @margenMinutos IS NULL
        BEGIN
            SET @margenMinutos = 0;
        END

        -- PASO 2: Deshabilitado o parametros invalidos: lote 0 (sin filas)
        IF @habilitado IS NULL OR @habilitado <> N'true' OR @lote IS NULL OR @lote < 1 OR @horasAtraso IS NULL OR @horasAtraso < 0
        BEGIN
            SET @lote = 0;
        END

        -- PASO 3: Sesiones cerradas, dentro del atraso maximo y aun sin aviso
        SELECT TOP (@lote)
            idSesion        = se.idSesion,
            idGrupo         = se.idGrupo,
            fechaHoraFinUtc = se.fechaHoraFin
        FROM dbo.uv_sesion_estado se
        WHERE se.estaCancelada = 0
          AND se.procedenciaTemporal IS NOT NULL
          AND se.totalTomas >= 1
          AND se.tieneTomaAbierta = 0
          -- Prefiltro por la fecha de fin (sargable): ventanaCierreUtc = fin + margen, asi que fin <= ahora y fin >= ahora - atraso - margen
          AND se.fechaHoraFin <= @ahora
          AND se.fechaHoraFin >= DATEADD(MINUTE, -(@horasAtraso * 60 + CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END), @ahora)
          -- E2E P3 decision 3A: la espera del aviso es AVISO_CIERRE_MINUTOS tras el fin (no la ventana de registro MARGEN_RETARDO_MINUTOS)
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) <= @ahora
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) >= DATEADD(HOUR, -@horasAtraso, @ahora)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_aviso_falta_sesion a WHERE a.sesion = se.idSesion)
        ORDER BY se.fechaHoraFin ASC, se.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_consultar_sesiones_pendientes_aviso_sin_toma.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_pendientes_aviso_sin_toma (NOTOMA-001)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando de sistema (sin usuario, como usp_consultar_sesiones_pendientes_aviso_falta). Resultset:
-- idSesion, idGrupo, fechaHoraFinUtc de las sesiones que el job debe avisar a la coordinacion en esta pasada (orden fechaHoraFin, id).
-- Una sesion esta pendiente cuando: no esta cancelada (una solicitud rechazada ya queda cancelada), tiene procedencia temporal confirmada,
-- no tiene una solicitud en espera de aprobacion, el docente titular del grupo tiene el usuario activo, el grupo tiene al menos un estudiante
-- activo (matricula MATRICULA/ESTADO_INSCRITA con usuario activo), NO tiene ninguna toma (todo registro de asistencia cuelga de una toma), su ventana de registro ya cerro
-- (ventanaCierreUtc <= ahora), no cerro hace mas de AVISO_SESION_SIN_TOMA/HORAS_MAXIMAS_ATRASO horas (evita correos masivos al desplegar o
-- recargar datos) y no tiene fila en AvisoSesionSinToma.
-- Los grupos sin estudiantes activos y los de docente inactivo NO se seleccionan y NO se marcan: si el grupo recibe estudiantes o el docente se
-- reactiva dentro de HORAS_MAXIMAS_ATRASO, la sesion se avisa en una pasada posterior (la exclusion no oculta el problema con una marca).
-- Lote: @tamanoLote o, si es NULL, AVISO_SESION_SIN_TOMA/LOTE. Con AVISO_SESION_SIN_TOMA/HABILITADO = false devuelve 0 filas.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END, lecturas por vistas uv_* (antes, las tablas)
-- y TRY/CATCH de lectura que relanza. Mismo resultado.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_pendientes_aviso_sin_toma]
(
    @idCorrelacion UNIQUEIDENTIFIER,
    @tamanoLote    INT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @habilitado NVARCHAR(20) = LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('AVISO_SESION_SIN_TOMA', 'HABILITADO') AS NVARCHAR(20))));
    DECLARE @lote INT = CASE WHEN @tamanoLote IS NULL THEN dbo.ufn_obtener_parametro_int(NULL, 'AVISO_SESION_SIN_TOMA', 'LOTE') ELSE @tamanoLote END;
    DECLARE @horasAtraso INT = dbo.ufn_obtener_parametro_int(NULL, 'AVISO_SESION_SIN_TOMA', 'HORAS_MAXIMAS_ATRASO');
    DECLARE @margenMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'AVISO_CIERRE_MINUTOS') -- E2E P3 decision 3A: parametro propio (antes MARGEN_RETARDO_MINUTOS, que es del margen de registro);
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @ahora DATETIME2(7) = SYSUTCDATETIME();
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Margen (0 por defecto) y lote (0 si el aviso esta deshabilitado o los parametros no son validos)
        SET @margenMinutos = CASE WHEN @margenMinutos IS NULL THEN 0 ELSE @margenMinutos END;
        IF @habilitado IS NULL OR @habilitado <> N'true' OR @lote IS NULL OR @lote < 1 OR @horasAtraso IS NULL OR @horasAtraso < 0
        BEGIN
            SET @lote = 0;
        END

        -- PASO 2: Sesiones sin tomas cuya ventana cerro dentro del atraso maximo y sin aviso
        SELECT TOP (@lote)
            idSesion        = se.idSesion,
            idGrupo         = se.idGrupo,
            fechaHoraFinUtc = se.fechaHoraFin
        FROM dbo.uv_sesion_estado se
        WHERE se.estaCancelada = 0
          AND se.procedenciaTemporal IS NOT NULL
          AND (se.pendienteAprobacion IS NULL OR se.pendienteAprobacion = 0)
          AND se.totalTomas = 0
          -- Prefiltro por la fecha de fin (sargable): ventanaCierreUtc = fin + margen, asi que fin <= ahora y fin >= ahora - atraso - margen
          AND se.fechaHoraFin <= @ahora
          AND se.fechaHoraFin >= DATEADD(MINUTE, -(@horasAtraso * 60 + CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END), @ahora)
          -- E2E P3 decision 3A: la espera del aviso es AVISO_CIERRE_MINUTOS tras el fin (no la ventana de registro MARGEN_RETARDO_MINUTOS)
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) <= @ahora
          AND DATEADD(MINUTE, CASE WHEN @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, se.fechaHoraFin) >= DATEADD(HOUR, -@horasAtraso, @ahora)
          AND NOT EXISTS (SELECT 1 FROM dbo.uv_aviso_sesion_sin_toma a WHERE a.idSesion = se.idSesion)
          AND EXISTS (SELECT 1 FROM dbo.uv_grupo g
                      INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente AND di.estaActivoUsuario = 1
                      WHERE g.id = se.idGrupo)
          AND EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo eg
                      INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante AND ei.estaActivoUsuario = 1
                      WHERE eg.idGrupo = se.idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva)
        ORDER BY se.fechaHoraFin ASC, se.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 3: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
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
            SET @facultadIndicada = CASE WHEN @idFacultad IS NULL THEN @nombreFacultadDef ELSE CONVERT(NVARCHAR(36), @idFacultad) END;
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
        idDecano                = CASE WHEN @estadoResultado = 1 THEN @idDecanoDefecto ELSE NULL END,
        idFacultad              = CASE WHEN @estadoResultado = 1 THEN @idFacultadNueva ELSE NULL END,
        nombreFacultad          = CASE WHEN @estadoResultado = 1 THEN @nombreFacultadDef ELSE NULL END;
END;
GO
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
                    YEAR(@fechaInicio) * 10 + CASE WHEN MONTH(@fechaInicio) <= 6 THEN 1 ELSE 2 END,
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
        idPeriodo               = CASE WHEN @estadoResultado = 1 THEN @idPeriodoDefecto ELSE NULL END;
END;
GO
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
            SELECT @numeroSiguiente = CASE WHEN MAX(numero) IS NULL THEN 0 ELSE MAX(numero) END + 1
            FROM [dbo].[Sesion] WITH (UPDLOCK, HOLDLOCK)
            WHERE grupo = @idGrupoDefecto;

            -- BD-5: numeroSemana = semana del PERIODO (bloques de 7 dias desde fechaInicio, como el generador: SES-GEN-01 B2b) segun la fecha
            -- LOCAL institucional del inicio de la sesion; antes se escribia el numero de orden de la sesion (una extraordinaria del 5-dic
            -- salia en la semana 11 en vez de la 18). Minimo 1 (una fecha anterior al inicio del periodo cae en la semana 1).
            -- Zona horaria institucional del catalogo (por defecto, SA Pacific Standard Time)
            SELECT TOP 1 @zona = valor FROM dbo.uv_parametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1;
            SET @zona = CASE WHEN @zona IS NULL THEN 'SA Pacific Standard Time' ELSE @zona END;

            SELECT @numeroSemana = CASE WHEN DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) < 0 THEN 1 ELSE DATEDIFF(DAY, pa.fechaInicio, f.fechaLocal) / 7 + 1 END
            FROM dbo.uv_grupo_registro g
            INNER JOIN dbo.uv_periodo_academico_fechas pa ON pa.id = g.idPeriodoAcademico
            CROSS APPLY (SELECT fechaLocal = CAST(CAST(@fechaHoraInicio AS DATETIME2) AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE)) f
            WHERE g.id = @idGrupoDefecto;
            SET @numeroSemana = CASE WHEN @numeroSemana IS NULL THEN @numeroSiguiente ELSE @numeroSemana END;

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
GO
-- >>> schema/stored-procedures/usp_evaluar_alertas_inasistencia_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_evaluar_alertas_inasistencia_grupo (CULM-001 C.1, HU026C; CONTRACT §2.5.1, DEC-039/041, SUPUESTO-C-03..C-05)
--
-- Motor de alertas de inasistencia. Comando de SISTEMA (sin usuario; lo invocan solo el backend y el job). Clasificacion:
-- NON_GOLDEN_PATH_EXTENSION, tupla canonica + alertasCreadas, alertasSuperadas, alertasReactivadas, revisionesCreadas,
-- novedadesJSON (una novedad por alerta creada; esPrincipal en la de mayor nivel creada para la matricula en esta evaluacion).
-- Lee el porcentaje por horas de uv_resumen_asistencia_estudiante_grupo (EX no cuenta) de las matriculas activas del grupo;
-- crea la alerta del tipo cuyo umbral se alcanza (una por matricula y tipo), marca SUPERADA/reactiva y, al cruzar la alerta
-- que crea revision (perdida), crea una sola revision por matricula. Serializa por grupo con EvaluacionAlertaGrupo (marca de
-- agua capturada al INICIO, O-8). Ningun SP invoca este motor (N-1).
-- E2E P2 (2026-12-10, migracion 118): decision 5B del 2026-12-10, se retira la regla H-19 (la funcion de reapertura automatica): el motor ya no reabre una
-- revision rechazada; el docente puede volver a proponerla (RECHAZADA + PROPONER). N11: la revision guarda como horasDictadasCreacion el denominador con que se
-- calculo el porcentaje (horasPeriodo), no las horas dictadas hasta hoy. Misma tupla y mismas columnas.
-- Codigos: GEN_002, ALR_001 (deshabilitado, sin escrituras), ALR_002 (umbral invalido), ALR_003 (exito), ALR_006.
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): PASO n, IF con BEGIN/END, sin ISNULL, con condicion e IF equivalentes y lecturas sin bloqueo por
-- vistas uv_* (catalogos, grupo, matricula e identidad de las novedades). Los UPDLOCK/HOLDLOCK y las escrituras siguen en las tablas.
-- Mismo resultado y mismo JSON de novedades.
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_evaluar_alertas_inasistencia_grupo]
(
    @idGrupo           UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idEstudianteGrupo UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita       NVARCHAR(10)     = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @habilitada           NVARCHAR(20)     = LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('ALERTA_INASISTENCIA', 'HABILITADA') AS NVARCHAR(20))));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeDescartado       NVARCHAR(4000);
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @corte                  DATETIME2(3);
    DECLARE @alertasCreadas         INT = 0;
    DECLARE @alertasSuperadas       INT = 0;
    DECLARE @alertasReactivadas     INT = 0;
    DECLARE @revisionesCreadas      INT = 0;
    DECLARE @novedadesJSON          NVARCHAR(MAX) = N'[]';
    DECLARE @idEstadoVigente        UNIQUEIDENTIFIER;
    DECLARE @idEstadoSuperada       UNIQUEIDENTIFIER;
    DECLARE @idEstadoRevisionInicial UNIQUEIDENTIFIER;
    DECLARE @codigoTipoInvalido     NVARCHAR(20);
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500), @p3 NVARCHAR(500);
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

        -- PASO 2: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idGrupo IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idGrupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Grupo existente, solo existencia (no usp_validar_grupo_exista_por_id_interno: exige la ventana de matricula y el
        -- cierre evalua periodos terminados)
        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_grupo_registro g WHERE g.id = @idGrupoDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'VAL_001', @p_param1 = 'Grupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Matricula opcional del grupo (ALR_006)
        IF @estadoResultado = 1 AND @idEstudianteGrupo IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo_registro eg WHERE eg.id = @idEstudianteGrupo AND eg.idGrupo = @idGrupoDefecto)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(36), @idEstudianteGrupo), @p2 = CONVERT(NVARCHAR(36), @idGrupoDefecto);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'ALR_006', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: ALR_001: interruptor apagado -> exito sin escrituras
        IF @estadoResultado = 1 AND (@habilitada IS NULL OR @habilitada <> N'true')
        BEGIN
            SET @p1 = CONVERT(NVARCHAR(36), @idGrupoDefecto);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'ALR_001', @p_param1 = @p1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 1;
            SELECT idCorrelacion = @idCorrelacionDefecto, mensajeUsuarioResultado = @mensajeUsuarioResultado, mensajeTecnicoResultado = @mensajeTecnicoResultado,
                   estadoResultado = @estadoResultado, alertasCreadas = 0, alertasSuperadas = 0, alertasReactivadas = 0, revisionesCreadas = 0, novedadesJSON = N'[]';
            RETURN;
        END

        -- PASO 6: ALR_002: algun umbral ausente o no numerico
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @codigoTipoInvalido = t.codigo
            FROM dbo.uv_tipo_alerta_inasistencia t
            WHERE dbo.ufn_umbral_alerta_inasistencia(t.id) IS NULL
            ORDER BY t.nivel;
            IF @codigoTipoInvalido IS NOT NULL
            BEGIN
                SELECT @p1 = CONCAT(t.grupoParametroUmbral, '/', t.claveParametroUmbral), @p2 = t.codigo FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.codigo = @codigoTipoInvalido;
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'ALR_002', @p_param1 = @p1, @p_param2 = @p2,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 7: Evaluacion transaccional del grupo
        IF @estadoResultado = 1
        BEGIN
            -- O-8: instante de corte capturado al INICIO de la evaluacion
            SET @corte = CAST(SYSUTCDATETIME() AS DATETIME2(3));
            SELECT @idEstadoVigente = id FROM dbo.uv_estado_alerta_inasistencia WHERE estaVigente = 1;
            SELECT @idEstadoSuperada = id FROM dbo.uv_estado_alerta_inasistencia WHERE estaVigente = 0;
            SELECT @idEstadoRevisionInicial = id FROM dbo.uv_estado_revision_cancelacion WHERE esInicial = 1;
            IF @idEstadoVigente IS NULL OR @idEstadoSuperada IS NULL OR @idEstadoRevisionInicial IS NULL
            BEGIN
                THROW 52701, 'DBCODE=CAT_006|CULM001_C_CATALOGO_INCONSISTENTE: faltan estados de alerta o de revision.', 1;
            END

            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_evaluar_alertas_grupo;
                SET @savepointCreado = 1;
            END

            -- Cerrojo por grupo: serializa las evaluaciones del mismo grupo
            MERGE dbo.EvaluacionAlertaGrupo WITH (UPDLOCK, HOLDLOCK) AS t
            USING (SELECT g = @idGrupoDefecto) s ON t.grupo = s.g
            WHEN NOT MATCHED THEN INSERT (grupo, fechaCorteUtc, idCorrelacionUltima, totalEvaluaciones) VALUES (s.g, @corte, @idCorrelacionDefecto, 0);
            SELECT @corte = @corte FROM dbo.EvaluacionAlertaGrupo WITH (UPDLOCK, HOLDLOCK) WHERE grupo = @idGrupoDefecto;

            CREATE TABLE #culmc_cand (idEstudianteGrupo UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, porcentaje DECIMAL(5,2) NOT NULL, horasFalta DECIMAL(12,6) NOT NULL, horasDictadas DECIMAL(12,6) NOT NULL, horasPeriodo DECIMAL(12,6) NOT NULL);
            INSERT INTO #culmc_cand (idEstudianteGrupo, porcentaje, horasFalta, horasDictadas, horasPeriodo)
            SELECT r.idEstudianteGrupo, r.porcentajeInasistencia, r.horasFalta, r.horasDictadas, CASE WHEN r.horasPeriodo IS NULL THEN r.horasDictadas ELSE r.horasPeriodo END
            FROM dbo.uv_resumen_asistencia_estudiante_grupo r
            WHERE r.idGrupo = @idGrupoDefecto AND r.codigoEstadoEstudiante = @codigoInscrita
              AND (@idEstudianteGrupo IS NULL OR r.idEstudianteGrupo = @idEstudianteGrupo);

            -- Evaluacion por (matricula, tipo): accion NUEVA | SUPERAR | REACTIVAR | NINGUNA
            CREATE TABLE #culmc_eval (idEstudianteGrupo UNIQUEIDENTIFIER NOT NULL, idTipo UNIQUEIDENTIFIER NOT NULL, nivel TINYINT NOT NULL, creaRevision BIT NOT NULL,
                umbral DECIMAL(5,2) NOT NULL, porcentaje DECIMAL(5,2) NOT NULL, horasFalta DECIMAL(12,6) NOT NULL, horasDictadas DECIMAL(12,6) NOT NULL,
                idAlertaExistente UNIQUEIDENTIFIER NULL, accion VARCHAR(10) NOT NULL, idAlertaNueva UNIQUEIDENTIFIER NULL, PRIMARY KEY (idEstudianteGrupo, idTipo));
            INSERT INTO #culmc_eval (idEstudianteGrupo, idTipo, nivel, creaRevision, umbral, porcentaje, horasFalta, horasDictadas, idAlertaExistente, accion, idAlertaNueva)
            SELECT c.idEstudianteGrupo, t.id, t.nivel, t.creaRevisionCancelacion, u.umbral, c.porcentaje, c.horasFalta, c.horasDictadas, a.id,
                   CASE WHEN a.id IS NULL AND c.porcentaje >= u.umbral THEN 'NUEVA'
                        WHEN a.id IS NOT NULL AND ea.estaVigente = 1 AND c.porcentaje < u.umbral THEN 'SUPERAR'
                        WHEN a.id IS NOT NULL AND ea.estaVigente = 0 AND c.porcentaje >= u.umbral THEN 'REACTIVAR'
                        ELSE 'NINGUNA' END,
                   NULL
            FROM #culmc_cand c
            CROSS JOIN dbo.uv_tipo_alerta_inasistencia t
            CROSS APPLY (SELECT umbral = dbo.ufn_umbral_alerta_inasistencia(t.id)) u
            LEFT JOIN dbo.AlertaInasistencia a WITH (UPDLOCK, HOLDLOCK) ON a.estudianteGrupo = c.idEstudianteGrupo AND a.tipo = t.id
            LEFT JOIN dbo.uv_estado_alerta_inasistencia ea ON ea.id = a.estado;
            UPDATE #culmc_eval SET idAlertaNueva = NEWID() WHERE accion = 'NUEVA';

            INSERT INTO dbo.AlertaInasistencia (id, estudianteGrupo, tipo, estado, porcentajeCruce, umbralCruce, horasFaltaCruce, horasDictadasCruce, fechaCruceUtc,
                idCorrelacionCruce, porcentajeUltimaEvaluacion, fechaUltimaEvaluacionUtc, fechaLecturaUtc)
            SELECT e.idAlertaNueva, e.idEstudianteGrupo, e.idTipo, @idEstadoVigente, e.porcentaje, e.umbral, e.horasFalta, e.horasDictadas, @corte,
                   @idCorrelacionDefecto, e.porcentaje, @corte, NULL
            FROM #culmc_eval e
            WHERE e.accion = 'NUEVA'
              AND NOT EXISTS (SELECT 1 FROM dbo.AlertaInasistencia x WHERE x.estudianteGrupo = e.idEstudianteGrupo AND x.tipo = e.idTipo);
            SET @alertasCreadas = @@ROWCOUNT;

            UPDATE a SET porcentajeUltimaEvaluacion = e.porcentaje, fechaUltimaEvaluacionUtc = @corte,
                         estado = CASE e.accion WHEN 'SUPERAR' THEN @idEstadoSuperada WHEN 'REACTIVAR' THEN @idEstadoVigente ELSE a.estado END
            FROM dbo.AlertaInasistencia a
            INNER JOIN #culmc_eval e ON e.idAlertaExistente = a.id;
            SELECT @alertasSuperadas = COUNT(1) FROM #culmc_eval WHERE accion = 'SUPERAR';
            SELECT @alertasReactivadas = COUNT(1) FROM #culmc_eval WHERE accion = 'REACTIVAR';

            -- Una sola revision por matricula al cruzar la alerta que la crea
            CREATE TABLE #culmc_rev (idRevision UNIQUEIDENTIFIER NOT NULL, idEstudianteGrupo UNIQUEIDENTIFIER NOT NULL, idAlerta UNIQUEIDENTIFIER NOT NULL, porcentaje DECIMAL(5,2) NOT NULL);
            INSERT INTO #culmc_rev (idRevision, idEstudianteGrupo, idAlerta, porcentaje)
            SELECT NEWID(), e.idEstudianteGrupo, e.idAlertaNueva, e.porcentaje
            FROM #culmc_eval e
            WHERE e.accion = 'NUEVA' AND e.creaRevision = 1 AND e.idAlertaNueva IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK) WHERE r.estudianteGrupo = e.idEstudianteGrupo);
            INSERT INTO dbo.RevisionCancelacion (id, estudianteGrupo, estado, alertaOrigen, porcentajeCreacion, horasFaltaCreacion, horasDictadasCreacion, fechaCreacionUtc,
                idCorrelacionCreacion, fechaActualizacionUtc)
            SELECT v.idRevision, v.idEstudianteGrupo, @idEstadoRevisionInicial, v.idAlerta, v.porcentaje, e.horasFalta, c.horasPeriodo, @corte, @idCorrelacionDefecto, @corte
            FROM #culmc_rev v INNER JOIN #culmc_eval e ON e.idEstudianteGrupo = v.idEstudianteGrupo AND e.idAlertaNueva = v.idAlerta
            INNER JOIN #culmc_cand c ON c.idEstudianteGrupo = v.idEstudianteGrupo;
            SET @revisionesCreadas = @@ROWCOUNT;
            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor, codigoPerfilResolutor,
                porcentajeInasistencia, fechaUtc, idCorrelacion)
            SELECT NEWID(), v.idRevision, NULL, @idEstadoRevisionInicial, N'CREAR', NULL, NULL, NULL, NULL, v.porcentaje, @corte, @idCorrelacionDefecto
            FROM #culmc_rev v;

            -- Auditoria (SYSTEM)
            INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
            SELECT NEWID(), SYSDATETIMEOFFSET(), N'SISTEMA', 'SYSTEM', 'ALERTA_INASISTENCIA_REGISTRADA', 'AlertaInasistencia', CONVERT(NVARCHAR(36), e.idAlertaNueva), 'SUCCESS',
                   @idCorrelacionDefecto, 'JOB', N'/jobs/alertas-inasistencia', 200,
                   (SELECT idEstudianteGrupo = e.idEstudianteGrupo, tipo = t.codigo, porcentajeInasistencia = e.porcentaje, umbral = e.umbral FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            FROM #culmc_eval e INNER JOIN dbo.uv_tipo_alerta_inasistencia t ON t.id = e.idTipo
            WHERE e.accion = 'NUEVA';
            INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
            SELECT NEWID(), SYSDATETIMEOFFSET(), N'SISTEMA', 'SYSTEM', 'ALERTA_INASISTENCIA_ACTUALIZADA', 'AlertaInasistencia', CONVERT(NVARCHAR(36), e.idAlertaExistente), 'SUCCESS',
                   @idCorrelacionDefecto, 'JOB', N'/jobs/alertas-inasistencia', 200,
                   (SELECT idEstudianteGrupo = e.idEstudianteGrupo, tipo = t.codigo, estadoNuevo = CASE WHEN e.accion = 'SUPERAR' THEN N'SUPERADA' ELSE N'VIGENTE' END, porcentajeInasistencia = e.porcentaje, umbral = e.umbral FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            FROM #culmc_eval e INNER JOIN dbo.uv_tipo_alerta_inasistencia t ON t.id = e.idTipo
            WHERE e.accion IN ('SUPERAR', 'REACTIVAR');
            INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
            SELECT NEWID(), SYSDATETIMEOFFSET(), N'SISTEMA', 'SYSTEM', 'REVISION_CANCELACION_CREADA', 'RevisionCancelacion', CONVERT(NVARCHAR(36), v.idRevision), 'SUCCESS',
                   @idCorrelacionDefecto, 'JOB', N'/jobs/alertas-inasistencia', 200,
                   (SELECT idEstudianteGrupo = v.idEstudianteGrupo, porcentajeInasistencia = v.porcentaje FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            FROM #culmc_rev v;

            -- Novedades (una por alerta creada); principal = la de mayor nivel creada para la matricula
            SET @novedadesJSON = (
                SELECT  idAlerta = e.idAlertaNueva, codigoTipo = t.codigo, nivel = t.nivel,
                        esPrincipal = CAST(CASE WHEN e.nivel = MAX(e.nivel) OVER (PARTITION BY e.idEstudianteGrupo) THEN 1 ELSE 0 END AS BIT),
                        porcentajeInasistencia = e.porcentaje, umbral = e.umbral,
                        umbralPerdida = (SELECT TOP 1 dbo.ufn_umbral_alerta_inasistencia(tp.id) FROM dbo.uv_tipo_alerta_inasistencia tp WHERE tp.creaRevisionCancelacion = 1),
                        horasFalta = e.horasFalta, horasDictadas = e.horasDictadas,
                        idEstudianteGrupo = e.idEstudianteGrupo, idGrupo = g.id, codigoGrupo = g.codigo, nombreGrupo = g.nombre, nombreAsignatura = asig.nombre,
                        tipoPlantillaEstudiante = t.tipoPlantillaEstudiante,
                        [estudiante.idEstudiante] = est.id, [estudiante.idUsuario] = ue.id,
                        [estudiante.nombreCompleto] = CONCAT(LTRIM(RTRIM(CONCAT(ue.primerNombre, N' ', ue.segundoNombre))), N' ', LTRIM(RTRIM(CONCAT(ue.primerApellido, N' ', ue.segundoApellido)))),
                        [estudiante.correo] = ue.correo,
                        [docente.idDocente] = d.id, [docente.idUsuario] = ud.id,
                        [docente.nombreCompleto] = CONCAT(LTRIM(RTRIM(CONCAT(ud.primerNombre, N' ', ud.segundoNombre))), N' ', LTRIM(RTRIM(CONCAT(ud.primerApellido, N' ', ud.segundoApellido)))),
                        [docente.correo] = ud.correo,
                        idRevisionCreada = v.idRevision
                FROM #culmc_eval e
                INNER JOIN dbo.uv_tipo_alerta_inasistencia t ON t.id = e.idTipo
                INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = e.idEstudianteGrupo
                INNER JOIN dbo.uv_estudiante_identidad est ON est.id = eg.idEstudiante
                INNER JOIN dbo.uv_usuario ue ON ue.id = est.idUsuario
                INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo
                INNER JOIN dbo.uv_asignatura asig ON asig.id = g.idAsignatura
                INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                INNER JOIN dbo.uv_usuario ud ON ud.id = d.idUsuario
                LEFT JOIN #culmc_rev v ON v.idEstudianteGrupo = e.idEstudianteGrupo AND v.idAlerta = e.idAlertaNueva
                WHERE e.accion = 'NUEVA'
                ORDER BY e.idEstudianteGrupo, t.nivel
                FOR JSON PATH);
            IF @novedadesJSON IS NULL
            BEGIN
                SET @novedadesJSON = N'[]';
            END

            UPDATE dbo.EvaluacionAlertaGrupo
            SET fechaCorteUtc = @corte, idCorrelacionUltima = @idCorrelacionDefecto, totalEvaluaciones = totalEvaluaciones + 1
            WHERE grupo = @idGrupoDefecto;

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

            SELECT @p1 = CONVERT(NVARCHAR(36), @idGrupoDefecto), @p2 = CONVERT(NVARCHAR(20), @alertasCreadas), @p3 = CONVERT(NVARCHAR(20), @alertasSuperadas + @alertasReactivadas);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'ALR_003', @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END
    END TRY
    BEGIN CATCH
        -- PASO 8: Manejo de errores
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
            ROLLBACK TRANSACTION sp_evaluar_alertas_grupo;
        END

        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        SELECT @alertasCreadas = 0, @alertasSuperadas = 0, @alertasReactivadas = 0, @revisionesCreadas = 0, @novedadesJSON = N'[]';
    END CATCH

    -- PASO 9: Si el error ocurre tras escribir, el rollback anterior ya revirtio los contadores
    IF @estadoResultado = 0
    BEGIN
        SELECT @alertasCreadas = 0, @alertasSuperadas = 0, @alertasReactivadas = 0, @revisionesCreadas = 0, @novedadesJSON = N'[]';
    END

    -- PASO 10: Resultado
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        alertasCreadas          = @alertasCreadas,
        alertasSuperadas        = @alertasSuperadas,
        alertasReactivadas      = @alertasReactivadas,
        revisionesCreadas       = @revisionesCreadas,
        novedadesJSON           = @novedadesJSON;
END;
GO
GO
-- >>> schema/stored-procedures/usp_radicar_solicitud_revision_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_radicar_solicitud_revision_interno  (CULM-001 D.2, HU014/HU015; CONTRACT §3.2, DEC-044 (3))
-- SKILLS-BD lote 2 (2026-11-25): antes usp_internal_radicar_solicitud_revision (renombrado, D3); el cuerpo se corrige en su lote de dominio.
--
-- Nucleo interno COMUN de la radicacion de un reclamo: NO se concede a ningun rol. Lo invocan
-- usp_radicar_solicitud_revision_asistencia_v2 (un solo soporte) y _v3 (de 0 a ARCHIVOS/MAXIMO_SOPORTES_POR_RECLAMO) con
-- parametros OUTPUT, sin INSERT-EXEC (Msg 3915, DEC-036): no emite resultset; el llamador emite el suyo.
--
-- Orden (cada paso solo se evalua si los anteriores pasaron; un rechazo no escribe nada):
--   correlacion -> ejecutor -> RBAC ESTUDIANTE -> estudiante -> propiedad (H-01) -> sesion -> matricula
--   -> reejecucion idempotente por correlacion (algun soporte ya ATTACHED con la MISMA correlacion y del mismo dueno:
--      devuelve la solicitud y el total originales sin escribir)
--   -> PC (reclamo por toma, solo con @idToma; v2 y v3 no lo informan): toma de la sesion (TOM_001), SJC del estudiante en
--      esa toma con cabecera y detalle bloqueados (REV_026) y sin otra solicitud no retirada de la toma (REV_027)
--   -> periodo abierto (VAL-pendientes-john PRU-15: PER_008 si el cierre masivo ya cerro el periodo de la sesion)
--   -> plazo de excusas (usp_validar_plazo_justificacion_interno, D.1: REV_020 / REV_025; por sesion, igual para sus tomas)
--   -> categoria por codigo o por nombre (REV_021)
--   -> JSON valido (arreglo de GUID) y GUID distintos (GEN_002 / REV_024)
--   -> cantidad <= ARCHIVOS/MAXIMO_SOPORTES_POR_RECLAMO (REV_023)
--   -> categoria con requiereSoporte y 0 soportes (REV_022)
--   -> cada soporte WITH (UPDLOCK, HOLDLOCK) en orden de id: dueno = ejecutor y estado ARCHIVO/ESTADO_BORRADOR
--      (inexistente, ajeno, ya vinculado u huerfano => ARC_001 identico, sin revelar el motivo)
--   -> INSERT de la solicitud (categoria y fecha LOCAL de radicacion) -> UPDATE de todos los soportes a ARCHIVO/ESTADO_ADJUNTO
--   -> verificacion por lectura de las N filas.
-- Los estados de soporte y de reclamo salen de parametros (TD-061), no de literales.
-- Ownership transaccional: transaccion propia si @@TRANCOUNT = 0, si no SAVE TRANSACTION (solo se revierte lo escrito).
-- En @estadoResultado = 1 con reejecucion idempotente no se escribe nada.
-- ============================================================================
-- E2E P2 (2026-12-10, migracion 117; el reclamo puede crear la fila dbo.Asistencia de la sesion): PASO 10d rechaza el reclamo sobre una sesion cancelada (REV_031) o que no
-- inicio (REV_032) y, si la sesion tiene tomas, exige la toma (REV_030). Misma firma y mismos resultsets.
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE a la cabecera (entre AS y BEGIN), PASO n, IF con BEGIN/END y lecturas sin bloqueo de
-- estudiante, soportes, toma, sesion, matricula, asistencia, estado y categoria por vistas uv_* (antes, las tablas); las
-- lecturas con UPDLOCK y las escrituras siguen en las tablas.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_radicar_solicitud_revision_interno]
(
    @idEstudiante             UNIQUEIDENTIFIER,
    @idSesion                 UNIQUEIDENTIFIER,
    @categoria                NVARCHAR(50),
    @justificacion            NVARCHAR(MAX),
    @idsArchivoSoporte        NVARCHAR(MAX),
    @idCorrelacion            UNIQUEIDENTIFIER,
    @idUsuarioEjecutor        UNIQUEIDENTIFIER,
    @idSolicitudRevision      UNIQUEIDENTIFIER OUTPUT,
    @totalSoportes            INT              OUTPUT,
    @mensajeUsuarioResultado  NVARCHAR(4000)   OUTPUT,
    @mensajeTecnicoResultado  NVARCHAR(4000)   OUTPUT,
    @estadoResultado          BIT              OUTPUT,
    @idToma                   UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstudianteDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idEstudiante, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio                UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @justificacionDefecto     NVARCHAR(MAX)    = TRIM(@justificacion);
    DECLARE @categoriaDefecto         NVARCHAR(50)     = TRIM(@categoria);
    DECLARE @estadoAdjunto            VARCHAR(10)      = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_ADJUNTO') AS VARCHAR(10));
    DECLARE @estadoBorrador           VARCHAR(10)      = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_BORRADOR') AS VARCHAR(10));
    DECLARE @codigoPendiente          NVARCHAR(5)      = CAST(dbo.ufn_obtener_parametro('RECLAMO', 'ESTADO_PENDIENTE') AS NVARCHAR(5));
    DECLARE @codigoRetirado           NVARCHAR(5)      = CAST(dbo.ufn_obtener_parametro('RECLAMO', 'ESTADO_RETIRADO') AS NVARCHAR(5));
    DECLARE @codigoSinJustaCausa      NVARCHAR(5)      = CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'CODIGO_RAZON_SIN_JUSTA_CAUSA') AS NVARCHAR(5));
    DECLARE @numeroToma               INT;
    DECLARE @codigoRazonToma          NVARCHAR(5);
    DECLARE @solicitudTomaExistente   UNIQUEIDENTIFIER;
    DECLARE @textoNumeroToma          NVARCHAR(20);
    DECLARE @textoIdSesion            NVARCHAR(36);
    DECLARE @totalTomasSesion         INT = 0;
    DECLARE @sesionNoIniciada         BIT;
    DECLARE @codigoRechazoSesion      VARCHAR(20) = NULL;

    DECLARE @idAsistencia         UNIQUEIDENTIFIER;
    DECLARE @idEstudianteGrupo    UNIQUEIDENTIFIER;
    DECLARE @nuevaSolicitudId     UNIQUEIDENTIFIER = NEWID();
    DECLARE @nombreSolicitud      NVARCHAR(50);
    DECLARE @idEstadoPendiente    UNIQUEIDENTIFIER;
    DECLARE @idCategoria          UNIQUEIDENTIFIER;
    DECLARE @nombreCategoria      NVARCHAR(50);
    DECLARE @requiereSoporte      BIT = 0;

    -- Lista de soportes: @ids en el orden recibido; @ordenados sin repetidos y por id (orden fijo de bloqueo)
    DECLARE @ids TABLE (orden INT IDENTITY(1, 1) NOT NULL, id UNIQUEIDENTIFIER NULL);
    DECLARE @ordenados TABLE (pos INT IDENTITY(1, 1) NOT NULL, id UNIQUEIDENTIFIER NOT NULL);
    DECLARE @jsonValido           BIT = 1;
    DECLARE @cantidad             INT = 0;
    DECLARE @distintos            INT = 0;
    DECLARE @maximo               INT;
    DECLARE @pos                  INT = 1;
    DECLARE @idArchivo            UNIQUEIDENTIFIER;
    DECLARE @propietarioSoporte   UNIQUEIDENTIFIER;
    DECLARE @estadoSoporte        VARCHAR(10);
    DECLARE @correlacionAdjuncion UNIQUEIDENTIFIER;
    DECLARE @solicitudSoporte     UNIQUEIDENTIFIER;
    DECLARE @esReintento          BIT = 0;
    DECLARE @fechaLimiteUtc       DATETIME2(7);
    DECLARE @zonaLocal            NVARCHAR(128);
    DECLARE @fechaLocalRadicacion DATE;
    DECLARE @filasActualizadas    INT;
    DECLARE @escrituraRealizada   BIT = 0;
    DECLARE @textoCantidad        NVARCHAR(20);
    DECLARE @textoMaximo          NVARCHAR(20);
    DECLARE @descartado           NVARCHAR(4000);

    DECLARE @conteoTransaccionesInicial INT;
    DECLARE @transaccionPropia    BIT = 0;
    DECLARE @savepointCreado      BIT = 0;
    DECLARE @estadoTransaccionCatch INT;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- PASO 0: inicializacion de las salidas
    SET @idSolicitudRevision     = NULL;
    SET @totalSoportes           = 0;
    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado         = 1;

    BEGIN TRY
        -- PASO 1: Validacion de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio (no nulo, no GUID vacio)
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idUsuarioEjecutorDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Perfil RBAC ESTUDIANTE
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'ES',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Existencia del estudiante
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_estudiante_exista_por_id_interno
                @idEstudiante = @idEstudianteDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: El estudiante debe corresponder al ejecutor autenticado (H-01)
        IF @estadoResultado = 1
           AND NOT EXISTS (
                SELECT 1 FROM dbo.uv_estudiante_identidad e
                WHERE e.id = @idEstudianteDefecto AND e.idUsuario = @idUsuarioEjecutorDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ARC_005',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: Existencia de la sesion
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_exista_por_id_interno
                @idSesion = @idSesionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 7: Matricula: el estudiante pertenece al grupo de la sesion
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_estudiante_pertenece_a_grupo_de_sesion_interno
                @idEstudiante = @idEstudianteDefecto,
                @idSesion = @idSesionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 8: Lista de soportes (arreglo JSON de GUID). Solo se lee aqui; los errores se informan en su turno.
        IF @idsArchivoSoporte IS NOT NULL AND LEN(TRIM(@idsArchivoSoporte)) > 0
        BEGIN
            IF ISJSON(@idsArchivoSoporte) = 1 AND LEFT(LTRIM(@idsArchivoSoporte), 1) = N'['
            BEGIN
                INSERT @ids (id)
                SELECT TRY_CAST(j.[value] AS UNIQUEIDENTIFIER)
                FROM OPENJSON(@idsArchivoSoporte) j
                ORDER BY CAST(j.[key] AS INT);
                IF EXISTS (SELECT 1 FROM OPENJSON(@idsArchivoSoporte) j WHERE j.[type] <> 1)
                   OR EXISTS (SELECT 1 FROM @ids WHERE id IS NULL)
                BEGIN
                    SET @jsonValido = 0;
                END
            END
            ELSE
            BEGIN
                SET @jsonValido = 0;
            END
        END
        SELECT @cantidad = COUNT(*), @distintos = COUNT(DISTINCT id) FROM @ids;

        -- PASO 9: Transaccion propia (o savepoint si el llamador ya tiene una)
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
                SAVE TRANSACTION sp_culm001_d2_radicar;
                SET @savepointCreado = 1;
            END
        END

        -- PASO 10: Reejecucion idempotente por correlacion (antes del plazo: un reintento legitimo tras el vencimiento
        -- devuelve el exito original). Es un soporte ya vinculado con ESTA correlacion y del mismo dueno.
        IF @estadoResultado = 1 AND @jsonValido = 1 AND @cantidad > 0
        BEGIN
            SELECT TOP 1 @solicitudSoporte = a.idSolicitudRevisionAsistencia
            FROM dbo.uv_archivo_soporte_registro a
            INNER JOIN @ids i ON i.id = a.id
            WHERE a.estado = @estadoAdjunto
              AND a.idCorrelacionAdjuncion = @idCorrelacionDefecto
              AND a.idUsuarioPropietario = @idUsuarioEjecutorDefecto
            ORDER BY a.id;
            IF @solicitudSoporte IS NOT NULL
            BEGIN
                SET @esReintento = 1;
                SET @idSolicitudRevision = @solicitudSoporte;
            END
        END

        -- PASO 10b (PC, reclamo por toma): con @idToma la toma debe ser de la sesion (TOM_001), el estudiante debe tener SJC en
        -- ella (REV_026; cabecera y detalle bloqueados) y no debe existir otra solicitud no retirada de la misma toma (REV_027).
        IF @estadoResultado = 1 AND @esReintento = 0 AND @idToma IS NOT NULL
        BEGIN
            SELECT @numeroToma = t.numero FROM dbo.uv_toma_asistencia_registro t WHERE t.id = @idToma AND t.idSesion = @idSesionDefecto;
            IF @numeroToma IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'TOM_001', @p_param1 = @idToma,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                SET @textoNumeroToma = CONVERT(NVARCHAR(20), @numeroToma);
                SELECT TOP 1 @idEstudianteGrupo = eg.id
                FROM dbo.uv_sesion_registro s
                INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.idGrupo = s.idGrupo
                WHERE s.id = @idSesionDefecto AND eg.idEstudiante = @idEstudianteDefecto;

                SELECT TOP 1 @idAsistencia = a.id, @codigoRazonToma = rc.codigo
                FROM dbo.Asistencia a WITH (UPDLOCK, HOLDLOCK)
                LEFT JOIN dbo.DetalleAsistencia d WITH (UPDLOCK, HOLDLOCK) ON d.asistencia = a.id AND d.toma = @idToma
                LEFT JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
                WHERE a.estudianteGrupo = @idEstudianteGrupo AND a.sesion = @idSesionDefecto;

                IF @codigoRazonToma IS NULL OR @codigoRazonToma <> @codigoSinJustaCausa
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'REV_026', @p_param1 = @textoNumeroToma, @p_param2 = @idSesionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @estadoResultado = 0;
                END
                ELSE
                BEGIN
                    SELECT TOP 1 @solicitudTomaExistente = sra.id
                    FROM dbo.SolicitudRevisionAsistencia sra WITH (UPDLOCK, HOLDLOCK)
                    INNER JOIN dbo.uv_estado e ON e.id = sra.estado
                    WHERE sra.asistencia = @idAsistencia AND sra.toma = @idToma AND e.codigo <> @codigoRetirado
                    ORDER BY sra.id;
                    IF @solicitudTomaExistente IS NOT NULL
                    BEGIN
                        EXEC dbo.usp_obtener_mensaje_catalogo
                            @p_codigo = 'REV_027', @p_param1 = @textoNumeroToma, @p_param2 = @solicitudTomaExistente,
                            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                        SET @estadoResultado = 0;
                    END
                END
            END
            IF @estadoResultado = 0
            BEGIN
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

        -- PASO 10c (VAL-pendientes-john PRU-15): un periodo cerrado por el cierre masivo no admite reclamos nuevos (PER_008, antes
        -- del plazo). Como el plazo, no aplica a la reejecucion idempotente de una radicacion ya exitosa.
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            EXEC dbo.usp_validar_periodo_abierto_sesion_interno
                @idSesion = @idSesionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 10d (E2E P2, V2B-157 y V2B-158): el reclamo exige una sesion no cancelada que ya inicio (REV_031, REV_032) y, si la sesion tiene
        -- tomas, la toma reclamada (REV_030). Antes un reclamo sobre una sesion cancelada o futura creaba la solicitud y una fila Asistencia.
        -- Como el plazo, no aplica a la reejecucion idempotente de una radicacion ya exitosa.
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            SET @textoIdSesion = CONVERT(NVARCHAR(36), @idSesionDefecto);
            SELECT @totalTomasSesion = COUNT(1) FROM dbo.uv_toma_asistencia_registro t WHERE t.idSesion = @idSesionDefecto;
            SELECT @sesionNoIniciada = dbo.ufn_sesion_inicio_ya_paso(s.fechaHoraInicio, s.procedenciaTemporal)
            FROM dbo.uv_sesion_registro s WHERE s.id = @idSesionDefecto;

            IF EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesionDefecto)
            BEGIN
                SET @codigoRechazoSesion = 'REV_031';
            END
            ELSE IF @sesionNoIniciada = 0
            BEGIN
                SET @codigoRechazoSesion = 'REV_032';
            END
            ELSE IF @idToma IS NULL AND @totalTomasSesion > 0
            BEGIN
                SET @codigoRechazoSesion = 'REV_030';
            END

            IF @codigoRechazoSesion IS NOT NULL
            BEGIN
                SET @textoNumeroToma = CONVERT(NVARCHAR(20), @totalTomasSesion);
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazoSesion, @p_param1 = @textoIdSesion, @p_param2 = @textoNumeroToma,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 11: Plazo de excusas (D.1). Solo cuando NO es la reejecucion idempotente de una radicacion ya exitosa.
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            EXEC dbo.usp_validar_plazo_justificacion_interno
                @idSesion = @idSesionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @fechaLimiteUtc = @fechaLimiteUtc OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 12: Categoria por codigo o por nombre (el codigo gana si ambos coinciden con filas distintas)
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            SELECT TOP 1 @idCategoria = c.id, @nombreCategoria = c.nombre, @requiereSoporte = c.requiereSoporte
            FROM dbo.uv_categoria_justificacion c
            WHERE c.codigo = @categoriaDefecto OR c.nombre = @categoriaDefecto
            ORDER BY CASE WHEN c.codigo = @categoriaDefecto THEN 0 ELSE 1 END, c.id;
            IF @idCategoria IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'REV_021', @p_param1 = @categoriaDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 13: JSON valido y soportes distintos
        IF @estadoResultado = 1 AND @esReintento = 0 AND @jsonValido = 0
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idsArchivoSoporte',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        IF @estadoResultado = 1 AND @esReintento = 0 AND @cantidad <> @distintos
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_024',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 14: Cantidad maxima de soportes (ARCHIVOS/MAXIMO_SOPORTES_POR_RECLAMO)
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            SET @maximo = dbo.ufn_obtener_parametro_int(NULL, 'ARCHIVOS', 'MAXIMO_SOPORTES_POR_RECLAMO');
            IF @maximo IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_002', @p_param1 = 'ARCHIVOS/MAXIMO_SOPORTES_POR_RECLAMO',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @cantidad > @maximo
            BEGIN
                SET @textoCantidad = CONVERT(NVARCHAR(20), @cantidad);
                SET @textoMaximo = CONVERT(NVARCHAR(20), @maximo);
                -- El mensaje de usuario usa solo {1} (maximo); el tecnico usa {1}=cantidad, {2}=maximo.
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'REV_023', @p_param1 = @textoMaximo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @descartado OUTPUT;
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'REV_023', @p_param1 = @textoCantidad, @p_param2 = @textoMaximo,
                    @mensajeUsuarioResultado = @descartado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 15: Soporte obligatorio segun la categoria (HU014)
        IF @estadoResultado = 1 AND @esReintento = 0 AND @requiereSoporte = 1 AND @cantidad = 0
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_022', @p_param1 = @nombreCategoria,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 16: Bloqueo de cada soporte en orden de id (UPDLOCK, HOLDLOCK serializa radicaciones concurrentes con el mismo fileId)
        IF @estadoResultado = 1 AND @esReintento = 0 AND @cantidad > 0
        BEGIN
            INSERT @ordenados (id) SELECT DISTINCT id FROM @ids ORDER BY id;
            WHILE @pos <= (SELECT COUNT(*) FROM @ordenados) AND @estadoResultado = 1 AND @esReintento = 0
            BEGIN
                SELECT @idArchivo = o.id FROM @ordenados o WHERE o.pos = @pos;
                SET @propietarioSoporte = NULL; SET @estadoSoporte = NULL; SET @correlacionAdjuncion = NULL; SET @solicitudSoporte = NULL;
                SELECT @propietarioSoporte   = a.usuarioPropietario,
                       @estadoSoporte        = a.estado,
                       @correlacionAdjuncion = a.idCorrelacionAdjuncion,
                       @solicitudSoporte     = a.solicitudRevisionAsistencia
                FROM dbo.ArchivoSoporte a WITH (UPDLOCK, HOLDLOCK)
                WHERE a.id = @idArchivo;

                IF @propietarioSoporte IS NULL OR @propietarioSoporte <> @idUsuarioEjecutorDefecto
                BEGIN
                    SET @estadoResultado = 0;
                END
                ELSE IF @estadoSoporte = @estadoAdjunto AND @correlacionAdjuncion = @idCorrelacionDefecto
                BEGIN
                    -- Carrera con la misma solicitud (doble envio): la otra sesion ya confirmo; es una reejecucion
                    SET @esReintento = 1;
                    SET @idSolicitudRevision = @solicitudSoporte;
                END
                ELSE IF @estadoSoporte <> @estadoBorrador
                BEGIN
                    SET @estadoResultado = 0;
                END

                IF @estadoResultado = 0
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'ARC_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                END
                SET @pos += 1;
            END
        END

        -- PASO 17: Creacion de la solicitud y vinculo atomico de los N soportes
        IF @estadoResultado = 1 AND @esReintento = 0
        BEGIN
            SET @zonaLocal = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
            SET @fechaLocalRadicacion = CAST((SYSUTCDATETIME() AT TIME ZONE 'UTC') AT TIME ZONE @zonaLocal AS DATE);

            SELECT TOP 1 @idEstudianteGrupo = eg.id
            FROM dbo.uv_sesion_registro s
            INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.idGrupo = s.idGrupo
            WHERE s.id = @idSesionDefecto AND eg.idEstudiante = @idEstudianteDefecto;

            SELECT TOP 1 @idAsistencia = a.id
            FROM dbo.uv_asistencia_registro a
            WHERE a.idEstudianteGrupo = @idEstudianteGrupo AND a.idSesion = @idSesionDefecto;

            SELECT TOP 1 @idEstadoPendiente = e.id FROM dbo.uv_estado e WHERE e.codigo = @codigoPendiente ORDER BY e.id ASC;
            IF @idEstadoPendiente IS NULL
            BEGIN
                SELECT TOP 1 @idEstadoPendiente = e.id FROM dbo.uv_estado e ORDER BY e.id ASC;
            END

            SET @nombreSolicitud = CONCAT('REC-', UPPER(SUBSTRING(CAST(@nuevaSolicitudId AS VARCHAR(36)), 1, 8)));

            SET @escrituraRealizada = 1;
            IF @idAsistencia IS NULL
            BEGIN
                SET @idAsistencia = NEWID();
                INSERT INTO dbo.Asistencia (id, estudianteGrupo, sesion)
                VALUES (@idAsistencia, @idEstudianteGrupo, @idSesionDefecto);
            END

            INSERT INTO dbo.SolicitudRevisionAsistencia (
                id, nombre, asistencia, fecha, estado,
                justificacionSolicitud, justificacionRespuesta, categoriaJustificacion, toma
            )
            VALUES (
                @nuevaSolicitudId,
                @nombreSolicitud,
                @idAsistencia,
                @fechaLocalRadicacion,
                @idEstadoPendiente,
                CASE WHEN @justificacionDefecto IS NOT NULL AND @justificacionDefecto <> '' THEN @justificacionDefecto ELSE 'Solicitud de revision de asistencia radicada por estudiante.' END,
                '',
                @idCategoria,
                @idToma
            );

            IF @cantidad > 0
            BEGIN
                UPDATE a
                SET estado = @estadoAdjunto,
                    solicitudRevisionAsistencia = @nuevaSolicitudId,
                    fechaAdjuncionUtc = SYSUTCDATETIME(),
                    fechaCambioEstadoUtc = SYSUTCDATETIME(),
                    idCorrelacionAdjuncion = @idCorrelacionDefecto
                FROM dbo.ArchivoSoporte a
                INNER JOIN @ordenados o ON o.id = a.id
                WHERE a.estado = @estadoBorrador
                  AND a.usuarioPropietario = @idUsuarioEjecutorDefecto;
                SET @filasActualizadas = @@ROWCOUNT;

                -- Postcondicion verificada por lectura (no solo @@ROWCOUNT): los N soportes quedaron vinculados a ESTA solicitud.
                IF @filasActualizadas <> @cantidad
                   OR (SELECT COUNT(*) FROM dbo.uv_archivo_soporte_registro a INNER JOIN @ordenados o ON o.id = a.id
                       WHERE a.estado = @estadoAdjunto AND a.idSolicitudRevisionAsistencia = @nuevaSolicitudId) <> @cantidad
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'ARC_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END
            IF @estadoResultado = 1
            BEGIN
                SET @idSolicitudRevision = @nuevaSolicitudId;
            END
        END

        -- PASO 17b: total de soportes y mensaje de exito, o salidas vacias
        IF @estadoResultado = 1
        BEGIN
            SELECT @totalSoportes = COUNT(*) FROM dbo.uv_soporte_reclamo WHERE idSolicitud = @idSolicitudRevision;
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'SolicitudRevisionAsistencia',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END
        ELSE
        BEGIN
            SET @idSolicitudRevision = NULL;
            SET @totalSoportes = 0;
        END

        -- PASO 18: Finalizacion respetando ownership: commit solo si el resultado es exitoso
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
            -- Solo se revierte lo escrito (un rechazo previo a las escrituras no deja nada que deshacer).
            IF XACT_STATE() = 1 AND @estadoResultado = 0 AND @escrituraRealizada = 1
            BEGIN
                ROLLBACK TRANSACTION sp_culm001_d2_radicar;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 19: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_culm001_d2_radicar;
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
        SET @idSolicitudRevision = NULL;
        SET @totalSoportes = 0;
        SET @estadoResultado = 0;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_resolver_revision_cancelacion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_resolver_revision_cancelacion (CULM-001 C.1, HU026C; CONTRACT §2.5.8, SUPUESTO-C-09, O-2, O-13)
--
-- Resolucion de una propuesta de cancelacion por el coordinador competente del programa del estudiante (ufn_revision_cancelacion_resolutores,
-- que excluye al proponente). DEC-065 (1): el decano no resuelve (RCN_016, sin cambios); solo consulta y audita. APROBAR => la matricula pasa a CI (MATRICULA/
-- ESTADO_CANCELADA_INASISTENCIA) y queda fuera de todo registro; RECHAZAR => sigue activa. Una revision ajena es indistinguible de
-- una inexistente (RCN_001). Nadie resuelve su propia propuesta (RCN_014). Idempotente para quien pida lo mismo (RCN_011).
-- Salida: tupla + idRevision, codigoEstadoAnterior, codigoEstadoNuevo, codigoDecision, sinCambios, cambioMatricula, idGrupo,
-- idEstudianteGrupo, idEstudiante, idPrograma, codigoPerfilResolucion, porcentajeActual, tipoPlantillaNotificacion.
-- Bloqueos: RevisionCancelacion -> EstudianteGrupo.
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): PASO n, IF con BEGIN/END, IIF en lugar de ISNULL y lecturas sin bloqueo por vistas uv_* (antes,
-- las tablas). Las lecturas con UPDLOCK, HOLDLOCK (RevisionCancelacion, EstudianteGrupo) y las escrituras siguen en las tablas.
-- Mismo resultado.
-- E2E P3 N10: sin INSERT en AuditoriaEvento; la auditoria de la resolucion la registra el controlador (@AuditableOperation RESOLVER_REVISION_CANCELACION), como las demas operaciones; antes quedaba doble.
CREATE OR ALTER PROCEDURE [dbo].[usp_resolver_revision_cancelacion]
(
    @idRevision        UNIQUEIDENTIFIER,
    @codigoDecision    NVARCHAR(20),
    @motivo            NVARCHAR(MAX),
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idRevisionDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idRevision, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @decision                 NVARCHAR(20)     = UPPER(TRIM(@codigoDecision));
    DECLARE @motivoLimpio             NVARCHAR(MAX)    = TRIM(@motivo);
    DECLARE @codigoInscrita           NVARCHAR(10)     = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoCancelada          NVARCHAR(10)     = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @motivoMin INT = TRY_CAST(CAST(dbo.ufn_obtener_parametro('REVISION_CANCELACION', 'MOTIVO_LONGITUD_MINIMA') AS NVARCHAR(20)) AS INT);
    DECLARE @motivoMax INT = TRY_CAST(CAST(dbo.ufn_obtener_parametro('REVISION_CANCELACION', 'MOTIVO_LONGITUD_MAXIMA') AS NVARCHAR(20)) AS INT);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @err VARCHAR(20) = NULL, @e1 NVARCHAR(500), @e2 NVARCHAR(500), @e3 NVARCHAR(500);
    DECLARE @codigoMensajeOk VARCHAR(100), @p1ok NVARCHAR(500), @p2ok NVARCHAR(500);

    DECLARE @idEstadoActual UNIQUEIDENTIFIER, @codigoEstadoActual NVARCHAR(20), @nombreEstadoActual NVARCHAR(60), @usuarioProponente UNIQUEIDENTIFIER;
    DECLARE @idEstudianteGrupo UNIQUEIDENTIFIER, @idGrupo UNIQUEIDENTIFIER, @idEstudiante UNIQUEIDENTIFIER, @codigoMatricula NVARCHAR(50);
    DECLARE @perfilEjecutor NVARCHAR(20), @idPrograma UNIQUEIDENTIFIER;
    DECLARE @codigoPerfilRbac NVARCHAR(50);
    DECLARE @idTransicion UNIQUEIDENTIFIER, @idEstadoDestino UNIQUEIDENTIFIER, @codigoEstadoDestino NVARCHAR(20), @exigeUmbral BIT, @cancela BIT = 0;
    DECLARE @codigoMensajeTransicion VARCHAR(100), @plantilla VARCHAR(60);
    DECLARE @porcentaje DECIMAL(5,2), @umbral DECIMAL(5,2);
    DECLARE @estadoMatriculaActualId UNIQUEIDENTIFIER, @estadoCanceladaId UNIQUEIDENTIFIER;
    DECLARE @sinCambios BIT = 0, @cambioMatricula BIT = 0;
    DECLARE @ahora DATETIME2(3);
    DECLARE @codigoEstadoAnteriorOut NVARCHAR(20), @codigoEstadoNuevoOut NVARCHAR(20);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- PASO 1: Longitudes del motivo: 10 y 500 por defecto, maximo 1000
    SET @motivoMin = CASE WHEN @motivoMin IS NULL THEN 10 ELSE @motivoMin END;
    SET @motivoMax = CASE WHEN @motivoMax IS NULL THEN 500 ELSE @motivoMax END;
    SET @motivoMax = CASE WHEN @motivoMax > 1000 THEN 1000 ELSE @motivoMax END;
    BEGIN TRY
        -- PASO 2: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 3: Validar parametros obligatorios (GEN_002)
        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idRevision IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/idRevision',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Validar decision (RCN_002) y motivo (RCN_003)
        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_transicion_revision_cancelacion t WHERE t.codigoDecision = @decision AND t.esDecisionResolutor = 1)
        BEGIN
            SELECT @err = 'RCN_002', @e1 = @decision;
        END
        IF @estadoResultado = 1 AND @err IS NULL AND (@motivoLimpio IS NULL OR LEN(@motivoLimpio) < @motivoMin OR LEN(@motivoLimpio) > @motivoMax)
        BEGIN
            SELECT @err = 'RCN_003', @e1 = CONVERT(NVARCHAR(20), @motivoMin), @e2 = CONVERT(NVARCHAR(20), @motivoMax);
        END

        IF @estadoResultado = 1 AND @err IS NULL
        BEGIN
            -- PASO 5: Transaccion propia o punto de guardado
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_resolver_revision;
                SET @savepointCreado = 1;
            END

            -- PASO 6: Bloquear la revision (RCN_001; el proponente no resuelve: RCN_014)
            SELECT @idEstadoActual = r.estado, @idEstudianteGrupo = r.estudianteGrupo, @usuarioProponente = r.usuarioDecisionDocente
            FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK)
            WHERE r.id = @idRevisionDefecto;

            IF @idEstadoActual IS NULL
            BEGIN
                SELECT @err = 'RCN_001', @e1 = CONVERT(NVARCHAR(36), @idRevisionDefecto), @e2 = CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto);
            END
            ELSE IF @usuarioProponente IS NOT NULL AND @usuarioProponente = @idUsuarioEjecutorDefecto
            BEGIN
                SELECT @err = 'RCN_014', @e1 = CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto), @e2 = CONVERT(NVARCHAR(36), @idRevisionDefecto);
            END
            ELSE
            BEGIN
                -- PASO 7: Resolutor vigente y su perfil (RCN_016 decano, RCN_001 ajeno)
                SELECT f.idUsuario, f.codigoPerfil, f.idPrograma INTO #culmc_res
                FROM dbo.ufn_revision_cancelacion_resolutores(@idEstudianteGrupo, @usuarioProponente) f;
                SELECT TOP 1 @perfilEjecutor = x.codigoPerfil FROM #culmc_res x WHERE x.idUsuario = @idUsuarioEjecutorDefecto;
                IF @perfilEjecutor IS NULL AND EXISTS (SELECT 1 FROM dbo.uv_decano_rol d WHERE d.idUsuario = @idUsuarioEjecutorDefecto AND d.estaActivoRolDecano = 1)
                BEGIN
                    SELECT @err = 'RCN_016', @e1 = CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto), @e2 = CONVERT(NVARCHAR(36), @idRevisionDefecto);
                END
                ELSE IF @perfilEjecutor IS NULL
                BEGIN
                    SELECT @err = 'RCN_001', @e1 = CONVERT(NVARCHAR(36), @idRevisionDefecto), @e2 = CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto);
                END
                ELSE
                BEGIN
                    -- DEUDA-001 P2 / TD-115 (auditoria I-4): ufn_revision_cancelacion_resolutores devuelve el NOMBRE del perfil (valor que se audita
                    -- en la revision) y solo produce coordinadores titulares (DEC-065: sin escalamiento al decano); el validador RBAC pide
                    -- Perfil.codigo, que sale del parametro PERFIL/CODIGO_COORDINADOR, no de Perfil.nombre.
                    SET @codigoPerfilRbac = CAST(dbo.ufn_obtener_parametro('PERFIL', 'CODIGO_COORDINADOR') AS NVARCHAR(50));
                    EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                        @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = @codigoPerfilRbac, @idCorrelacion = @idCorrelacionDefecto,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;
                END
            END

            IF @err IS NULL AND @estadoResultado = 1
            BEGIN
                -- PASO 8: Estado, matricula, porcentaje, umbral y programa del resolutor
                SELECT @codigoEstadoActual = es.codigo, @nombreEstadoActual = es.nombre FROM dbo.uv_estado_revision_cancelacion es WHERE es.id = @idEstadoActual;
                SELECT @idGrupo = eg.idGrupo, @idEstudiante = eg.idEstudiante, @codigoMatricula = ee.codigo
                FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_estado_estudiante_grupo ee ON ee.id = eg.idEstado WHERE eg.id = @idEstudianteGrupo;
                SELECT @porcentaje = rs.porcentajeInasistencia FROM dbo.uv_resumen_asistencia_estudiante_grupo rs WHERE rs.idEstudianteGrupo = @idEstudianteGrupo;
                SELECT TOP 1 @umbral = dbo.ufn_umbral_alerta_inasistencia(t.id) FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1;
                SELECT TOP 1 @idPrograma = x.idPrograma FROM #culmc_res x INNER JOIN dbo.uv_programa p ON p.id = x.idPrograma
                WHERE x.idUsuario = @idUsuarioEjecutorDefecto ORDER BY p.nombrePrograma, p.id;
                SET @ahora = CAST(SYSUTCDATETIME() AS DATETIME2(3));

                -- PASO 9: Idempotencia o transicion del catalogo (RCN_004, RCN_005, RCN_006)
                -- Idempotencia: quien pida lo mismo que ya quedo registrado (sea quien sea el que resolvio antes)
                IF EXISTS (SELECT 1 FROM dbo.uv_transicion_revision_cancelacion t WHERE t.codigoDecision = @decision AND t.esDecisionResolutor = 1 AND t.idEstadoDestino = @idEstadoActual)
                BEGIN
                    SET @sinCambios = 1;
                    SELECT @codigoMensajeOk = 'RCN_011', @p1ok = CONVERT(NVARCHAR(36), @idRevisionDefecto), @p2ok = @codigoEstadoActual;
                END
                ELSE
                BEGIN
                    SELECT @idTransicion = t.id, @idEstadoDestino = t.idEstadoDestino, @exigeUmbral = t.exigeUmbralPerdida, @codigoMensajeTransicion = t.codigoMensajeExito,
                           @plantilla = t.tipoPlantillaNotificacion
                    FROM dbo.uv_transicion_revision_cancelacion t
                    WHERE t.idEstadoOrigen = @idEstadoActual AND t.codigoDecision = @decision AND t.esDecisionResolutor = 1;
                    IF @idTransicion IS NULL
                    BEGIN
                        SELECT @err = 'RCN_004', @e1 = @nombreEstadoActual, @e2 = @decision;
                    END
                    ELSE IF @codigoMatricula <> @codigoInscrita
                    BEGIN
                        SELECT @err = 'RCN_005', @e1 = CONVERT(NVARCHAR(36), @idEstudianteGrupo), @e2 = @codigoMatricula;
                    END
                    ELSE IF @exigeUmbral = 1 AND (@porcentaje IS NULL OR @umbral IS NULL OR @porcentaje < @umbral)
                    BEGIN
                        SELECT @err = 'RCN_006', @e1 = CONVERT(NVARCHAR(20), @porcentaje), @e2 = CONVERT(NVARCHAR(20), @umbral);
                    END
                    ELSE
                    BEGIN
                        -- PASO 10: Cancelar la matricula si el estado destino lo exige (bloqueo de EstudianteGrupo)
                        SELECT @cancela = es.cancelaMatricula, @codigoEstadoDestino = es.codigo FROM dbo.uv_estado_revision_cancelacion es WHERE es.id = @idEstadoDestino;
                        IF @cancela = 1
                        BEGIN
                            SELECT @estadoCanceladaId = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoCancelada;
                            IF @estadoCanceladaId IS NULL
                            BEGIN
                                THROW 52702, 'DBCODE=CAT_007|CULM001_C_CATALOGO_INCONSISTENTE: falta el estado de matricula cancelada por inasistencia.', 1;
                            END
                            SELECT @estadoMatriculaActualId = eg.estado FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK) WHERE eg.id = @idEstudianteGrupo;
                            IF NOT EXISTS (SELECT 1 FROM dbo.uv_estado_estudiante_grupo WHERE id = @estadoMatriculaActualId AND codigo = @codigoInscrita)
                            BEGIN
                                SELECT @err = 'RCN_005', @e1 = CONVERT(NVARCHAR(36), @idEstudianteGrupo), @e2 = (SELECT codigo FROM dbo.uv_estado_estudiante_grupo WHERE id = @estadoMatriculaActualId);
                            END
                            ELSE
                            BEGIN
                                UPDATE dbo.EstudianteGrupo SET estado = @estadoCanceladaId WHERE id = @idEstudianteGrupo;
                                SET @cambioMatricula = 1;
                            END
                        END
                        -- PASO 11: Aplicar la resolucion: revision, historial y auditoria
                        IF @err IS NULL
                        BEGIN
                            IF @codigoEstadoDestino IS NULL
                            BEGIN
                                SELECT @codigoEstadoDestino = codigo FROM dbo.uv_estado_revision_cancelacion WHERE id = @idEstadoDestino;
                            END
                            UPDATE dbo.RevisionCancelacion
                            SET estado = @idEstadoDestino, codigoDecisionResolucion = @decision, motivoResolucion = @motivoLimpio, usuarioResolucion = @idUsuarioEjecutorDefecto,
                                codigoPerfilResolucion = @perfilEjecutor, programaResolucion = @idPrograma, porcentajeResolucion = @porcentaje, fechaResolucionUtc = @ahora,
                                estadoMatriculaAnterior = CASE WHEN @cambioMatricula = 1 THEN @estadoMatriculaActualId ELSE estadoMatriculaAnterior END,
                                fechaActualizacionUtc = @ahora
                            WHERE id = @idRevisionDefecto;

                            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor,
                                codigoPerfilResolutor, porcentajeInasistencia, fechaUtc, idCorrelacion)
                            VALUES (NEWID(), @idRevisionDefecto, @idEstadoActual, @idEstadoDestino, @decision, @motivoLimpio, @idUsuarioEjecutorDefecto, @perfilEjecutor,
                                    @perfilEjecutor, @porcentaje, @ahora, @idCorrelacionDefecto);

                            SELECT @codigoMensajeOk = @codigoMensajeTransicion, @p1ok = CONVERT(NVARCHAR(36), @idRevisionDefecto), @p2ok = CONVERT(NVARCHAR(36), @idEstudianteGrupo);
                        END
                    END
                END
            END

            -- PASO 12: Confirmar o liberar la transaccion
            IF @err IS NULL AND @estadoResultado = 1
            BEGIN
                SELECT @codigoEstadoAnteriorOut = @codigoEstadoActual, @codigoEstadoNuevoOut = CASE WHEN @sinCambios = 1 THEN @codigoEstadoActual ELSE @codigoEstadoDestino END;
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
            ELSE
            BEGIN
                -- Todas las validaciones preceden a las escrituras: aqui no hay nada que revertir. Se libera con COMMIT (y sin ROLLBACK)
                -- para que el SP tambien funcione dentro de INSERT ... EXEC.
                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END
            END
        END

        -- PASO 13: Mensaje de rechazo o de exito
        IF @err IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = @err, @p_param1 = @e1, @p_param2 = @e2, @p_param3 = @e3,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        ELSE IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = @codigoMensajeOk, @p_param1 = @p1ok, @p_param2 = @p2ok,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END
    END TRY
    BEGIN CATCH
        -- PASO 14: Error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_resolver_revision;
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

    -- PASO 15: Resultado
    SELECT
        idCorrelacion             = @idCorrelacionDefecto,
        mensajeUsuarioResultado   = @mensajeUsuarioResultado,
        mensajeTecnicoResultado   = @mensajeTecnicoResultado,
        estadoResultado           = @estadoResultado,
        idRevision                = CASE WHEN @estadoResultado = 1 THEN @idRevisionDefecto ELSE NULL END,
        codigoEstadoAnterior      = CASE WHEN @estadoResultado = 1 THEN @codigoEstadoAnteriorOut ELSE NULL END,
        codigoEstadoNuevo         = CASE WHEN @estadoResultado = 1 THEN @codigoEstadoNuevoOut ELSE NULL END,
        codigoDecision            = CASE WHEN @estadoResultado = 1 THEN @decision ELSE NULL END,
        sinCambios                = CASE WHEN @estadoResultado = 1 THEN @sinCambios ELSE NULL END,
        cambioMatricula           = CASE WHEN @estadoResultado = 1 THEN @cambioMatricula ELSE NULL END,
        idGrupo                   = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        idEstudianteGrupo         = CASE WHEN @estadoResultado = 1 THEN @idEstudianteGrupo ELSE NULL END,
        idEstudiante              = CASE WHEN @estadoResultado = 1 THEN @idEstudiante ELSE NULL END,
        idPrograma                = CASE WHEN @estadoResultado = 1 THEN @idPrograma ELSE NULL END,
        codigoPerfilResolucion    = CASE WHEN @estadoResultado = 1 THEN @perfilEjecutor ELSE NULL END,
        porcentajeActual          = CASE WHEN @estadoResultado = 1 THEN @porcentaje ELSE NULL END,
        tipoPlantillaNotificacion = CASE WHEN @estadoResultado = 1 AND @sinCambios = 0 THEN @plantilla ELSE NULL END;
END;
GO
GO
