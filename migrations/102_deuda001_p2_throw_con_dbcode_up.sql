-- ============================================================================
-- MIGRACION UP 102: THROW de catalogo inconsistente con DBCODE (DEUDA-001 P2: TD-007 c)
--   Los diez THROW 52xxx con texto libre llevan DBCODE=CAT_001..CAT_008, SES_032 y SES_033 (mensajes sembrados en la migracion 100).
--   Los bloques de objetos son copia literal de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 102 UP: THROW de catalogo inconsistente con DBCODE (DEUDA-001 P2: TD-007 c)';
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
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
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
                        SELECT @numeroAnterior = t.numero, @idGrupo = s.idGrupo
                        FROM dbo.uv_toma_asistencia_registro t INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
                        WHERE t.id = @idTomaAbierta;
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
-- >>> schema/stored-procedures/usp_cerrar_toma_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_cerrar_toma_interno (ATA D9, HU175; ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS I.1) - NUCLEO, no se concede EXECUTE.
-- SKILLS-BD lote 2 (2026-11-25): antes usp_internal_cerrar_toma (renombrado, D3); triplete OUTPUT, TRY/CATCH con SYS_001.
--
-- Cierra UNA toma abierta que el llamador ya tiene bloqueada (Sesion -> TomaAsistencia): cierra el token QR activo; con
-- @marcarAusentes = 1 (NULL => ModoTomaAsistencia.marcaAusentesAlCerrar) y la ventana con margen de la sesion todavia abierta, marca
-- SJC a las matriculas activas sin detalle (usp_marcar_ausentes_toma_interno); pone estado CERRADA, fechaCierreUtc (nunca antes de la
-- apertura), idCorrelacionCierre y totalAusentesMarcados. Devuelve por OUTPUT el total marcado y la fecha de cierre guardada.
-- No abre transaccion ni valida titularidad ni si ya estaba cerrada: lo hace el llamador (usp_cerrar_toma_asistencia,
-- usp_abrir_toma_asistencia). Un error (incluido un catalogo sin estado CERRADA) devuelve @estadoResultado = 0 con SYS_001 y el
-- llamador lo relanza a su CATCH; si condeno la transaccion del llamador, el CATCH relanza el error original.
-- La lectura de la toma va a la tabla con UPDLOCK/HOLDLOCK: la fila ya la bloqueo el llamador.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_cerrar_toma_interno]
(
    @idToma                  UNIQUEIDENTIFIER,
    @idSesion                UNIQUEIDENTIFIER,
    @idGrupo                 UNIQUEIDENTIFIER,
    @marcarAusentes          BIT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @totalAusentesMarcados   INT OUTPUT,
    @fechaCierreUtc          DATETIME2(0) OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstadoCerrada      UNIQUEIDENTIFIER;
    DECLARE @marcaPorModo         BIT;
    DECLARE @marcar               BIT;
    DECLARE @ventanaAbierta       BIT;
    DECLARE @fechaCierre          DATETIME2(0);
    DECLARE @mensajeErrorInterno  NVARCHAR(2048);
BEGIN
    SET NOCOUNT ON;

    -- PASO 1: respuesta inicial
    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;
    SET @totalAusentesMarcados = 0;

    BEGIN TRY
        -- PASO 2: estado CERRADA, modo de la toma, ventana de la sesion y hora de cierre
        SELECT @idEstadoCerrada = e.id FROM dbo.uv_estado_toma_asistencia e WHERE e.estaAbierta = 0;
        SELECT @marcaPorModo = m.marcaAusentesAlCerrar
        FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK)
        INNER JOIN dbo.uv_modo_toma_asistencia m ON m.id = t.modo
        WHERE t.id = @idToma;
        SET @marcar = IIF(@marcarAusentes IS NULL, @marcaPorModo, @marcarAusentes);
        SELECT @ventanaAbierta = v.ventanaAbierta FROM dbo.uv_sesion_estado v WHERE v.idSesion = @idSesion;
        SET @fechaCierre = SYSUTCDATETIME();

        IF @idEstadoCerrada IS NULL
        BEGIN
            THROW 52511, 'DBCODE=CAT_002|CULM001_B2_CATALOGO_INCONSISTENTE: falta EstadoTomaAsistencia(estaAbierta = 0).', 1;
        END

        -- PASO 3: cierre del token QR activo
        UPDATE dbo.TokenAsistenciaToma SET fechaCierreUtc = @fechaCierre
        WHERE toma = @idToma AND fechaCierreUtc IS NULL;

        -- PASO 4: ausentes (SJC) si corresponde y la ventana sigue abierta
        IF @marcar = 1 AND @ventanaAbierta = 1
        BEGIN
            EXEC dbo.usp_marcar_ausentes_toma_interno
                @idToma = @idToma, @idSesion = @idSesion, @idGrupo = @idGrupo,
                @fechaRegistroUtc = @fechaCierre, @idCorrelacion = @idCorrelacionDefecto,
                @totalMarcados = @totalAusentesMarcados OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 0
            BEGIN
                SET @mensajeErrorInterno = LEFT(@mensajeTecnicoResultado, 2048);
                THROW 52521, @mensajeErrorInterno, 1;
            END
        END

        -- PASO 5: cierre de la toma
        UPDATE dbo.TomaAsistencia
        SET estado = @idEstadoCerrada,
            fechaCierreUtc = IIF(@fechaCierre < fechaAperturaUtc, fechaAperturaUtc, @fechaCierre),
            totalAusentesMarcados = @totalAusentesMarcados,
            idCorrelacionCierre = @idCorrelacion
        WHERE id = @idToma;

        SELECT @fechaCierreUtc = t.fechaCierreUtc FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK) WHERE t.id = @idToma;
    END TRY
    BEGIN CATCH
        -- PASO 6: error. Sin transaccion propia: la revierte el llamador
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        -- Transaccion del llamador condenada: se relanza el error original a su CATCH (mismo comportamiento que antes del lote 2)
        IF XACT_STATE() = -1
        BEGIN
            THROW;
        END
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_cerrar_tomas_vencidas.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_cerrar_tomas_vencidas (CULM-001 B.2; CONTRACT §2.8.2, §3.5, [SUPUESTO-B-09])
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION. Job del servidor (sin usuario, como usp_rotar_token_matricula_automatico).
-- Resultset: una fila por toma cerrada en esta pasada: idToma, idSesion, idGrupo, totalAusentesMarcados.
--
-- Cierra las tomas ABIERTAS cuya sesion ya cumplio SYSUTCDATETIME() >= fin + ASISTENCIA/MARGEN_RETARDO_MINUTOS o esta
-- cancelada (maximo TOMA_ASISTENCIA/LOTE_CIERRE_AUTOMATICO por pasada). Una transaccion por toma con el orden de bloqueos
-- Sesion -> TomaAsistencia; la toma se vuelve a leer bloqueada y, si otra instancia (o el docente) ya la cerro, se omite:
-- dos pasadas concurrentes nunca cierran la misma toma dos veces. Si el modo marca ausentes (y la sesion no esta cancelada)
-- inserta SJC a los activos sin registro ANTES de cerrar (permitido aunque la ventana vencio: es el cierre automatico).
-- Un error en una toma no deshace las anteriores: se revierte solo esa toma (no aparece en el resultset y la siguiente pasada la
-- vuelve a intentar) y la pasada sigue con la siguiente. El CATCH arma SYS_001 por la regla de manejo de errores, pero el job no
-- devuelve ni registra ese detalle (igual que antes del lote 2; SKILLS-BD lote 16 corrige este comentario).
-- SKILLS-BD lote 2 (2026-11-25): DECLARE en la cabecera, PASO n, SYS_001 en el CATCH y usp_marcar_ausentes_toma_interno (triplete).
-- Lecturas a la tabla con bloqueo (excepcion de lecturas con bloqueo): la seleccion de candidatas (PASO 2) conserva su consulta con
-- READPAST sobre TomaAsistencia para no esperar tomas que otra instancia o el docente tiene bloqueadas (una vista no admite la
-- pista sobre la fila fisica), y la toma y la sesion se releen con UPDLOCK/HOLDLOCK antes de cerrar.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_cerrar_tomas_vencidas]
(
    @idCorrelacion UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @margenMinutos   INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @lote            INT = dbo.ufn_obtener_parametro_int(NULL, 'TOMA_ASISTENCIA', 'LOTE_CIERRE_AUTOMATICO');
    DECLARE @idEstadoCerrada UNIQUEIDENTIFIER;
    DECLARE @ahora           DATETIME2 = SYSUTCDATETIME();

    DECLARE @candidatas TABLE (n INT IDENTITY(1,1) PRIMARY KEY, idToma UNIQUEIDENTIFIER, idSesion UNIQUEIDENTIFIER, idGrupo UNIQUEIDENTIFIER);
    DECLARE @cerradas TABLE (idToma UNIQUEIDENTIFIER, idSesion UNIQUEIDENTIFIER, idGrupo UNIQUEIDENTIFIER, totalAusentesMarcados INT);
    DECLARE @i INT = 1;
    DECLARE @total INT;
    DECLARE @idToma UNIQUEIDENTIFIER;
    DECLARE @idSesion UNIQUEIDENTIFIER;
    DECLARE @idGrupo UNIQUEIDENTIFIER;
    DECLARE @abierta BIT;
    DECLARE @marcaPorModo BIT;
    DECLARE @cancelada BIT;
    DECLARE @marcados INT;
    DECLARE @fechaCierre DATETIME2(0);
    DECLARE @transaccionPropia BIT;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- PASO 1: parametros del job y estado CERRADA
    SET @margenMinutos = IIF(@margenMinutos IS NULL OR @margenMinutos < 0, 0, @margenMinutos);
    SET @lote = IIF(@lote IS NULL OR @lote < 1, 200, @lote);
    SELECT @idEstadoCerrada = e.id FROM dbo.uv_estado_toma_asistencia e WHERE e.estaAbierta = 0;
    IF @idEstadoCerrada IS NULL
    BEGIN
        THROW 52512, 'DBCODE=CAT_003|CULM001_B2_CATALOGO_INCONSISTENTE: falta EstadoTomaAsistencia(estaAbierta = 0).', 1;
    END

    -- PASO 2: candidatas (abiertas con la ventana vencida o la sesion cancelada), sin esperar filas bloqueadas
    INSERT INTO @candidatas (idToma, idSesion, idGrupo)
    SELECT TOP (@lote) t.id, t.sesion, s.grupo
    FROM dbo.TomaAsistencia t WITH (READPAST)
    INNER JOIN dbo.Sesion s ON s.id = t.sesion
    WHERE t.fechaCierreUtc IS NULL
      AND (@ahora >= DATEADD(MINUTE, @margenMinutos, s.fechaHoraFin)
           OR EXISTS (SELECT 1 FROM dbo.SesionCancelacion sc WHERE sc.sesion = t.sesion))
    ORDER BY t.fechaAperturaUtc ASC, t.id ASC;
    SET @total = @@ROWCOUNT;

    -- PASO 3: una transaccion (o savepoint) por toma
    WHILE @i <= @total
    BEGIN
        SELECT @idToma = idToma, @idSesion = idSesion, @idGrupo = idGrupo FROM @candidatas WHERE n = @i;
        SET @transaccionPropia = 0;
        SET @estadoResultado = 1;
        BEGIN TRY
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_cerrar_tomas_vencidas;
            END

            -- PASO 3.1: bloqueos Sesion -> TomaAsistencia y relectura de la toma
            SELECT @idGrupo = s.grupo FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK) WHERE s.id = @idSesion;
            SET @abierta = 0;
            SELECT @abierta = IIF(t.fechaCierreUtc IS NULL, 1, 0), @marcaPorModo = m.marcaAusentesAlCerrar
            FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_modo_toma_asistencia m ON m.id = t.modo
            WHERE t.id = @idToma;

            -- PASO 3.2: cierre (otra instancia o el docente pudo cerrarla ya: se omite)
            IF @abierta = 1
            BEGIN
                -- SKILLS-BD lote 16: misma regla que antes del lote 2 (EXISTS sobre la cancelacion), por la vista fina de SesionCancelacion
                SET @cancelada = IIF(EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesion), 1, 0);
                SET @fechaCierre = SYSUTCDATETIME();
                SET @marcados = 0;

                UPDATE dbo.TokenAsistenciaToma SET fechaCierreUtc = @fechaCierre WHERE toma = @idToma AND fechaCierreUtc IS NULL;

                IF @marcaPorModo = 1 AND @cancelada = 0
                BEGIN
                    EXEC dbo.usp_marcar_ausentes_toma_interno
                        @idToma = @idToma, @idSesion = @idSesion, @idGrupo = @idGrupo,
                        @fechaRegistroUtc = @fechaCierre, @idCorrelacion = @idCorrelacionDefecto,
                        @totalMarcados = @marcados OUTPUT,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                        @estadoResultado = @estadoResultado OUTPUT;

                    IF @estadoResultado = 0
                    BEGIN
                        SET @mensajeErrorInterno = LEFT(@mensajeTecnicoResultado, 2048);
                        THROW 52523, @mensajeErrorInterno, 1;
                    END
                END

                UPDATE dbo.TomaAsistencia
                SET estado = @idEstadoCerrada,
                    fechaCierreUtc = IIF(@fechaCierre < fechaAperturaUtc, fechaAperturaUtc, @fechaCierre),
                    totalAusentesMarcados = @marcados,
                    idCorrelacionCierre = @idCorrelacionDefecto
                WHERE id = @idToma;

                INSERT INTO @cerradas (idToma, idSesion, idGrupo, totalAusentesMarcados) VALUES (@idToma, @idSesion, @idGrupo, @marcados);
            END

            IF @transaccionPropia = 1
            BEGIN
                COMMIT TRANSACTION;
            END
        END TRY
        BEGIN CATCH
            -- PASO 3.3: error en esta toma: se revierte solo ella y se registra el detalle (SYS_001)
            SET @estadoTransaccionCatch = XACT_STATE();
            IF @transaccionPropia = 1 AND @estadoTransaccionCatch <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
            ELSE IF @transaccionPropia = 0 AND @estadoTransaccionCatch = 1
            BEGIN
                ROLLBACK TRANSACTION sp_cerrar_tomas_vencidas;
            END
            ELSE IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
            BEGIN
                THROW;
            END

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SYS_001',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END CATCH;
        SET @i += 1;
    END

    -- PASO 4: resultset del job (una fila por toma cerrada en esta pasada)
    SELECT idToma, idSesion, idGrupo, totalAusentesMarcados FROM @cerradas;
