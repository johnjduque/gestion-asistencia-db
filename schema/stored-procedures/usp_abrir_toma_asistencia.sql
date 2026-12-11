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
