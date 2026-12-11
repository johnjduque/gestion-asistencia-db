-- ============================================================================
-- MIGRACION UP 130: N5 y solicitud rechazada: la cancelacion del coordinador se guarda como COORDINADOR (A1)
--   Siembra el tipo COORDINADOR de TipoCancelacionSesion, los parametros SESION/CODIGO_TIPO_CANCELACION_DOCENTE y _COORDINADOR, REVISION_CANCELACION/MAX_REPROPUESTAS
--   y los mensajes RCN_017 y ERR_CUPO_GRUPO_INVALIDO; pasa a COORDINADOR las cancelaciones hechas por quien no es el docente titular; y hace que
--   usp_cancelar_sesion, usp_cancelar_sesion_coordinador y usp_rechazar_solicitud_sesion resuelvan su tipo por parametro. Down: 130_a1_tipo_cancelacion_coordinador_down.sql. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 130 UP: N5 y solicitud rechazada: la cancelacion del coordinador se guarda como COORDINADOR (A1)';
GO
-- >>> schema/seed/34_catalogos_sesion_cancelada.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.1 (CONTRACT §2.1): catalogo TipoCancelacionSesion con ids fijos (patron 08_razon_causa.sql). Idempotente.
-- Los tipos se resuelven por su codigo, que viene de parametros: DOCENTE (SESION/CODIGO_TIPO_CANCELACION_DOCENTE) y COORDINADOR
-- (SESION/CODIGO_TIPO_CANCELACION_COORDINADOR, A1 N5, migracion 130: la cancelacion del coordinador ya no se guarda como DOCENTE), ambos manuales
-- (esAutomatica = 0); los automaticos FESTIVO y RECESO por SESION/CODIGO_TIPO_CANCELACION_FESTIVO y RECESO/CODIGO_TIPO_CANCELACION (DEC-081, migracion 68).
MERGE INTO [dbo].[TipoCancelacionSesion] AS Target
USING (VALUES
    (CAST('7C1E0B10-5E51-4C0A-9A01-000000000001' AS UNIQUEIDENTIFIER), N'DOCENTE', N'Cancelada por el docente', CAST(0 AS BIT)),
    (CAST('7C1E0B10-5E51-4C0A-9A01-000000000002' AS UNIQUEIDENTIFIER), N'FESTIVO', N'Día festivo',              CAST(1 AS BIT)),
    (CAST('7C1E0B10-5E51-4C0A-9A01-000000000003' AS UNIQUEIDENTIFIER), N'RECESO',  N'Receso académico',        CAST(1 AS BIT)),
    (CAST('7C1E0B10-5E51-4C0A-9A01-000000000004' AS UNIQUEIDENTIFIER), N'COORDINADOR', N'Cancelada por el coordinador', CAST(0 AS BIT))
) AS Source (id, codigo, nombre, esAutomatica)
ON (Target.id = Source.id)
WHEN MATCHED THEN
    UPDATE SET Target.codigo = Source.codigo, Target.nombre = Source.nombre, Target.esAutomatica = Source.esAutomatica
WHEN NOT MATCHED THEN
    INSERT (id, codigo, nombre, esAutomatica)
    VALUES (Source.id, Source.codigo, Source.nombre, Source.esAutomatica);