END;
GO
-- >>> schema/stored-procedures/usp_marcar_ausentes_toma_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_ausentes_toma_interno (CULM-001 B.2; CONTRACT §2.8.2, DEC-013) - NUCLEO, no se concede EXECUTE.
-- SKILLS-BD lote 2 (2026-11-25): antes usp_internal_marcar_ausentes_toma (renombrado, D3); triplete OUTPUT, TRY/CATCH con SYS_001.
--
-- Inserta, en conjunto (sin iterar estudiante por estudiante), un detalle SJC en la toma para cada matricula ACTIVA
-- (MATRICULA/ESTADO_INSCRITA) del grupo que no tiene detalle en ella; crea antes la cabecera Asistencia que falte.
-- registradoPorEstudiante = 0 y fechaRegistroUtc = @fechaRegistroUtc (= fechaCierreUtc de la toma: asi uv_faltantes_toma
-- reconoce el SJC marcado al cerrar). Nunca sobrescribe un detalle existente. No abre transaccion: la del llamador, que ya
-- tiene bloqueadas la sesion y la toma. Codigo desde dbo.seq_detalle_asistencia_codigo.
-- Las lecturas que bloquean (las mismas que antes del lote 2: matriculas y cabeceras del PASO 3 y el detalle del PASO 4) van a la
-- tabla con UPDLOCK/HOLDLOCK (excepcion de lecturas con bloqueo). Las del PASO 4 que nunca bloquearon se leen por vistas finas
-- (SKILLS-BD lote 16: no se agregan bloqueos nuevos al cierre de la toma). Los catalogos se leen por sus vistas.
-- Un error devuelve @estadoResultado = 0 con SYS_001 (el llamador lo relanza a su CATCH); si condeno la transaccion del llamador,
-- el CATCH relanza el error original.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_ausentes_toma_interno]
(
    @idToma                  UNIQUEIDENTIFIER,
    @idSesion                UNIQUEIDENTIFIER,
    @idGrupo                 UNIQUEIDENTIFIER,
    @fechaRegistroUtc        DATETIME2(0),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @totalMarcados           INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoActiva NVARCHAR(10);
    DECLARE @codigoSjc    NVARCHAR(10);
    DECLARE @idRazonSjc   UNIQUEIDENTIFIER;
BEGIN
    SET NOCOUNT ON;

    -- PASO 1: respuesta inicial
    SET @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    SET @estadoResultado = 1;
    SET @totalMarcados = 0;

    BEGIN TRY
        -- PASO 2: codigos de catalogo (matricula activa y razon SJC)
        SET @codigoActiva = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
        SET @codigoSjc = CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'CODIGO_RAZON_SIN_JUSTA_CAUSA') AS NVARCHAR(10));
        SELECT @idRazonSjc = rc.id FROM dbo.uv_razon_causa rc WHERE rc.codigo = @codigoSjc;

        IF @idRazonSjc IS NULL OR @codigoActiva IS NULL
        BEGIN
            THROW 52520, 'DBCODE=CAT_004|CULM001_B2_CATALOGO_INCONSISTENTE: ASISTENCIA/CODIGO_RAZON_SIN_JUSTA_CAUSA o MATRICULA/ESTADO_INSCRITA no resuelven.', 1;
        END

        -- PASO 3: cabeceras de asistencia que falten
        INSERT INTO dbo.Asistencia (id, estudianteGrupo, sesion)
        SELECT NEWID(), eg.id, @idSesion
        FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
        INNER JOIN dbo.uv_estado_estudiante_grupo e ON e.id = eg.estado AND e.codigo = @codigoActiva
        WHERE eg.grupo = @idGrupo
          AND NOT EXISTS (SELECT 1 FROM dbo.Asistencia a WITH (UPDLOCK, HOLDLOCK) WHERE a.estudianteGrupo = eg.id AND a.sesion = @idSesion);

        -- PASO 4: detalle SJC en la toma para quien no tiene registro
        INSERT INTO dbo.DetalleAsistencia (id, codigo, asistencia, asistio, razonCausa, fechaHoraInicio, fechaHoraFin, toma,
                                           registradoPorEstudiante, fechaRegistroUtc)
        SELECT NEWID(), NEXT VALUE FOR dbo.seq_detalle_asistencia_codigo, a.id, 0, @idRazonSjc, s.fechaHoraInicio, s.fechaHoraFin, @idToma,
               0, @fechaRegistroUtc
        -- SKILLS-BD lote 16: estas lecturas van sin bloqueo, como antes del lote 2 (solo el NOT EXISTS sobre el detalle bloquea),
        -- y por eso se leen por las vistas finas y no por la tabla
        FROM dbo.uv_asistencia_registro a
        INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = a.idEstudianteGrupo
        INNER JOIN dbo.uv_estado_estudiante_grupo e ON e.id = eg.idEstado AND e.codigo = @codigoActiva
        INNER JOIN dbo.uv_sesion_registro s ON s.id = a.idSesion
        WHERE a.idSesion = @idSesion
          AND eg.idGrupo = @idGrupo
          AND NOT EXISTS (SELECT 1 FROM dbo.DetalleAsistencia da WITH (UPDLOCK, HOLDLOCK) WHERE da.asistencia = a.id AND da.toma = @idToma);

        SET @totalMarcados = @@ROWCOUNT;
    END TRY
    BEGIN CATCH
        -- PASO 5: error. Sin transaccion propia: la revierte el llamador
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
        -- Transaccion del llamador condenada: se relanza el error original a su CATCH (mismo comportamiento que antes del lote 2)
        IF XACT_STATE() = -1
        BEGIN
            THROW;
        END
        SET @totalMarcados = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_sincronizar_asistencia_estudiante_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.8.1, DEC-013, [SUPUESTO-B-04], [SUPUESTO-B-14]): toma vigente.
