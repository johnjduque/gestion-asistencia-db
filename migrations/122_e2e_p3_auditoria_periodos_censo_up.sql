-- ============================================================================
-- MIGRACION UP 122: E2E P3: auditoria unica de revisiones (N10), cierreEjecutado en periodos (F-23) y busqueda del censo (V2B-229)
--   * usp_decidir_revision_cancelacion y usp_resolver_revision_cancelacion dejan de insertar en AuditoriaEvento: la auditoria la registra el
--     controlador (@AuditableOperation), patron de las demas operaciones; antes quedaba doble (UTC en mayuscula y -05:00 en minuscula).
--   * uv_periodo_academico agrega la columna final cierreEjecutado (cierre masivo ya corrido).
--   * usp_consultar_directorio_estudiantes_paginado agrega @busqueda (nombre, correo o documento) como ultimo parametro opcional.
--   Los bloques de objetos son copia literal de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente. Requiere la 121 aplicada.
--   Down: 122_e2e_p3_auditoria_periodos_censo_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 122 UP: E2E P3: auditoria unica de revisiones (N10), cierreEjecutado en periodos (F-23) y busqueda del censo (V2B-229)';
GO
-- >>> schema/stored-procedures/usp_decidir_revision_cancelacion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_decidir_revision_cancelacion (CULM-001 C.1, HU026C; CONTRACT §2.5.6, SUPUESTO-C-07..C-09)
--
-- Decision del docente TITULAR sobre una revision de cancelacion: MANTENER o PROPONER (con motivo). Comando con tupla canonica +
-- idRevision, codigoEstadoAnterior, codigoEstadoNuevo, codigoDecision, sinCambios, idGrupo, idEstudianteGrupo, idEstudiante,
-- porcentajeActual, tipoPlantillaNotificacion, codigoPerfilResolutor, esEscalamiento. Las transiciones salen de
-- TransicionRevisionCancelacion. PROPONER exige umbral de perdida vigente y un resolutor disponible
-- (ufn_revision_cancelacion_resolutores, que excluye a quien propone). DEC-065 (1): la decision final es del coordinador; no hay
-- escalamiento al decano. Si no hay ningun coordinador disponible responde RCN_013 sin cambios; esEscalamiento se conserva y es siempre 0.
-- Codigos: RCN_001..RCN_008, RCN_011, RCN_013, GEN_002, SYS_001. Bloqueo: RevisionCancelacion (UPDLOCK, HOLDLOCK).
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): PASO n, IF con BEGIN/END, IIF en lugar de ISNULL y lecturas sin bloqueo por vistas uv_* (antes,
-- las tablas). La lectura con UPDLOCK, HOLDLOCK de dbo.RevisionCancelacion y las escrituras siguen en las tablas. Mismo resultado.
-- E2E P3 N10: sin INSERT en AuditoriaEvento; la auditoria de la decision la registra el controlador (@AuditableOperation DECIDIR_REVISION_CANCELACION), como las demas operaciones; antes quedaba doble.
CREATE OR ALTER PROCEDURE [dbo].[usp_decidir_revision_cancelacion]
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

    DECLARE @idEstadoActual UNIQUEIDENTIFIER, @codigoEstadoActual NVARCHAR(20), @nombreEstadoActual NVARCHAR(60), @decisionPrevia NVARCHAR(20);
    DECLARE @idEstudianteGrupo UNIQUEIDENTIFIER, @idGrupo UNIQUEIDENTIFIER, @idEstudiante UNIQUEIDENTIFIER, @codigoMatricula NVARCHAR(50);
    DECLARE @idTransicion UNIQUEIDENTIFIER, @idEstadoDestino UNIQUEIDENTIFIER, @codigoEstadoDestino NVARCHAR(20), @exigeUmbral BIT, @exigeResolutor BIT;
    DECLARE @codigoMensajeTransicion VARCHAR(100), @plantilla VARCHAR(60);
    DECLARE @porcentaje DECIMAL(5,2), @umbral DECIMAL(5,2);
    DECLARE @perfilResolutor NVARCHAR(20) = NULL, @huella VARBINARY(32) = NULL;
    DECLARE @sinCambios BIT = 0;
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
        -- PASO 4: Validar perfil del ejecutor (DOCENTE)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'DO', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: Validar decision y motivo
        -- RCN_002 decision del docente; RCN_003 motivo
        IF @estadoResultado = 1 AND NOT EXISTS (SELECT 1 FROM dbo.uv_transicion_revision_cancelacion t WHERE t.codigoDecision = @decision AND t.esDecisionResolutor = 0)
        BEGIN
            SELECT @err = 'RCN_002', @e1 = @decision;
        END
        IF @estadoResultado = 1 AND @err IS NULL AND (@motivoLimpio IS NULL OR LEN(@motivoLimpio) < @motivoMin OR LEN(@motivoLimpio) > @motivoMax)
        BEGIN
            SELECT @err = 'RCN_003', @e1 = CONVERT(NVARCHAR(20), @motivoMin), @e2 = CONVERT(NVARCHAR(20), @motivoMax);
        END

        IF @estadoResultado = 1 AND @err IS NULL
        BEGIN
            -- PASO 6: Transaccion propia o punto de guardado
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_decidir_revision;
                SET @savepointCreado = 1;
            END

            -- PASO 7: Bloquear la revision del docente (RCN_001)
            SELECT @idEstadoActual = r.estado, @idEstudianteGrupo = r.estudianteGrupo, @decisionPrevia = r.codigoDecisionDocente,
                   @idGrupo = g.id, @idEstudiante = eg.idEstudiante, @codigoMatricula = ee.codigo
            FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = r.estudianteGrupo
            INNER JOIN dbo.uv_estado_estudiante_grupo ee ON ee.id = eg.idEstado
            INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo
            INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
            WHERE r.id = @idRevisionDefecto AND d.idUsuario = @idUsuarioEjecutorDefecto;

            IF @idEstadoActual IS NULL
            BEGIN
                SELECT @err = 'RCN_001', @e1 = CONVERT(NVARCHAR(36), @idRevisionDefecto), @e2 = CONVERT(NVARCHAR(36), @idUsuarioEjecutorDefecto);
            END
            ELSE
            BEGIN
                -- PASO 8: Estado, porcentaje, umbral y matricula (RCN_005)
                SELECT @codigoEstadoActual = es.codigo, @nombreEstadoActual = es.nombre FROM dbo.uv_estado_revision_cancelacion es WHERE es.id = @idEstadoActual;
                SELECT @porcentaje = rs.porcentajeInasistencia FROM dbo.uv_resumen_asistencia_estudiante_grupo rs WHERE rs.idEstudianteGrupo = @idEstudianteGrupo;
                SELECT TOP 1 @umbral = dbo.ufn_umbral_alerta_inasistencia(t.id) FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1;
                SET @ahora = CAST(SYSUTCDATETIME() AS DATETIME2(3));

                IF @codigoMatricula <> @codigoInscrita
                BEGIN
                    SELECT @err = 'RCN_005', @e1 = CONVERT(NVARCHAR(36), @idEstudianteGrupo), @e2 = @codigoMatricula;
                END

                -- PASO 9: Idempotencia o transicion del catalogo (RCN_004, RCN_006, RCN_013)
                -- Idempotencia: la misma decision que dejo el estado actual
                IF @err IS NULL AND @decisionPrevia = @decision
                   AND EXISTS (SELECT 1 FROM dbo.uv_transicion_revision_cancelacion t WHERE t.codigoDecision = @decision AND t.esDecisionResolutor = 0 AND t.idEstadoDestino = @idEstadoActual)
                BEGIN
                    SET @sinCambios = 1;
                    SELECT @codigoMensajeOk = 'RCN_011', @p1ok = CONVERT(NVARCHAR(36), @idRevisionDefecto), @p2ok = @codigoEstadoActual;
                END
                ELSE IF @err IS NULL
                BEGIN
                    SELECT @idTransicion = t.id, @idEstadoDestino = t.idEstadoDestino, @exigeUmbral = t.exigeUmbralPerdida, @exigeResolutor = t.exigeResolutorDisponible,
                           @codigoMensajeTransicion = t.codigoMensajeExito, @plantilla = t.tipoPlantillaNotificacion
                    FROM dbo.uv_transicion_revision_cancelacion t
                    WHERE t.idEstadoOrigen = @idEstadoActual AND t.codigoDecision = @decision AND t.esDecisionResolutor = 0;
                    IF @idTransicion IS NULL
                    BEGIN
                        SELECT @err = 'RCN_004', @e1 = @nombreEstadoActual, @e2 = @decision;
                    END
                    ELSE IF @exigeUmbral = 1 AND (@porcentaje IS NULL OR @umbral IS NULL OR @porcentaje < @umbral)
                    BEGIN
                        SELECT @err = 'RCN_006', @e1 = CONVERT(NVARCHAR(20), @porcentaje), @e2 = CONVERT(NVARCHAR(20), @umbral);
                    END
                    ELSE
                    BEGIN
                        IF @exigeResolutor = 1
                        BEGIN
                            SELECT f.idUsuario, f.codigoPerfil INTO #culmc_res
                            FROM dbo.ufn_revision_cancelacion_resolutores(@idEstudianteGrupo, @idUsuarioEjecutorDefecto) f;
                            IF NOT EXISTS (SELECT 1 FROM #culmc_res)
                            BEGIN
                                SELECT @err = 'RCN_013', @e1 = CONVERT(NVARCHAR(36), @idEstudianteGrupo);
                            END
                            ELSE
                            BEGIN
                                SET @perfilResolutor = N'COORDINADOR';
                                SELECT @huella = HASHBYTES('SHA2_256', STRING_AGG(CONVERT(VARCHAR(36), x.idUsuario), ',') WITHIN GROUP (ORDER BY CONVERT(VARCHAR(36), x.idUsuario)))
                                FROM (SELECT DISTINCT idUsuario FROM #culmc_res) x;
                            END
                        END

                        IF @err IS NULL
                        BEGIN
                            -- PASO 10: Aplicar la decision: revision, historial y auditoria
                            UPDATE dbo.RevisionCancelacion
                            SET estado = @idEstadoDestino,
                                codigoDecisionDocente = @decision, motivoDocente = @motivoLimpio, usuarioDecisionDocente = @idUsuarioEjecutorDefecto,
                                porcentajeDecisionDocente = @porcentaje, fechaDecisionDocenteUtc = @ahora,
                                codigoPerfilResolutorActual = @perfilResolutor, huellaResolutoresActual = @huella,
                                fechaEscalamientoUtc = NULL,
                                codigoDecisionResolucion = NULL, motivoResolucion = NULL, usuarioResolucion = NULL, codigoPerfilResolucion = NULL,
                                programaResolucion = NULL, porcentajeResolucion = NULL, fechaResolucionUtc = NULL,
                                fechaActualizacionUtc = @ahora
                            WHERE id = @idRevisionDefecto;

                            INSERT INTO dbo.RevisionCancelacionHistorial (id, revision, estadoAnterior, estadoNuevo, codigoEvento, motivo, usuarioActor, codigoPerfilActor,
                                codigoPerfilResolutor, porcentajeInasistencia, fechaUtc, idCorrelacion)
                            VALUES (NEWID(), @idRevisionDefecto, @idEstadoActual, @idEstadoDestino, @decision, @motivoLimpio, @idUsuarioEjecutorDefecto, N'DOCENTE',
                                    @perfilResolutor, @porcentaje, @ahora, @idCorrelacionDefecto);

                            SELECT @codigoEstadoDestino = codigo FROM dbo.uv_estado_revision_cancelacion WHERE id = @idEstadoDestino;

                            SELECT @codigoMensajeOk = @codigoMensajeTransicion, @p1ok = CONVERT(NVARCHAR(36), @idRevisionDefecto), @p2ok = NULL;
                        END
                    END
                END
            END

            -- PASO 11: Confirmar o liberar la transaccion
            IF @err IS NULL
            BEGIN
                SELECT @codigoEstadoAnteriorOut = @codigoEstadoActual,
                       @codigoEstadoNuevoOut = IIF(@sinCambios = 1, @codigoEstadoActual, @codigoEstadoDestino);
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

        -- PASO 12: Mensaje de rechazo o de exito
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
        -- PASO 13: Error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_decidir_revision;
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

    -- PASO 14: Resultado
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
        idGrupo                   = IIF(@estadoResultado = 1, @idGrupo, NULL),
        idEstudianteGrupo         = IIF(@estadoResultado = 1, @idEstudianteGrupo, NULL),
        idEstudiante              = IIF(@estadoResultado = 1, @idEstudiante, NULL),
        porcentajeActual          = IIF(@estadoResultado = 1, @porcentaje, NULL),
        tipoPlantillaNotificacion = IIF(@estadoResultado = 1 AND @sinCambios = 0, @plantilla, NULL),
        codigoPerfilResolutor     = IIF(@estadoResultado = 1, @perfilResolutor, NULL),
        esEscalamiento            = IIF(@estadoResultado = 1, CAST(0 AS BIT), NULL);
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
                                estadoMatriculaAnterior = IIF(@cambioMatricula = 1, @estadoMatriculaActualId, estadoMatriculaAnterior),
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
-- >>> schema/views/uv_periodo_academico.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CIERRE-W2A (punto 4): `estado` resuelto en la base con la fecha local institucional (TIEMPO/ZONA_HORARIA_SQLSERVER), igual que
-- uv_grupo: aun no inicia, vigente hoy o ya termino. El cliente no deduce el estado con su reloj.
-- DEUDA-001 P2 / TD-115: los tres valores salen de CatalogoParametro (PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO;
-- seed 90), sin literales; los SP que comparan el estado leen los mismos parametros con la misma funcion (auditoria P2 I-3: sin
-- parametro la vista da cadena vacia, igual que ufn_obtener_parametro, y los consumidores fallan cerrado con CAT_009).
-- E2E P3 F-23: cierreEjecutado = 1 cuando el cierre masivo del periodo ya corrio (PeriodoAcademico.fechaCierreUtc); el selector de cierre masivo
-- lo usa para no ofrecer un periodo ya cerrado. El estado (por fechas) no cambia.
CREATE OR ALTER  VIEW [dbo].[uv_periodo_academico]
AS
SELECT		id = pa.id,
			idInstitucion = i.id,
			nombreInstitucion = i.nombre,
			nombre = pa.nombre,
			codigo = pa.codigo,
			fechaInicio = pa.fechaInicio,
			fechaFin = pa.fechaFin,
			anio = pa.anio,
			estado = CASE WHEN t.fechaLocalInstitucional < pa.fechaInicio THEN e.estadoPlaneacion
			              WHEN t.fechaLocalInstitucional > pa.fechaFin THEN e.estadoCerrado
			              ELSE e.estadoActivo END,
			cierreEjecutado = CAST(CASE WHEN pa.fechaCierreUtc IS NULL THEN 0 ELSE 1 END AS BIT)

FROM		PeriodoAcademico pa
INNER JOIN	uv_institucion i
ON			pa.institucion = i.id
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE COALESCE(
            (SELECT TOP 1 valor
             FROM dbo.CatalogoParametro
             WHERE grupo = 'TIEMPO'
               AND clave = 'ZONA_HORARIA_SQLSERVER'
               AND estaActivo = 1),
            'SA Pacific Standard Time'
        ) AS DATE
    )
) t
CROSS APPLY (
    SELECT estadoPlaneacion = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
           estadoActivo     = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
           estadoCerrado    = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20))
) e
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
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @textoNombre NVARCHAR(100) = NULLIF(TRIM(@nombre), N'');
    DECLARE @textoCorreo NVARCHAR(100) = NULLIF(TRIM(@correo), N'');
    DECLARE @patronNombre NVARCHAR(320) = IIF(@textoNombre IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoNombre), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
    DECLARE @patronCorreo NVARCHAR(320) = IIF(@textoCorreo IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoCorreo), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
    DECLARE @textoBusqueda NVARCHAR(100) = NULLIF(TRIM(@busqueda), N'');
    DECLARE @patronBusquedaMay NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronBusquedaMin NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @filtroAcademico BIT = IIF(@idInstitucion IS NULL AND @idFacultad IS NULL AND @idPrograma IS NULL AND @idGrupo IS NULL, 0, 1);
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

        SET @ejecutorActivo = IIF(EXISTS (SELECT 1 FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEjecutor AND u.estaActivoUsuario = 1), 1, 0);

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
PRINT 'MIGRACION 122 UP: completada';
GO