GO
GO
-- >>> schema/seed/93_a1_reglas_cierre.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- A1 Reglas y cierre (2026-12-10; migraciones 130 a 134): parametros y mensajes de las reglas del paquete.
--   SESION/CODIGO_TIPO_CANCELACION_DOCENTE y SESION/CODIGO_TIPO_CANCELACION_COORDINADOR (N5): codigos de TipoCancelacionSesion con que el
--     docente y el coordinador guardan la cancelacion de una sesion (la del coordinador y el rechazo de una solicitud de sesion ya no se
--     guardan como DOCENTE).
--   REVISION_CANCELACION/MAX_REPROPUESTAS (5B): cuantas veces el docente puede volver a proponer una cancelacion que el coordinador rechazo.
--     0 = sin limite (decision del tema 5B).
--   RCN_017: se supero REVISION_CANCELACION/MAX_REPROPUESTAS. ERR_CUPO_GRUPO_INVALIDO: el cupo de un grupo debe ser mayor que cero (antes solo
--   lo rechazaba la peticion HTTP con 400).
-- Idempotente (MERGE por clave natural; los parametros no pisan `valor` si el administrador ya lo cambio).
-- Mismo contenido que migrations/130_a1_tipo_cancelacion_coordinador_up.sql (parametros y tipo) y migrations/131 a 133 (mensajes).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('SESION',               'CODIGO_TIPO_CANCELACION_DOCENTE',      N'DOCENTE',      'STRING', N'DOCENTE'),
    ('SESION',               'CODIGO_TIPO_CANCELACION_COORDINADOR',  N'COORDINADOR',  'STRING', N'COORDINADOR'),
    ('REVISION_CANCELACION', 'MAX_REPROPUESTAS',                     N'0',            'INT',    N'0')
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
    ('RCN_017', 'BUSINESS_ERROR', 'MEDIO', N'Esta propuesta de cancelación ya se volvió a presentar {} veces después de ser rechazada; no se admite una nueva propuesta.'),
    ('ERR_CUPO_GRUPO_INVALIDO', 'VALIDATION_ERROR', 'MEDIO', N'El cupo del grupo debe ser mayor que cero.')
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
    ('RCN_017', 'BUSINESS_ERROR', 'MEDIO', N'Regla 5B: la propuesta ya se volvio a presentar {} veces tras un rechazo y REVISION_CANCELACION/MAX_REPROPUESTAS es {} (revision [{}]); sin escrituras.'),
    ('ERR_CUPO_GRUPO_INVALIDO', 'VALIDATION_ERROR', 'MEDIO', N'Regla A1: @cupoMaximo [{}] del grupo [{}] es menor o igual que cero; el cupo es opcional pero, si llega, debe ser mayor que cero; sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
GO
-- Historia: las cancelaciones que hizo un usuario distinto del docente titular del grupo (el coordinador) se guardaban como DOCENTE; pasan a COORDINADOR.
UPDATE sc
SET sc.tipoCancelacion = '7C1E0B10-5E51-4C0A-9A01-000000000004'
FROM dbo.SesionCancelacion sc
INNER JOIN dbo.Sesion s ON s.id = sc.sesion
INNER JOIN dbo.Grupo g ON g.id = s.grupo
INNER JOIN dbo.Docente d ON d.id = g.docente
WHERE sc.tipoCancelacion = '7C1E0B10-5E51-4C0A-9A01-000000000001' AND sc.usuarioEjecutor IS NOT NULL AND sc.usuarioEjecutor <> d.usuario;
GO
-- >>> schema/stored-procedures/usp_cancelar_sesion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_cancelar_sesion (CULM-001 B.1, HU047; CONTRACT §2.7.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con tupla canonica + idSesion, idGrupo, fechaCancelacionUtc,
-- totalEstudiantesActivos (NULL si estadoResultado = 0).
--
-- El docente titular cancela una sesion con justificacion. Se puede cancelar una sesion futura o una sin asistencia
-- registrada (tambien pasada) ([SUPUESTO-B-10]). Con asistencia: SES_012 si la ventana [.., fin + MARGEN) no ha
-- terminado; SES_016 si ya termino (la correccion se hace por reclamo). Doble cancelacion: SES_011 (no idempotente,
-- se conserva el motivo original). Motivo recortado fuera de SESION/MOTIVO_CANCELACION_LONGITUD_MINIMA..MAXIMA: SES_013.
-- A1 N5 (migracion 130): el tipo de cancelacion es el de SESION/CODIGO_TIPO_CANCELACION_DOCENTE (manual, esAutomatica = 0): antes se resolvia solo por la
-- bandera y, al existir el tipo COORDINADOR, ya no identifica uno solo. Sin literales.
-- Transaccion propia o SAVE TRANSACTION; la fila de dbo.Sesion se bloquea (UPDLOCK, HOLDLOCK) antes de leer la
-- cancelacion y la asistencia, el mismo bloqueo que toma la ventana de registro: registro y cancelacion se serializan.
-- Las ramas de rechazo no escriben: solo confirman la transaccion propia (sin ROLLBACK, compatible con INSERT ... EXEC).
-- @motivo se declara NVARCHAR(4000) (no 500) para que un motivo de mas de 500 caracteres llegue entero y se rechace con
-- SES_013 en lugar de truncarse en silencio (B1-CAN-03); la columna SesionCancelacion.motivo sigue siendo NVARCHAR(500).
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): IF con BEGIN/END, PASO en el CATCH y lecturas sin bloqueo por vistas (cancelacion, asistencias y tomas por uv_sesion_cancelacion, uv_asistencia_registro y uv_toma_asistencia_registro;
-- antes, las tablas). La lectura con UPDLOCK, HOLDLOCK de dbo.Sesion y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_cancelar_sesion]
(
    @idSesion          UNIQUEIDENTIFIER,
    @motivo            NVARCHAR(4000),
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

    DECLARE @motivoLimpio      NVARCHAR(MAX) = LTRIM(RTRIM(@motivo));
    DECLARE @longitudMinima    INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'MOTIVO_CANCELACION_LONGITUD_MINIMA');
    DECLARE @longitudMaxima    INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'MOTIVO_CANCELACION_LONGITUD_MAXIMA');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoTipoCancelacion NVARCHAR(20) = CAST(dbo.ufn_obtener_parametro('SESION', 'CODIGO_TIPO_CANCELACION_DOCENTE') AS NVARCHAR(20));
    DECLARE @idTipoManual      UNIQUEIDENTIFIER;
    DECLARE @codigoTipoManual  NVARCHAR(20);
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @fechaHoraFin      DATETIME2;
    DECLARE @fechaCancelacion  DATETIME2(0) = NULL;
    DECLARE @totalActivos      INT = NULL;
    DECLARE @codigoRechazo     VARCHAR(20) = NULL;
    DECLARE @longitudMinimaTexto NVARCHAR(20);
    DECLARE @longitudMaximaTexto NVARCHAR(20);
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
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: RBAC (DOCENTE)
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

        -- PASO 3: sesion existente (SES_001)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_sesion_exista_por_id_interno
                @idSesion = @idSesionDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: titularidad del docente sobre la sesion (SEC_002)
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

        -- PASO 5: motivo recortado dentro de los limites parametrizados (SES_013)
        IF @estadoResultado = 1
           AND (@motivoLimpio IS NULL OR @longitudMinima IS NULL OR @longitudMaxima IS NULL
                OR LEN(@motivoLimpio) < @longitudMinima OR LEN(@motivoLimpio) > @longitudMaxima)
        BEGIN
            SET @longitudMinimaTexto = CONVERT(NVARCHAR(20), @longitudMinima);
            SET @longitudMaximaTexto = CONVERT(NVARCHAR(20), @longitudMaxima);
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SES_013', @p_param1 = @longitudMinimaTexto, @p_param2 = @longitudMaximaTexto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: tipo manual de cancelacion por bandera de catalogo
        IF @estadoResultado = 1
        BEGIN
            SELECT @idTipoManual = t.id, @codigoTipoManual = t.codigo
            FROM dbo.uv_tipo_cancelacion_sesion t
            WHERE t.codigo = @codigoTipoCancelacion AND t.esAutomatica = 0;

            IF @idTipoManual IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'TipoCancelacionSesion(SESION/CODIGO_TIPO_CANCELACION_DOCENTE)',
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
                SAVE TRANSACTION sp_cancelar_sesion;
                SET @savepointCreado = 1;
            END

            SELECT @idGrupo = s.grupo, @fechaHoraFin = s.fechaHoraFin
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            IF EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesionDefecto)
            BEGIN
                SET @codigoRechazo = 'SES_011';
            END
            -- CULM-001 B.2 (CONTRACT §2.7.2 paso 8, §2.9): una toma (aunque no tenga lecturas) tambien impide cancelar; la regla vive en
            -- dbo.ufn_sesion_tiene_asistencia (E2E H-46: tambien la expone uv_sesion_estado.tieneAsistencia)
            ELSE IF dbo.ufn_sesion_tiene_asistencia(@idSesionDefecto) = 1
            BEGIN
                SET @codigoRechazo = CASE WHEN SYSUTCDATETIME() >= DATEADD(MINUTE, CASE WHEN @margenMinutos IS NULL OR @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, @fechaHoraFin) THEN 'SES_016' ELSE 'SES_012' END;
            END

            IF @codigoRechazo IS NULL
            BEGIN
                SET @fechaCancelacion = SYSUTCDATETIME();

                INSERT INTO dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, fechaCancelacionUtc, idCorrelacion)
                VALUES (@idSesionDefecto, @idTipoManual, @motivoLimpio, NULL, @idUsuarioEjecutorDefecto, @fechaCancelacion, @idCorrelacionDefecto);

                SELECT @totalActivos = COUNT(1)
                FROM dbo.uv_estudiante_grupo eg
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_014', @p_param1 = @idSesionDefecto, @p_param2 = @codigoTipoManual,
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
        -- PASO 8: error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_cancelar_sesion;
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
        idSesion                = CASE WHEN @estadoResultado = 1 THEN @idSesionDefecto ELSE NULL END,
        idGrupo                 = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        fechaCancelacionUtc     = CASE WHEN @estadoResultado = 1 THEN @fechaCancelacion ELSE NULL END,
        totalEstudiantesActivos = CASE WHEN @estadoResultado = 1 THEN @totalActivos ELSE NULL END;