--   * @idToma (opcional): toma explicita (lote por toma, QR, cierre); debe pertenecer a @idSesion (TOM_001).
--   * @idToma NULL (lote congelado y llamadores de 7 parametros): la toma ABIERTA de la sesion; si no hay, la de mayor numero;
--     si la sesion no tiene tomas, crea la toma 1 implicita y CERRADA (MANUAL, docente del ejecutor o del grupo).
--   * Detalle unico por (asistencia, toma); codigo desde dbo.seq_detalle_asistencia_codigo; registradoPorEstudiante y
--     fechaRegistroUtc. @soloSiNoExiste = 1 no sobrescribe un detalle existente (QR idempotente y cierre): @detalleCreado = 0.
--   * Orden de bloqueos: Sesion (lo toma el llamador) -> EstudianteGrupo -> TomaAsistencia -> Asistencia -> DetalleAsistencia.
-- SKILLS-BD lote 11 (2026-11-26): la inicializacion de las salidas pasa de la cabecera al cuerpo (PASO 0), IF con BEGIN/END y
-- lecturas sin bloqueo por vistas uv_* (antes, las tablas). Las lecturas con UPDLOCK/HOLDLOCK (EstudianteGrupo, TomaAsistencia,
-- Asistencia, DetalleAsistencia) y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_sincronizar_asistencia_estudiante_interno]
(
    @idEstudiante            UNIQUEIDENTIFIER,
    @idSesion                UNIQUEIDENTIFIER,
    @codigoEstado            NVARCHAR(5),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT,
    @idToma                  UNIQUEIDENTIFIER = NULL,
    @registradoPorEstudiante BIT = 0,
    @soloSiNoExiste          BIT = 0,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @detalleCreado           BIT = NULL OUTPUT
)
AS
    -- 1. Estandarización e inicialización de variables utilizando funciones de catálogo (Sin ISNULL)
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idEstudianteDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idEstudiante, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoEstadoDefecto     NVARCHAR(5) = UPPER(TRIM(dbo.ufn_obtener_parametro_texto(@codigoEstado, 'GENERAL', 'CADENA_VACIA')));
    DECLARE @codigoCanonico          NVARCHAR(5);

    DECLARE @idGrupo                 UNIQUEIDENTIFIER;
    DECLARE @fechaInicioSesion       DATETIME2;
    DECLARE @fechaFinSesion          DATETIME2;
    DECLARE @idEstudianteGrupo        UNIQUEIDENTIFIER;
    DECLARE @idRazonCausa            UNIQUEIDENTIFIER;
    DECLARE @asistio                 BIT;
    DECLARE @idAsistencia            UNIQUEIDENTIFIER;
    DECLARE @idDetalleAsistencia     UNIQUEIDENTIFIER;
    DECLARE @idTomaResuelta          UNIQUEIDENTIFIER;
    DECLARE @idDocenteApertura       UNIQUEIDENTIFIER;
    DECLARE @registradoPorEstudianteDefecto BIT = IIF(@registradoPorEstudiante IS NULL, 0, @registradoPorEstudiante);
    DECLARE @soloSiNoExisteDefecto   BIT = IIF(@soloSiNoExiste IS NULL, 0, @soloSiNoExiste);
    DECLARE @ahoraUtc                DATETIME2(0) = SYSUTCDATETIME();

BEGIN
    SET NOCOUNT ON;
    -- PASO 0: Inicialización de respuesta desde parámetros del catálogo (antes estaba entre AS y BEGIN)
    SELECT 
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1,
        @detalleCreado = 0;

    BEGIN TRY

        -- PASO 1: Validación del identificador de correlación obligatorio
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Verificación de la sesión de clase y obtención de franja horaria
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 
                @idGrupo = idGrupo,
                @fechaInicioSesion = fechaHoraInicio,
                @fechaFinSesion = fechaHoraFin
            FROM dbo.uv_sesion_registro
            WHERE id = @idSesionDefecto;

            IF @idGrupo IS NULL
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

        -- PASO 3: Verificación de la matrícula activa del estudiante en el grupo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 
                @idEstudianteGrupo = eg.id
            FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_estado_estudiante_grupo eeg ON eeg.id = eg.estado
            WHERE eg.estudiante = @idEstudianteDefecto 
              AND eg.grupo = @idGrupo
              AND eeg.codigo = 'A'
            ORDER BY eg.id;  -- SKILLS-BD lote 16: fila determinista, la misma que elige usp_registrar_asistencia_por_token

            IF @idEstudianteGrupo IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'EST_004',
                    @p_param1 = @idEstudianteDefecto,
                    @p_param2 = @idSesionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: Resolución de la razón de causa/asistencia en dbo.RazonCausa.
        -- RazonCausa es un CATALOGO CERRADO: un código desconocido NO crea filas (RC_001, sin escritura).
        IF @estadoResultado = 1
        BEGIN
            SET @codigoCanonico = @codigoEstadoDefecto;

            SELECT TOP 1 @idRazonCausa = id
            FROM dbo.uv_razon_causa
            WHERE codigo = @codigoCanonico
              AND codigo IN ('AN', 'SJC', 'EX');

            IF @idRazonCausa IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'RC_001',
                    @p_param1 = @codigoEstadoDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                SET @asistio = CASE WHEN @codigoCanonico = 'AN' THEN 1 ELSE 0 END;
            END
        END

        -- PASO 4.5 (CULM-001 B.2): toma explicita o toma vigente de la sesion
        IF @estadoResultado = 1
        BEGIN
            -- Registro del estudiante (QR): bloqueo compartido de la toma (NB-4); el cierre (U/X) sigue serializado
            IF @idToma IS NOT NULL AND @registradoPorEstudianteDefecto = 1 AND @soloSiNoExisteDefecto = 1
            BEGIN
                SELECT @idTomaResuelta = t.id
                FROM dbo.TomaAsistencia t WITH (HOLDLOCK)
                WHERE t.id = @idToma AND t.sesion = @idSesionDefecto;
            END
            ELSE IF @idToma IS NOT NULL
            BEGIN
                SELECT @idTomaResuelta = t.id
                FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK)
                WHERE t.id = @idToma AND t.sesion = @idSesionDefecto;
            END

            IF @idToma IS NOT NULL
            BEGIN

                IF @idTomaResuelta IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'TOM_001',
                        @p_param1 = @idToma,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idTomaResuelta = t.id
                FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK)
                WHERE t.sesion = @idSesionDefecto
                ORDER BY IIF(t.fechaCierreUtc IS NULL, 0, 1), t.numero DESC;

                IF @idTomaResuelta IS NULL
                BEGIN
                    SELECT @idDocenteApertura = d.id FROM dbo.uv_docente_identidad d WHERE d.idUsuario = @idUsuarioEjecutor;
                    IF @idDocenteApertura IS NULL
                    BEGIN
                        SELECT @idDocenteApertura = g.idDocente FROM dbo.uv_grupo_registro g WHERE g.id = @idGrupo;
                    END

                    SET @idTomaResuelta = NEWID();
                    INSERT INTO dbo.TomaAsistencia (id, sesion, numero, modo, estado, esImplicita, docenteApertura, fechaAperturaUtc,
                                                    fechaCierreUtc, totalAusentesMarcados, idCorrelacionApertura, idCorrelacionCierre)
                    SELECT @idTomaResuelta, @idSesionDefecto, 1, m.id, e.id, 1, @idDocenteApertura, @ahoraUtc, @ahoraUtc, 0,
                           @idCorrelacionDefecto, @idCorrelacionDefecto
                    FROM dbo.uv_modo_toma_asistencia m
                    CROSS JOIN dbo.uv_estado_toma_asistencia e
                    WHERE m.usaCodigoQr = 0 AND e.estaAbierta = 0;

                    IF @@ROWCOUNT <> 1
                    BEGIN
                        THROW 52501, 'DBCODE=CAT_005|CULM001_B2_CATALOGO_INCONSISTENTE: faltan ModoTomaAsistencia(usaCodigoQr = 0) o EstadoTomaAsistencia(estaAbierta = 0).', 1;
                    END
                END
            END
        END

        -- PASO 5: Sincronización de cabecera y detalle de asistencia (por toma)
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idAsistencia = id
            FROM dbo.Asistencia WITH (UPDLOCK, HOLDLOCK)
            WHERE estudianteGrupo = @idEstudianteGrupo 
              AND sesion = @idSesionDefecto;

            IF @idAsistencia IS NULL
            BEGIN
                SET @idAsistencia = NEWID();
                INSERT INTO dbo.Asistencia (id, estudianteGrupo, sesion)
                VALUES (@idAsistencia, @idEstudianteGrupo, @idSesionDefecto);
            END

            SELECT TOP 1 @idDetalleAsistencia = id
            FROM dbo.DetalleAsistencia WITH (UPDLOCK, HOLDLOCK)
            WHERE asistencia = @idAsistencia
              AND toma = @idTomaResuelta;

            IF @idDetalleAsistencia IS NULL
            BEGIN
                SET @idDetalleAsistencia = NEWID();

                INSERT INTO dbo.DetalleAsistencia (id, codigo, asistencia, asistio, razonCausa, fechaHoraInicio, fechaHoraFin,
                                                   toma, registradoPorEstudiante, fechaRegistroUtc)
                VALUES (@idDetalleAsistencia, NEXT VALUE FOR dbo.seq_detalle_asistencia_codigo, @idAsistencia, @asistio, @idRazonCausa,
                        @fechaInicioSesion, @fechaFinSesion, @idTomaResuelta, @registradoPorEstudianteDefecto, @ahoraUtc);
                SET @detalleCreado = 1;
            END
            ELSE IF @soloSiNoExisteDefecto = 0
            BEGIN
                UPDATE dbo.DetalleAsistencia
                SET asistio = @asistio,
                    razonCausa = @idRazonCausa,
                    fechaHoraInicio = @fechaInicioSesion,
                    fechaHoraFin = @fechaFinSesion,
                    fechaRegistroUtc = @ahoraUtc
                WHERE id = @idDetalleAsistencia;
            END

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'Asistencia Estudiante',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 1;
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: Error: SYS_001 (el llamador gestiona su transaccion)
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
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
-- E2E H-19 (2026-12-03): tras un rechazo del coordinador reabre la revision (PENDIENTE_DOCENTE) si el porcentaje supera estrictamente el del rechazo;
-- cuenta en revisionesCreadas. Misma tupla y mismas columnas.
-- Codigos: GEN_002, ALR_001 (deshabilitado, sin escrituras), ALR_002 (umbral invalido), ALR_003 (exito), ALR_006.
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): PASO n, IF con BEGIN/END, sin ISNULL (condicion e IF equivalentes) y lecturas sin bloqueo por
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

            CREATE TABLE #culmc_cand (idEstudianteGrupo UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, porcentaje DECIMAL(5,2) NOT NULL, horasFalta DECIMAL(12,6) NOT NULL, horasDictadas DECIMAL(12,6) NOT NULL);
            INSERT INTO #culmc_cand (idEstudianteGrupo, porcentaje, horasFalta, horasDictadas)
            SELECT r.idEstudianteGrupo, r.porcentajeInasistencia, r.horasFalta, r.horasDictadas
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
            SELECT v.idRevision, v.idEstudianteGrupo, @idEstadoRevisionInicial, v.idAlerta, v.porcentaje, e.horasFalta, e.horasDictadas, @corte, @idCorrelacionDefecto, @corte
            FROM #culmc_rev v INNER JOIN #culmc_eval e ON e.idEstudianteGrupo = v.idEstudianteGrupo AND e.idAlertaNueva = v.idAlerta;
            SET @revisionesCreadas = @@ROWCOUNT;
            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor, codigoPerfilResolutor,
                porcentajeInasistencia, fechaUtc, idCorrelacion)
            SELECT NEWID(), v.idRevision, NULL, @idEstadoRevisionInicial, N'CREAR', NULL, NULL, NULL, NULL, v.porcentaje, @corte, @idCorrelacionDefecto
            FROM #culmc_rev v;

            -- E2E H-19 (2026-12-03, migracion 94): tras un rechazo del coordinador, la revision vuelve a PENDIENTE_DOCENTE (misma fila: UQ por matricula, nunca
            -- dos abiertas) solo si el porcentaje actual supera ESTRICTAMENTE el que tenia al rechazarla y sigue en perdida (ufn_revision_cancelacion_reabrible).
            CREATE TABLE #culmc_reab (idRevision UNIQUEIDENTIFIER NOT NULL, idEstadoAnterior UNIQUEIDENTIFIER NOT NULL, idEstudianteGrupo UNIQUEIDENTIFIER NOT NULL, porcentaje DECIMAL(5,2) NOT NULL);
            INSERT INTO #culmc_reab (idRevision, idEstadoAnterior, idEstudianteGrupo, porcentaje)
            SELECT rb.idRevision, rb.idEstadoActual, c.idEstudianteGrupo, c.porcentaje
            FROM #culmc_cand c CROSS APPLY dbo.ufn_revision_cancelacion_reabrible(c.idEstudianteGrupo, c.porcentaje) rb;
            UPDATE r SET estado = @idEstadoRevisionInicial, porcentajeCreacion = v.porcentaje, fechaCreacionUtc = @corte, idCorrelacionCreacion = @idCorrelacionDefecto,
                         codigoDecisionDocente = NULL, motivoDocente = NULL, usuarioDecisionDocente = NULL, porcentajeDecisionDocente = NULL, fechaDecisionDocenteUtc = NULL,
                         codigoPerfilResolutorActual = NULL, huellaResolutoresActual = NULL, fechaEscalamientoUtc = NULL,
                         codigoDecisionResolucion = NULL, motivoResolucion = NULL, usuarioResolucion = NULL, codigoPerfilResolucion = NULL,
                         programaResolucion = NULL, porcentajeResolucion = NULL, fechaResolucionUtc = NULL, fechaActualizacionUtc = @corte
            FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN #culmc_reab v ON v.idRevision = r.id AND r.estado = v.idEstadoAnterior;
            DELETE v FROM #culmc_reab v WHERE NOT EXISTS (SELECT 1 FROM dbo.RevisionCancelacion r WHERE r.id = v.idRevision AND r.estado = @idEstadoRevisionInicial);
            SET @revisionesCreadas = @revisionesCreadas + (SELECT COUNT(1) FROM #culmc_reab);
            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor, codigoPerfilResolutor,
                porcentajeInasistencia, fechaUtc, idCorrelacion)
            SELECT NEWID(), v.idRevision, v.idEstadoAnterior, @idEstadoRevisionInicial, N'REABRIR', NULL, NULL, NULL, NULL, v.porcentaje, @corte, @idCorrelacionDefecto
            FROM #culmc_reab v;
            INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
            SELECT NEWID(), SYSDATETIMEOFFSET(), N'SISTEMA', 'SYSTEM', 'REVISION_CANCELACION_REABIERTA', 'RevisionCancelacion', CONVERT(NVARCHAR(36), v.idRevision), 'SUCCESS',
                   @idCorrelacionDefecto, 'JOB', N'/jobs/alertas-inasistencia', 200,
                   (SELECT idEstudianteGrupo = v.idEstudianteGrupo, porcentajeInasistencia = v.porcentaje FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            FROM #culmc_reab v;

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
                   (SELECT idEstudianteGrupo = e.idEstudianteGrupo, tipo = t.codigo, estadoNuevo = IIF(e.accion = 'SUPERAR', N'SUPERADA', N'VIGENTE'), porcentajeInasistencia = e.porcentaje, umbral = e.umbral FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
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
                        esPrincipal = CAST(IIF(e.nivel = MAX(e.nivel) OVER (PARTITION BY e.idEstudianteGrupo), 1, 0) AS BIT),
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
    SET @motivoMin = IIF(@motivoMin IS NULL, 10, @motivoMin);
    SET @motivoMax = IIF(@motivoMax IS NULL, 500, @motivoMax);
    SET @motivoMax = IIF(@motivoMax > 1000, 1000, @motivoMax);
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
                    -- DEUDA-001 P2 / TD-115: ufn_revision_cancelacion_resolutores devuelve el NOMBRE del perfil (valor que se audita en la revision);
                    -- el validador RBAC solo acepta Perfil.codigo, asi que se traduce por el catalogo (uv_perfil) sin quemar codigos.
                    SELECT TOP 1 @codigoPerfilRbac = pf.codigo FROM dbo.uv_perfil pf WHERE UPPER(pf.nombre) = UPPER(@perfilEjecutor);
                    SET @codigoPerfilRbac = COALESCE(@codigoPerfilRbac, @perfilEjecutor); -- sin coincidencia el validador rechaza (SEC_001)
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
                                estadoMatriculaAnterior = IIF(@cambioMatricula = 1, @estadoMatriculaActualId, estadoMatriculaAnterior),
                                fechaActualizacionUtc = @ahora
                            WHERE id = @idRevisionDefecto;

                            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor,
                                codigoPerfilResolutor, porcentajeInasistencia, fechaUtc, idCorrelacion)
                            VALUES (NEWID(), @idRevisionDefecto, @idEstadoActual, @idEstadoDestino, @decision, @motivoLimpio, @idUsuarioEjecutorDefecto, @perfilEjecutor,
                                    @perfilEjecutor, @porcentaje, @ahora, @idCorrelacionDefecto);

                            INSERT INTO dbo.AuditoriaEvento (id, occurredAt, actorId, actorType, action, resourceType, resourceId, result, correlationId, httpMethod, path, httpStatus, metadata)
                            VALUES (NEWID(), SYSDATETIMEOFFSET(), CAST(@idUsuarioEjecutorDefecto AS NVARCHAR(120)), 'USER', 'RESOLVER_REVISION_CANCELACION', 'RevisionCancelacion',
                                    CONVERT(NVARCHAR(36), @idRevisionDefecto), 'SUCCESS', @idCorrelacionDefecto, 'PATCH',
                                    N'/api/v1/coordinador/revisiones-cancelacion/{revisionId}', 200,
                                    (SELECT estadoAnterior = @codigoEstadoActual, estadoNuevo = @codigoEstadoDestino, decision = @decision, motivo = @motivoLimpio,
                                            porcentajeInasistencia = @porcentaje, perfilResolutor = @perfilEjecutor,
                                            matriculaAnterior = IIF(@cambioMatricula = 1, @codigoInscrita, NULL), matriculaNueva = IIF(@cambioMatricula = 1, @codigoCancelada, NULL)
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER));
                            SELECT @codigoMensajeOk = @codigoMensajeTransicion, @p1ok = CONVERT(NVARCHAR(36), @idRevisionDefecto), @p2ok = CONVERT(NVARCHAR(36), @idEstudianteGrupo);
                        END
                    END
                END
            END

            -- PASO 12: Confirmar o liberar la transaccion
            IF @err IS NULL AND @estadoResultado = 1
            BEGIN
                SELECT @codigoEstadoAnteriorOut = @codigoEstadoActual, @codigoEstadoNuevoOut = IIF(@sinCambios = 1, @codigoEstadoActual, @codigoEstadoDestino);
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
        idRevision                = IIF(@estadoResultado = 1, @idRevisionDefecto, NULL),
        codigoEstadoAnterior      = IIF(@estadoResultado = 1, @codigoEstadoAnteriorOut, NULL),
        codigoEstadoNuevo         = IIF(@estadoResultado = 1, @codigoEstadoNuevoOut, NULL),
        codigoDecision            = IIF(@estadoResultado = 1, @decision, NULL),
        sinCambios                = IIF(@estadoResultado = 1, @sinCambios, NULL),
        cambioMatricula           = IIF(@estadoResultado = 1, @cambioMatricula, NULL),
        idGrupo                   = IIF(@estadoResultado = 1, @idGrupo, NULL),
        idEstudianteGrupo         = IIF(@estadoResultado = 1, @idEstudianteGrupo, NULL),
        idEstudiante              = IIF(@estadoResultado = 1, @idEstudiante, NULL),
        idPrograma                = IIF(@estadoResultado = 1, @idPrograma, NULL),
        codigoPerfilResolucion    = IIF(@estadoResultado = 1, @perfilEjecutor, NULL),
        porcentajeActual          = IIF(@estadoResultado = 1, @porcentaje, NULL),
        tipoPlantillaNotificacion = IIF(@estadoResultado = 1 AND @sinCambios = 0, @plantilla, NULL);
END;
GO
-- >>> schema/stored-procedures/usp_resolver_solicitud_revision_asistencia.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- SES-04: resolucion del reclamo de inasistencia por el docente titular (flujo formal posterior al cierre).
--   * @accion: exactamente APROBADA o RECHAZADA (TRIM + UPPER). Cualquier otro valor => REV_001, sin escrituras.
--   * APROBADA: la asistencia queda JUSTIFICADA = RazonCausa EX con asistio = 0 (no es presencia AN). La solicitud pasa
--     a A. Si la asistencia ya era EX solo se resuelve la solicitud. Una asistencia AN no es justificable => REV_003.
--   * RECHAZADA: la solicitud pasa a R y DetalleAsistencia NO se modifica.
--   * Concurrencia: la solicitud se lee con UPDLOCK/HOLDLOCK dentro de la transaccion; dos resoluciones simultaneas se
--     serializan. Reintento con la misma decision ya aplicada => exito idempotente sin nuevas escrituras ni auditoria;
--     decision contradictoria sobre una solicitud ya resuelta => REV_002.
--   * Solicitud inexistente => REV_005; docente no titular => VAL_007 (contrato previo); sin detalle de asistencia
--     => REV_004 (no se simula una justificacion ni se crean filas).
--   * Auditoria oficial (dbo.AuditoriaEvento) en la MISMA transaccion: actor, accion, estado previo y nuevo de la
--     solicitud y del detalle, respuesta y correlacion.
--   * No usa la ventana de registro ordinario (SES-01): la rectificacion por reclamo es valida despues del cierre.
--   * Resultset canonico de 4 columnas sin cambio.
-- PC (puntos de control, reclamo por toma): parametro opcional al final @codigoResultadoAprobacion (NULL = EX):
--   * valores validos ASISTENCIA/CODIGO_RAZON_PRESENTE (AN, "si estuvo presente") y ASISTENCIA/CODIGO_RAZON_EXCUSA (EX,
--     "ausencia justificada"); cualquier otro => REV_028, sin escrituras.
--   * Solicitud CON toma: se bloquea y modifica solo el detalle (asistencia, toma). APROBADA + AN => AN con asistio = 1;
--     APROBADA + EX => EX con asistio = 0, solo en esa toma; RECHAZADA no toca el detalle. Sin detalle REV_004; detalle AN REV_003.
--   * Solicitud SIN toma (reclamo de la sesion, legado): APROBADA + AN => REV_029; EX conserva SES-04 (todos los SJC pasan a EX).
--   * La aprobacion guarda razonCausaResolucion. Reintento con la misma accion y el mismo resultado => exito sin escrituras;
--     resultado distinto sobre una solicitud ya aprobada (sin resultado guardado cuenta como EX) => REV_002.
--   * La auditoria agrega idToma y resultadoAprobacion.
-- VAL-pendientes-john PRU-15: un reclamo pendiente de una sesion de un periodo cerrado por el cierre masivo ya no se resuelve
--   (PER_008, despues de la titularidad y sin escrituras); el reintento de una decision ya aplicada sigue siendo idempotente.
-- SKILLS-BD lote 11 (2026-11-26): IF con BEGIN/END, IIF en lugar de ISNULL, PASO en el CATCH y lecturas de catalogo y llaves por
-- vistas uv_* (antes, las tablas). Las lecturas con UPDLOCK, HOLDLOCK (SolicitudRevisionAsistencia, DetalleAsistencia) y las
-- escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_resolver_solicitud_revision_asistencia]
(
    @idSolicitud        UNIQUEIDENTIFIER,
    @idDocente          UNIQUEIDENTIFIER,
    @accion             NVARCHAR(20),
    @respuestaDocente   NVARCHAR(MAX),
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idUsuarioEjecutor  UNIQUEIDENTIFIER = NULL,
    @codigoResultadoAprobacion NVARCHAR(5) = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSolicitudDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSolicitud, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDocenteDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDocente, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @accionDefecto            NVARCHAR(20)     = UPPER(TRIM(@accion));
    DECLARE @respuestaDefecto         NVARCHAR(MAX)    = TRIM(@respuestaDocente);
    -- DEC-073: limites de la respuesta del docente (RECLAMO/RESPUESTA_*); al rechazar es obligatoria.
    DECLARE @respuestaRechazoMinimo   INT = dbo.ufn_obtener_parametro_int(NULL, 'RECLAMO', 'RESPUESTA_RECHAZO_LONGITUD_MINIMA');
    DECLARE @respuestaMaximo          INT = dbo.ufn_obtener_parametro_int(NULL, 'RECLAMO', 'RESPUESTA_LONGITUD_MAXIMA');
    DECLARE @respuestaLongitud        INT = IIF(@respuestaDocente IS NULL, 0, LEN(TRIM(@respuestaDocente)));

    DECLARE @docenteTitularGrupo   UNIQUEIDENTIFIER;
    DECLARE @idAsistencia          UNIQUEIDENTIFIER;
    DECLARE @idDetalle             UNIQUEIDENTIFIER;
    DECLARE @asistioAnterior       BIT;
    DECLARE @codigoCausaAnterior   NVARCHAR(5);
    DECLARE @codigoEstadoActual    CHAR(1);
    DECLARE @codigoEstadoNuevo     CHAR(1);
    DECLARE @idEstadoNuevo         UNIQUEIDENTIFIER;
    DECLARE @idRazonJustificada    UNIQUEIDENTIFIER;
    DECLARE @modificaDetalle       BIT = 0;
    DECLARE @codigoPresente        NVARCHAR(5) = CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'CODIGO_RAZON_PRESENTE') AS NVARCHAR(5));
    DECLARE @codigoExcusa          NVARCHAR(5) = CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'CODIGO_RAZON_EXCUSA') AS NVARCHAR(5));
    DECLARE @codigoResultado       NVARCHAR(5);
    DECLARE @codigoResultadoPrevio NVARCHAR(5);
    DECLARE @idTomaSolicitud       UNIQUEIDENTIFIER;
    DECLARE @idSesionSolicitud     UNIQUEIDENTIFIER;
    DECLARE @idRazonResultado      UNIQUEIDENTIFIER;

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    -- REC3 (auditoria BD 2026-10-28): cualquier error o cancelacion del cliente revierte la transaccion completa.
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: Validación de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: El ejecutor es obligatorio y debe tener perfil DOCENTE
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
                @codigoPerfilRequerido = 'DO',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 1.6 (SES-04): solo las acciones contractuales; ningun otro valor se interpreta como rechazo
        IF @estadoResultado = 1 AND (@accionDefecto IS NULL OR @accionDefecto NOT IN (N'APROBADA', N'RECHAZADA'))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_001',
                @p_param1 = @accion,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 1.7 (PC): resultado de la aprobacion (NULL = EX); solo AN o EX
        SET @codigoResultado = UPPER(TRIM(IIF(@codigoResultadoAprobacion IS NULL, @codigoExcusa, @codigoResultadoAprobacion)));
        IF @estadoResultado = 1 AND (@codigoResultado IS NULL OR @codigoResultado NOT IN (@codigoPresente, @codigoExcusa))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_028',
                @p_param1 = @codigoResultadoAprobacion,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 1.8 (DEC-073): la respuesta (sin espacios laterales) no supera RESPUESTA_LONGITUD_MAXIMA y, al rechazar, tiene
        --          al menos RESPUESTA_RECHAZO_LONGITUD_MINIMA caracteres. Limites ausentes: fail-closed (se rechaza).
        IF @estadoResultado = 1
           AND (@respuestaRechazoMinimo IS NULL OR @respuestaMaximo IS NULL
                OR @respuestaLongitud > @respuestaMaximo
                OR (@accionDefecto = N'RECHAZADA' AND @respuestaLongitud < @respuestaRechazoMinimo))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ERR_RESPUESTA_RECLAMO_LONGITUD_INVALIDA',
                @p_param1 = @respuestaRechazoMinimo,
                @p_param2 = @respuestaMaximo,
                @p_param3 = @respuestaMaximo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: Resolución atómica. La solicitud, su estado y su detalle se leen bajo bloqueo dentro de la
        --         transacción; los rechazos de negocio confirman una transacción sin escrituras (así no hay ROLLBACK
        --         dentro de un INSERT ... EXEC del llamador).
        IF @estadoResultado = 1
        BEGIN
            BEGIN TRANSACTION;

            SELECT TOP 1
                @docenteTitularGrupo = g.idDocente,
                @idAsistencia = sra.asistencia,
                @codigoEstadoActual = e.codigo,
                @idTomaSolicitud = sra.toma,
                @idSesionSolicitud = s.id,
                @codigoResultadoPrevio = rcr.codigo
            FROM dbo.SolicitudRevisionAsistencia sra WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_estado e ON e.id = sra.estado
            LEFT JOIN dbo.uv_razon_causa rcr ON rcr.id = sra.razonCausaResolucion
            INNER JOIN dbo.uv_asistencia_registro ast ON sra.asistencia = ast.id
            INNER JOIN dbo.uv_sesion_registro s ON ast.idSesion = s.id
            INNER JOIN dbo.uv_grupo_registro g ON s.idGrupo = g.id
            WHERE sra.id = @idSolicitudDefecto;

            -- 2.1: solicitud existente con relacion solicitud -> asistencia -> sesion -> grupo
            IF @docenteTitularGrupo IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'REV_005',
                    @p_param1 = @idSolicitudDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            -- 2.2: titularidad del docente sobre el grupo de la sesion
            ELSE IF @docenteTitularGrupo <> @idDocenteDefecto
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VAL_007',
                    @p_param1 = 'DocenteAmbitoRevision',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            -- 2.2b (PC): "si estuvo presente" solo aplica a un reclamo de una toma
            ELSE IF @accionDefecto = N'APROBADA' AND @idTomaSolicitud IS NULL AND @codigoResultado = @codigoPresente
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'REV_029',
                    @p_param1 = @idSolicitudDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- 2.2c (VAL-pendientes-john PRU-15): un reclamo pendiente de un periodo cerrado por el cierre masivo no cambia (PER_008)
            IF @estadoResultado = 1 AND @codigoEstadoActual = 'P'
            BEGIN
                EXEC dbo.usp_validar_periodo_abierto_sesion_interno
                    @idSesion = @idSesionSolicitud,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                SET @codigoEstadoNuevo = CASE WHEN @accionDefecto = N'APROBADA' THEN 'A' ELSE 'R' END;

                -- 2.3: solo una solicitud pendiente se resuelve. La misma decision ya aplicada es un reintento
                --      idempotente (sin escrituras); una decision distinta es un conflicto. PC: una aprobacion con otro
                --      resultado tambien es un conflicto (sin resultado guardado, la aprobacion anterior fue EX).
                IF @codigoEstadoActual <> 'P'
                BEGIN
                    IF @codigoEstadoActual <> @codigoEstadoNuevo
                       OR (@codigoEstadoNuevo = 'A' AND IIF(@codigoResultadoPrevio IS NULL, @codigoExcusa, @codigoResultadoPrevio) <> @codigoResultado)
                    BEGIN
                        EXEC dbo.usp_obtener_mensaje_catalogo
                            @p_codigo = 'REV_002',
                            @p_param1 = @idSolicitudDefecto,
                            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                        SET @estadoResultado = 0;
                    END
                END
                ELSE
                BEGIN
                    -- 2.4: detalle de la asistencia (bloqueado). Sin detalle no se simula una justificacion.
                    -- CULM-001 B.2 (CONTRACT §2.9): con varias tomas se bloquean todos los detalles de la asistencia y el
                    -- representativo es el de estado consolidado (SJC antes que EX antes que AN): con una toma, el mismo de antes.
                    SELECT TOP 1
                        @idDetalle = d.id,
                        @asistioAnterior = d.asistio,
                        @codigoCausaAnterior = rc.codigo
                    -- PC: con toma, solo el detalle de esa toma.
                    FROM dbo.DetalleAsistencia d WITH (UPDLOCK, HOLDLOCK)
                    INNER JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
                    WHERE d.asistencia = @idAsistencia
                      AND (@idTomaSolicitud IS NULL OR d.toma = @idTomaSolicitud)
                    ORDER BY CASE rc.codigo WHEN N'SJC' THEN 0 WHEN N'EX' THEN 1 ELSE 2 END, d.id;

                    IF @idDetalle IS NULL
                    BEGIN
                        EXEC dbo.usp_obtener_mensaje_catalogo
                            @p_codigo = 'REV_004',
                            @p_param1 = @idSolicitudDefecto,
                            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                        SET @estadoResultado = 0;
                    END
                    -- 2.5: solo una ausencia es justificable; una presencia (AN / asistio = 1) no se aprueba
                    ELSE IF @codigoEstadoNuevo = 'A' AND (@asistioAnterior = 1 OR @codigoCausaAnterior = N'AN')
                    BEGIN
                        EXEC dbo.usp_obtener_mensaje_catalogo
                            @p_codigo = 'REV_003',
                            @p_param1 = @idSolicitudDefecto,
                            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                        SET @estadoResultado = 0;
                    END

                    -- 2.6: catalogos cerrados (Estado A/R, RazonCausa EX); nunca se elige otra fila
                    IF @estadoResultado = 1
                    BEGIN
                        SELECT @idEstadoNuevo = id FROM dbo.uv_estado WHERE codigo = @codigoEstadoNuevo;
                        SELECT @idRazonJustificada = id FROM dbo.uv_razon_causa WHERE codigo = @codigoResultado;
                        IF @idEstadoNuevo IS NULL OR (@codigoEstadoNuevo = 'A' AND @idRazonJustificada IS NULL)
                        BEGIN
                            THROW 52401, 'DBCODE=CAT_008|SES04_CATALOGO_INCONSISTENTE: falta Estado A/R o RazonCausa EX.', 1;
                        END

                        SET @modificaDetalle = CASE WHEN @codigoEstadoNuevo = 'A' AND @codigoCausaAnterior <> @codigoResultado THEN 1 ELSE 0 END;

                        -- 2.7: la solicitud queda resuelta con la respuesta del docente (PC: y el resultado si se aprueba)
                        UPDATE dbo.SolicitudRevisionAsistencia
                        SET estado = @idEstadoNuevo,
                            justificacionRespuesta = CASE WHEN @respuestaDefecto IS NOT NULL THEN @respuestaDefecto ELSE '' END,
                            razonCausaResolucion = CASE WHEN @codigoEstadoNuevo = 'A' THEN @idRazonJustificada ELSE razonCausaResolucion END
                        WHERE id = @idSolicitudDefecto;

                        -- 2.8: aprobacion => resultado (EX con asistio = 0, o AN con asistio = 1 si el reclamo es de una toma).
                        --      Sin toma (legado) todos los SJC pasan a EX; con toma solo su detalle. El rechazo no toca DetalleAsistencia.
                        IF @modificaDetalle = 1
                        BEGIN
                            UPDATE d
                            SET razonCausa = @idRazonJustificada,
                                asistio = IIF(@codigoResultado = @codigoPresente, 1, 0)
                            FROM dbo.DetalleAsistencia d
                            INNER JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
                            WHERE d.asistencia = @idAsistencia
                              AND (d.id = @idDetalle OR (@idTomaSolicitud IS NULL AND rc.codigo = N'SJC'));
                        END

                        -- 2.9: auditoria oficial con estado previo y nuevo, en la misma transaccion
                        INSERT INTO dbo.AuditoriaEvento (
                            id, occurredAt, actorId, actorType, action,
                            resourceType, resourceId, result, correlationId,
                            httpMethod, path, httpStatus, metadata
                        ) VALUES (
                            NEWID(),
                            SYSDATETIMEOFFSET(),
                            CAST(@idUsuarioEjecutorDefecto AS NVARCHAR(120)),
                            'USER',
                            'RESOLVER_SOLICITUD_REVISION_ASISTENCIA',
                            'SolicitudRevisionAsistencia',
                            CAST(@idSolicitudDefecto AS NVARCHAR(120)),
                            'SUCCESS',
                            @idCorrelacionDefecto,
                            'PATCH',
                            N'/api/v1/docente/reclamos/{id}',
                            200,
                            (SELECT accion = @accionDefecto,
                                    estadoSolicitudAnterior = @codigoEstadoActual,
                                    estadoSolicitudNuevo = @codigoEstadoNuevo,
                                    idAsistencia = CAST(@idAsistencia AS NVARCHAR(36)),
                                    idDetalleAsistencia = CAST(@idDetalle AS NVARCHAR(36)),
                                    razonCausaAnterior = @codigoCausaAnterior,
                                    asistioAnterior = @asistioAnterior,
                                    razonCausaNueva = CASE WHEN @modificaDetalle = 1 THEN @codigoResultado ELSE @codigoCausaAnterior END,
                                    asistioNuevo = CASE WHEN @modificaDetalle = 1 THEN CAST(IIF(@codigoResultado = @codigoPresente, 1, 0) AS BIT) ELSE @asistioAnterior END,
                                    respuestaDocente = @respuestaDefecto,
                                    idToma = CAST(@idTomaSolicitud AS NVARCHAR(36)),
                                    resultadoAprobacion = CASE WHEN @codigoEstadoNuevo = 'A' THEN @codigoResultado END
                             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                        );
                    END
                END
            END

            COMMIT TRANSACTION;

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'SolicitudRevisionAsistencia',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

    END TRY
    BEGIN CATCH
        -- PASO 3: error: revertir y SYS_001
        -- REC3: solo se revierte si hay una transaccion viva (XACT_STATE <> 0); evita un segundo error en el CATCH.
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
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
-- >>> schema/stored-procedures/usp_clasificar_procedencia_sesion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-D06-POST-FREEZE: UNICO camino administrativo para marcar una sesion historica como UTC_OWNER.
-- No es un endpoint del backend: lo ejecuta el owner funcional/DBA con un manifiesto aprobado,
-- sesion por sesion y ambiente por ambiente. Fail-closed:
--   * el ejecutor debe tener perfil ADMINISTRADOR y el aprobador debe ser otro usuario ADMINISTRADOR;
--   * @ambiente debe coincidir con CatalogoParametro OPERACION/AMBIENTE de ESTA base (no sembrado:
--     cada ambiente lo configura su operador; sin el parametro no se puede clasificar nada);
--   * la sesion debe seguir INDETERMINADA (NULL) y con EXACTAMENTE las horas verificadas en el manifiesto;
--   * @fechaHoraInicioUtc/@fechaHoraFinUtc son los instantes UTC confirmados (iguales a los actuales si
--     solo se verifica, distintos si el manifiesto aprueba una conversion individual).
-- El UPDATE de horas+marca y la fila de bitacora se escriben en la MISMA transaccion.
-- El rol runtime del backend tiene DENY EXECUTE sobre este SP.
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del CATCH a la cabecera, PASO n, IF con BEGIN/END y ambiente por uv_parametro (antes, la tabla);
-- el UPDLOCK de la sesion, el UPDATE y el INSERT siguen en las tablas.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_clasificar_procedencia_sesion]
(
    @idSesion                  UNIQUEIDENTIFIER,
    @ambiente                  NVARCHAR(32),
    @idManifiesto              NVARCHAR(64),
    @hashEvidencia             CHAR(64),
    @fechaHoraInicioVerificada DATETIME2,
    @fechaHoraFinVerificada    DATETIME2,
    @fechaHoraInicioUtc        DATETIME2,
    @fechaHoraFinUtc           DATETIME2,
    @idUsuarioAprobador        UNIQUEIDENTIFIER,
    @idCorrelacion             UNIQUEIDENTIFIER,
    @idUsuarioEjecutor         UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idSesionDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioAprobadorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioAprobador, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @ambienteDefecto          NVARCHAR(32) = TRIM(@ambiente);
    DECLARE @idManifiestoDefecto      NVARCHAR(64) = TRIM(@idManifiesto);
    DECLARE @ambienteConfigurado      NVARCHAR(32);

    DECLARE @procedenciaActual  NVARCHAR(24);
    DECLARE @inicioActual       DATETIME2;
    DECLARE @finActual          DATETIME2;
    DECLARE @sesionExiste       BIT = 0;
    DECLARE @filasClasificadas  INT = 0;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia BIT = 0;
    DECLARE @savepointCreado   BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- AUD-BD M-6: un error no capturado condena la transaccion; el CATCH ya maneja XACT_STATE() = -1 (THROW si no es propia)
    BEGIN TRY
        -- PASO 1: correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor y aprobador obligatorios y distintos, ambos ADMINISTRADOR
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@idUsuarioAprobador IS NULL OR @idUsuarioAprobadorDefecto = @idUsuarioEjecutorDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioAprobador',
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

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioAprobadorDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: manifiesto completo y ambiente de ESTA base
        IF @estadoResultado = 1 AND (@idManifiestoDefecto IS NULL OR @idManifiestoDefecto = N'')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idManifiesto',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@hashEvidencia IS NULL OR @hashEvidencia LIKE '%[^0-9a-f]%' OR LEN(@hashEvidencia) <> 64)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'hashEvidencia',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @ambienteConfigurado = CONVERT(NVARCHAR(32), valor)
            FROM dbo.uv_parametro
            WHERE grupo = 'OPERACION'
              AND clave = 'AMBIENTE'
              AND estaActivo = 1;

            IF @ambienteConfigurado IS NULL OR @ambienteDefecto IS NULL OR @ambienteDefecto <> @ambienteConfigurado
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'OPERACION/AMBIENTE',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: ventana UTC confirmada valida
        IF @estadoResultado = 1 AND (@fechaHoraInicioUtc IS NULL OR @fechaHoraFinUtc IS NULL
            OR @fechaHoraInicioVerificada IS NULL OR @fechaHoraFinVerificada IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'fechaHora',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND @fechaHoraFinUtc <= @fechaHoraInicioUtc
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SES_004', @p_param1 = 'fechaHoraFinUtc', @p_param2 = 'fechaHoraInicioUtc',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: transaccion con bloqueo de la fila; la sesion debe seguir exactamente como en el manifiesto
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_clasificar_procedencia;
                SET @savepointCreado = 1;
            END

            SELECT TOP 1
                @sesionExiste = 1,
                @procedenciaActual = procedenciaTemporal,
                @inicioActual = fechaHoraInicio,
                @finActual = fechaHoraFin
            FROM dbo.Sesion WITH (UPDLOCK, HOLDLOCK)
            WHERE id = @idSesionDefecto;

            IF @sesionExiste = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_001', @p_param1 = @idSesionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE IF @procedenciaActual IS NOT NULL
                 OR @inicioActual <> @fechaHoraInicioVerificada
                 OR @finActual <> @fechaHoraFinVerificada
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_006', @p_param1 = @idSesionDefecto, @p_param2 = @idManifiestoDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                -- Horas y marca en la MISMA sentencia (UTC-D06).
                UPDATE dbo.Sesion
                SET fechaHoraInicio = @fechaHoraInicioUtc,
                    fechaHoraFin = @fechaHoraFinUtc,
                    procedenciaTemporal = N'UTC_OWNER'
                WHERE id = @idSesionDefecto
                  AND procedenciaTemporal IS NULL
                  AND fechaHoraInicio = @fechaHoraInicioVerificada
                  AND fechaHoraFin = @fechaHoraFinVerificada;

                SET @filasClasificadas = @@ROWCOUNT;

                IF @filasClasificadas <> 1
                BEGIN
                    THROW 52111, 'DBCODE=SES_032|UTC_D06_CLASIFICACION_CONCURRENTE: la sesion cambio durante la clasificacion.', 1;
                END

                INSERT INTO dbo.SesionProcedenciaClasificacion (
                    id, sesion, ambiente, idManifiesto, hashEvidencia, procedenciaAnterior, procedenciaNueva,
                    fechaHoraInicioAnterior, fechaHoraFinAnterior, fechaHoraInicioUtc, fechaHoraFinUtc,
                    usuarioEjecutor, usuarioAprobador, idCorrelacion, fechaRegistro
                )
                VALUES (
                    NEWID(), @idSesionDefecto, @ambienteDefecto, @idManifiestoDefecto, @hashEvidencia, NULL, N'UTC_OWNER',
                    @inicioActual, @finActual, @fechaHoraInicioUtc, @fechaHoraFinUtc,
                    @idUsuarioEjecutorDefecto, @idUsuarioAprobadorDefecto, @idCorrelacionDefecto, SYSUTCDATETIME()
                );

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005', @p_param1 = 'SesionProcedenciaTemporal',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- PASO 6: cierre de la transaccion propia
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
        END

    END TRY
    BEGIN CATCH
        -- PASO 7: reversion respetando ownership transaccional, relanzar si la externa quedo condenada y si no SYS_001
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
            ROLLBACK TRANSACTION usp_clasificar_procedencia;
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

    -- PASO 8: retorno unificado de resultados
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/triggers/tr_Sesion_procedencia_temporal.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-D06-POST-FREEZE: defensa en profundidad de la procedencia temporal.
--
-- Regla: toda sentencia UPDATE que incluya fechaHoraInicio o fechaHoraFin en su lista SET debe
-- incluir tambien procedenciaTemporal en la MISMA sentencia. UPDATE(col) es verdadero cuando la
-- columna aparece en el SET aunque el valor no cambie, por lo que la regla no depende de
-- comparar valores. Los SP autorizados (v1, v2, generador y clasificacion) siempre reafirman la
-- marca; un UPDATE directo 08:00 -> 18:00 que omite la marca se rechaza y se revierte completo.
--
-- Limites documentados (no se prometen):
--   * Un principal con ALTER sobre la tabla (dbo/sysadmin/db_owner) puede deshabilitar el trigger
--     o reafirmar explicitamente una marca falsa: queda bajo el regimen de auditoria del DBA.
--   * El principal runtime NO llega a este trigger por DML directo: DENY INSERT/UPDATE/DELETE en
--     dbo.Sesion (schema/security/rol_asistencias_runtime.sql); solo escribe via EXEC de SP.
CREATE OR ALTER TRIGGER [dbo].[tr_Sesion_procedencia_temporal]
ON [dbo].[Sesion]
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted)
        RETURN;

    IF (UPDATE(fechaHoraInicio) OR UPDATE(fechaHoraFin)) AND NOT UPDATE(procedenciaTemporal)
    BEGIN
        THROW 52110, 'DBCODE=SES_033|UTC_D06_PROCEDENCIA_REQUERIDA: un UPDATE de fechaHoraInicio/fechaHoraFin en dbo.Sesion debe reafirmar procedenciaTemporal en la misma sentencia.', 1;
    END
END;
GO
PRINT 'MIGRACION 102 UP: completada';
GO