END;
GO
GO
-- >>> schema/stored-procedures/usp_cancelar_sesion_coordinador.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_cancelar_sesion_coordinador (CULM-001 / DEC-064; HU047)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la misma tupla que usp_cancelar_sesion: canonica + idSesion, idGrupo,
-- fechaCancelacionUtc, totalEstudiantesActivos (NULL si estadoResultado = 0).
--
-- El coordinador del programa cancela una sesion creada manualmente por el docente (uv_sesion_manual: procedencia NULL de v1 o UTC_V2 de v2).
-- No cambia la firma publica de usp_cancelar_sesion (docente). Reglas:
--   * RBAC COORDINADOR (SEC_001); sesion existente (SES_001);
--   * ambito (DEC-077, via usp_validar_coordinador_sesion_interno): el coordinador del programa responsable del grupo
--     (ufn_programas_grupo_responsable); si no, SEC_002. En un grupo compartido solo ese coordinador cancela;
--   * solo sesiones manuales: SES_018; motivo del catalogo MotivoCancelacionSesion activo: SES_019; observacion recortada <=
--     SESION/OBSERVACION_CANCELACION_COORDINADOR_MAXIMA: SES_021;
--   * mismas reglas de escritura que usp_cancelar_sesion: doble cancelacion SES_011 (se conserva el motivo original); con asistencia o
--     toma SES_012 (ventana vigente) o SES_016 (terminada);
--   * SesionCancelacion.motivo = nombre del motivo [+ ': ' + observacion]; tipo = COORDINADOR (A1 N5, migracion 130: parametro SESION/CODIGO_TIPO_CANCELACION_COORDINADOR; antes se guardaba como DOCENTE);
--     usuarioEjecutor = el coordinador (auditoria). Evento y aviso a estudiantes los publica el backend (SESION_CANCELADA).
-- Transaccion propia o SAVE TRANSACTION; la fila de dbo.Sesion se bloquea (UPDLOCK, HOLDLOCK) antes de leer la cancelacion y la
-- asistencia. Las ramas de rechazo no escriben: solo confirman la transaccion propia (compatible con INSERT ... EXEC).
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): IF con BEGIN/END, PASO en el CATCH y lecturas sin bloqueo por vistas (cancelacion, asistencias y tomas por uv_sesion_cancelacion, uv_asistencia_registro y uv_toma_asistencia_registro;
-- antes, las tablas). La lectura con UPDLOCK, HOLDLOCK de dbo.Sesion y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_cancelar_sesion_coordinador]
(
    @idSesion          UNIQUEIDENTIFIER,
    @codigoMotivo      NVARCHAR(50),
    @observacion       NVARCHAR(4000) = NULL,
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

    DECLARE @observacionLimpia NVARCHAR(4000) = NULLIF(LTRIM(RTRIM(@observacion)), N'');
    DECLARE @observacionMaxima INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'OBSERVACION_CANCELACION_COORDINADOR_MAXIMA');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoTipoCancelacion NVARCHAR(20) = CAST(dbo.ufn_obtener_parametro('SESION', 'CODIGO_TIPO_CANCELACION_COORDINADOR') AS NVARCHAR(20));
    DECLARE @idTipoManual      UNIQUEIDENTIFIER;
    DECLARE @codigoTipoManual  NVARCHAR(20);
    DECLARE @nombreMotivo      NVARCHAR(200);
    DECLARE @motivoTexto       NVARCHAR(500);
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @fechaHoraFin      DATETIME2;
    DECLARE @fechaCancelacion  DATETIME2(0) = NULL;
    DECLARE @totalActivos      INT = NULL;
    DECLARE @codigoRechazo     VARCHAR(20) = NULL;
    DECLARE @observacionMaximaTexto NVARCHAR(20);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASOS 1 a 4: correlacion, ejecutor obligatorio, RBAC COORDINADOR (SEC_001), sesion existente (SES_001) y ambito del
        -- coordinador sobre el grupo de la sesion (SEC_002): validacion compartida con las demas operaciones del coordinador.
        EXEC dbo.usp_validar_coordinador_sesion_interno
            @idSesion = @idSesion,
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT,
            @idGrupo = @idGrupo OUTPUT;

        -- PASO 5: solo sesiones creadas manualmente por el docente (SES_018)
        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_sesion_manual sm WHERE sm.idSesion = @idSesionDefecto)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SES_018', @p_param1 = @idSesionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: motivo del catalogo (SES_019)
        IF @estadoResultado = 1
        BEGIN
            SELECT @nombreMotivo = m.nombre
            FROM dbo.uv_motivo_cancelacion_sesion m
            WHERE m.codigo = LTRIM(RTRIM(@codigoMotivo)) AND m.estaActivo = 1;

            IF @nombreMotivo IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_019', @p_param1 = @codigoMotivo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 7: observacion recortada dentro del maximo parametrizado (SES_021)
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

        -- PASO 8: tipo manual de cancelacion por bandera de catalogo
        IF @estadoResultado = 1
        BEGIN
            SELECT @idTipoManual = t.id, @codigoTipoManual = t.codigo
            FROM dbo.uv_tipo_cancelacion_sesion t
            WHERE t.codigo = @codigoTipoCancelacion AND t.esAutomatica = 0;

            IF @idTipoManual IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'TipoCancelacionSesion(SESION/CODIGO_TIPO_CANCELACION_COORDINADOR)',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 9: escritura atomica bajo el bloqueo de la sesion
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_cancelar_sesion_coordinador;
                SET @savepointCreado = 1;
            END

            SELECT @fechaHoraFin = s.fechaHoraFin
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            IF EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesionDefecto)
            BEGIN
                SET @codigoRechazo = 'SES_011';
            END
            -- Misma regla que usp_cancelar_sesion (asistencia o toma), compartida en la funcion:
            -- dbo.ufn_sesion_tiene_asistencia (E2E H-46: tambien la expone uv_sesion_estado.tieneAsistencia)
            ELSE IF dbo.ufn_sesion_tiene_asistencia(@idSesionDefecto) = 1
            BEGIN
                SET @codigoRechazo = CASE WHEN SYSUTCDATETIME() >= DATEADD(MINUTE, CASE WHEN @margenMinutos IS NULL OR @margenMinutos < 0 THEN 0 ELSE @margenMinutos END, @fechaHoraFin) THEN 'SES_016' ELSE 'SES_012' END;
            END

            IF @codigoRechazo IS NULL
            BEGIN
                SET @fechaCancelacion = SYSUTCDATETIME();
                SET @motivoTexto = CASE WHEN @observacionLimpia IS NULL THEN @nombreMotivo ELSE CONCAT(@nombreMotivo, N': ', @observacionLimpia) END;

                INSERT INTO dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, fechaCancelacionUtc, idCorrelacion)
                VALUES (@idSesionDefecto, @idTipoManual, @motivoTexto, NULL, @idUsuarioEjecutorDefecto, @fechaCancelacion, @idCorrelacionDefecto);

                SELECT @totalActivos = COUNT(1)
                FROM dbo.uv_estudiante_grupo eg
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_020', @p_param1 = @idSesionDefecto, @p_param2 = @codigoTipoManual,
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
        -- PASO 10: error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_cancelar_sesion_coordinador;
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
        idSesion                = CASE WHEN @estadoResultado = 1 THEN @idSesionDefecto ELSE NULL END,
        idGrupo                 = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        fechaCancelacionUtc     = CASE WHEN @estadoResultado = 1 THEN @fechaCancelacion ELSE NULL END,
        totalEstudiantesActivos = CASE WHEN @estadoResultado = 1 THEN @totalActivos ELSE NULL END;
END;
GO
GO
-- >>> schema/stored-procedures/usp_rechazar_solicitud_sesion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_rechazar_solicitud_sesion (CULM-001 / DEC-065 (2); HU030, HU047)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la misma tupla que usp_cancelar_sesion_coordinador: canonica + idSesion,
-- idGrupo, fechaCancelacionUtc, totalEstudiantesActivos (NULL si estadoResultado = 0).
--
-- El coordinador del programa rechaza la solicitud de una sesion extraordinaria. Mismas validaciones de entrada que
-- usp_aprobar_solicitud_sesion (RBAC COORDINADOR, ambito SEC_002, solicitud en espera SES_024/SES_025, no cancelada SES_011) y las de
-- usp_cancelar_sesion_coordinador para el motivo (catalogo MotivoCancelacionSesion activo: SES_019) y la observacion (SES_021).
-- La solicitud pasa al estado final con esAprobada = 0 y la sesion queda CANCELADA (SesionCancelacion, tipo COORDINADOR (A1, migracion 130: SESION/CODIGO_TIPO_CANCELACION_COORDINADOR), usuarioEjecutor =
-- el coordinador) para que todo el sistema la trate como cancelada. SesionCancelacion.motivo = SESION/PREFIJO_MOTIVO_SOLICITUD_RECHAZADA
-- + ': ' + nombre del motivo [+ ': ' + observacion]. Una sesion pendiente no tiene asistencia ni tomas (SES_023), por lo que no aplican
-- SES_012/SES_016. El aviso al docente lo publica el backend (usp_consultar_destinatarios_solicitud_sesion).
-- Transaccion propia o SAVE TRANSACTION; la fila de dbo.Sesion se bloquea (UPDLOCK, HOLDLOCK) antes de leer la solicitud.
-- Las ramas de rechazo no escriben: solo confirman la transaccion propia (compatible con INSERT ... EXEC).
-- ============================================================================
-- SKILLS-BD lote 13 (2026-11-26): IF con BEGIN/END, PASO en el CATCH y lecturas sin bloqueo por vistas (solicitud, estado y cancelacion por uv_solicitud_sesion_registro, uv_estado_solicitud_sesion y uv_sesion_cancelacion;
-- antes, las tablas). La lectura con UPDLOCK, HOLDLOCK de dbo.Sesion y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_rechazar_solicitud_sesion]
(
    @idSesion          UNIQUEIDENTIFIER,
    @codigoMotivo      NVARCHAR(50),
    @observacion       NVARCHAR(4000) = NULL,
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

    DECLARE @observacionLimpia NVARCHAR(4000) = NULLIF(LTRIM(RTRIM(@observacion)), N'');
    DECLARE @observacionMaxima INT = dbo.ufn_obtener_parametro_int(NULL, 'SESION', 'OBSERVACION_CANCELACION_COORDINADOR_MAXIMA');
    DECLARE @observacionMaximaTexto NVARCHAR(20);
    DECLARE @prefijoMotivo     NVARCHAR(200) = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'SESION', 'PREFIJO_MOTIVO_SOLICITUD_RECHAZADA') AS NVARCHAR(200));
    DECLARE @codigoMatriculaActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoTipoCancelacion NVARCHAR(20) = CAST(dbo.ufn_obtener_parametro('SESION', 'CODIGO_TIPO_CANCELACION_COORDINADOR') AS NVARCHAR(20));
    DECLARE @idTipoManual      UNIQUEIDENTIFIER;
    DECLARE @nombreMotivo      NVARCHAR(200);
    DECLARE @motivoTexto       NVARCHAR(500);
    DECLARE @idEstadoRechazada UNIQUEIDENTIFIER;
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @existeSolicitud   BIT = 0;
    DECLARE @solicitudFinal    BIT = 0;
    DECLARE @fechaCancelacion  DATETIME2(0) = NULL;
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

        -- PASO 5: motivo del catalogo (SES_019)
        IF @estadoResultado = 1
        BEGIN
            SELECT @nombreMotivo = m.nombre
            FROM dbo.uv_motivo_cancelacion_sesion m
            WHERE m.codigo = LTRIM(RTRIM(@codigoMotivo)) AND m.estaActivo = 1;

            IF @nombreMotivo IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_019', @p_param1 = @codigoMotivo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 6: observacion recortada dentro del maximo parametrizado (SES_021)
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

        -- PASO 7: tipo manual de cancelacion y estado final de rechazo (por bandera de catalogo)
        IF @estadoResultado = 1
        BEGIN
            SELECT @idTipoManual = t.id
            FROM dbo.uv_tipo_cancelacion_sesion t
            WHERE t.codigo = @codigoTipoCancelacion AND t.esAutomatica = 0;

            SELECT TOP 1 @idEstadoRechazada = e.id
            FROM dbo.uv_estado_solicitud_sesion e
            WHERE e.esFinal = 1 AND e.esAprobada = 0
            ORDER BY e.orden;

            IF @idTipoManual IS NULL OR @idEstadoRechazada IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_001', @p_param1 = 'TipoCancelacionSesion(SESION/CODIGO_TIPO_CANCELACION_COORDINADOR)/EstadoSolicitudSesion(esFinal = 1, esAprobada = 0)',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 8: escritura atomica bajo el bloqueo de la sesion
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_rechazar_solicitud_sesion;
                SET @savepointCreado = 1;
            END

            SELECT @idGrupo = s.grupo
            FROM dbo.Sesion s WITH (UPDLOCK, HOLDLOCK)
            WHERE s.id = @idSesionDefecto;

            SELECT @existeSolicitud = 1, @solicitudFinal = e.esFinal
            FROM dbo.uv_solicitud_sesion_registro ss
            INNER JOIN dbo.uv_estado_solicitud_sesion e ON e.id = ss.idEstado
            WHERE ss.idSesion = @idSesionDefecto;

            IF @existeSolicitud = 0
            BEGIN
                SET @codigoRechazo = 'SES_025';
            END
            ELSE IF @solicitudFinal = 1
            BEGIN
                SET @codigoRechazo = 'SES_024';
            END
            ELSE IF EXISTS (SELECT 1 FROM dbo.uv_sesion_cancelacion sc WHERE sc.idSesion = @idSesionDefecto)
            BEGIN
                SET @codigoRechazo = 'SES_011';
            END

            IF @codigoRechazo IS NULL
            BEGIN
                SET @fechaCancelacion = SYSUTCDATETIME();
                SET @motivoTexto = CONCAT(@prefijoMotivo, N': ', @nombreMotivo, CASE WHEN @observacionLimpia IS NULL THEN N'' ELSE CONCAT(N': ', @observacionLimpia) END);

                INSERT INTO dbo.SesionCancelacion (sesion, tipoCancelacion, motivo, diaFestivo, usuarioEjecutor, fechaCancelacionUtc, idCorrelacion)
                VALUES (@idSesionDefecto, @idTipoManual, @motivoTexto, NULL, @idUsuarioEjecutorDefecto, @fechaCancelacion, @idCorrelacionDefecto);

                UPDATE dbo.SesionSolicitud
                SET idEstado = @idEstadoRechazada,
                    usuarioResolucion = @idUsuarioEjecutorDefecto,
                    fechaResolucionUtc = @fechaCancelacion,
                    observacion = @observacionLimpia
                WHERE sesion = @idSesionDefecto;

                SELECT @totalActivos = COUNT(1)
                FROM dbo.uv_estudiante_grupo eg
                WHERE eg.idGrupo = @idGrupo AND eg.codigoEstadoEstudiante = @codigoMatriculaActiva;

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SES_027', @p_param1 = @idSesionDefecto,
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
        -- PASO 9: error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_rechazar_solicitud_sesion;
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
        idSesion                = CASE WHEN @estadoResultado = 1 THEN @idSesionDefecto ELSE NULL END,
        idGrupo                 = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        fechaCancelacionUtc     = CASE WHEN @estadoResultado = 1 THEN @fechaCancelacion ELSE NULL END,
        totalEstudiantesActivos = CASE WHEN @estadoResultado = 1 THEN @totalActivos ELSE NULL END;
END;
GO
GO
PRINT 'MIGRACION 130 UP: completada';
GO
