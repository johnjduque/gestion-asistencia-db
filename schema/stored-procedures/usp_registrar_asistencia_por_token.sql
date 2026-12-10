USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_registrar_asistencia_por_token (CULM-001 B.2, HU176; CONTRACT §2.8.3, DEC-015, NB-4)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con tupla canonica + idToma, idSesion, idGrupo, nombreAsignatura,
-- nombreGrupo, numeroSesion, numeroToma, yaRegistrado, fechaRegistroUtc (NULL si estadoResultado = 0).
--
-- El estudiante autenticado (@idUsuarioEjecutor = Usuario.id) registra su asistencia (AN) en la toma del token o del PIN:
--   correlacion -> GEN_002 sin ejecutor -> RBAC ESTUDIANTE -> estudiante del usuario -> resolucion del token/PIN (AQR_007 /
--   AQR_001) -> transaccion -> ventana con ASISTENCIA/TOLERANCIA_MINUTOS y MARGEN_RETARDO_MINUTOS (bloquea Sesion; cancelada
--   SES_010) -> toma abierta (AQR_005) -> matricula A en el grupo de la toma (AQR_004: un estudiante de otro grupo nunca
--   escribe) -> usp_sincronizar_asistencia_estudiante_interno(@idToma, @registradoPorEstudiante = 1, @soloSiNoExiste = 1).
-- Concurrencia: la fechaRegistroUtc se lee por las claves unicas (estudianteGrupo, sesion) y (asistencia, toma) de la fila propia.
-- Una lectura por toma recorre los detalles insertados y aun sin confirmar de los demas estudiantes y, con N registros
-- concurrentes, cada transaccion espera a otra (interbloqueo 1205 sobre la PK de DetalleAsistencia).
-- Idempotente por (estudiante, toma): si ya habia detalle responde AQR_008 con yaRegistrado = 1 y no cambia una marca previa
-- del docente. Exito AQR_009. La red del campus (CIDR), el interruptor y los limites los aplica el backend antes de llamar.
-- ============================================================================
-- SKILLS-BD lote 12 (2026-11-26): PASO n, IF con BEGIN/END y lecturas sin bloqueo por vistas uv_* (antes, las tablas), salvo las dos busquedas con FORCESEEK de la fila propia.
-- Las lecturas con UPDLOCK/HOLDLOCK y las escrituras siguen en las tablas. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_registrar_asistencia_por_token]
(
    @tokenHash         VARBINARY(32) = NULL,
    @pin               NCHAR(6) = NULL,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @escrituraIntentada     BIT = 0;  -- SKILLS-BD lote 16: el nucleo de escritura ya se invoco
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @toleranciaMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @codigoPresente    NVARCHAR(5) = CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'CODIGO_RAZON_PRESENTE') AS NVARCHAR(5));
    DECLARE @codigoActiva      NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @idEstudiante      UNIQUEIDENTIFIER;
    DECLARE @idEstudianteGrupo UNIQUEIDENTIFIER;
    DECLARE @idAsistenciaPropia UNIQUEIDENTIFIER;
    DECLARE @idTokenAsistencia UNIQUEIDENTIFIER;
    DECLARE @idToma            UNIQUEIDENTIFIER;
    DECLARE @idSesion          UNIQUEIDENTIFIER;
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @codigoRechazo     VARCHAR(20);
    DECLARE @tomaAbierta       BIT;
    DECLARE @detalleCreado     BIT;
    DECLARE @yaRegistrado      BIT;
    DECLARE @fechaRegistro     DATETIME2(0);
    DECLARE @nombreAsignatura  NVARCHAR(200);
    DECLARE @nombreGrupo       NVARCHAR(300);
    DECLARE @numeroSesion      INT;
    DECLARE @numeroToma        SMALLINT;
    DECLARE @codigoMensaje     VARCHAR(20);
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
    DECLARE @mensajeUsuarioInterno   NVARCHAR(4000);  -- SKILLS-BD lote 2: triplete del nucleo interno
    DECLARE @mensajeTecnicoInterno   NVARCHAR(4000);
    DECLARE @estadoInterno           BIT;
    DECLARE @mensajeErrorInterno     NVARCHAR(2048);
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
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: Validar perfil del ejecutor (ESTUDIANTE)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'ES', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Estudiante del ejecutor y token o PIN vigente (rechazo del nucleo)
        IF @estadoResultado = 1
        BEGIN
            SELECT @idEstudiante = e.id FROM dbo.uv_estudiante_identidad e WHERE e.idUsuario = @idUsuarioEjecutorDefecto;

            EXEC dbo.usp_resolver_token_asistencia_interno
                @tokenHash = @tokenHash, @pin = @pin, @idCorrelacion = @idCorrelacionDefecto,
                @idTokenAsistencia = @idTokenAsistencia OUTPUT, @idToma = @idToma OUTPUT, @idSesion = @idSesion OUTPUT,
                @idGrupo = @idGrupo OUTPUT, @codigoRechazo = @codigoRechazo OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioInterno OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoInterno OUTPUT,
                @estadoResultado = @estadoInterno OUTPUT;
            IF @estadoInterno = 0
            BEGIN
                SET @mensajeErrorInterno = LEFT(@mensajeTecnicoInterno, 2048);
                THROW 52524, @mensajeErrorInterno, 1;
            END

            IF @codigoRechazo IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = @codigoRechazo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 5: Transaccion propia o punto de guardado y ventana de registro (bloqueo compartido de la sesion)
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_asistencia_por_token;
                SET @savepointCreado = 1;
            END

            -- Ventana con tolerancia y margen (bloqueo COMPARTIDO de Sesion, alternativa NB-4: los 40 registros de un grupo no se
            -- serializan; la cancelacion sigue serializada contra ellos; sesion cancelada SES_010)
            EXEC dbo.usp_validar_sesion_ventana_registro_interno
                @idSesion = @idSesion, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos, @bloqueoCompartido = 1;

            -- PASO 6: Toma abierta (AQR_005)
            IF @estadoResultado = 1
            BEGIN
                SELECT @tomaAbierta = CASE WHEN t.fechaCierreUtc IS NULL THEN 1 ELSE 0 END, @numeroToma = t.numero
                FROM dbo.uv_toma_asistencia_registro t WHERE t.id = @idToma;
                IF @tomaAbierta = 0
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'AQR_005', @p_param1 = @idToma,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END

            -- PASO 7: Matricula activa en el grupo de la toma (AQR_004)
            -- Matricula A del estudiante en el grupo de la toma: un estudiante de otro grupo nunca escribe
            -- (SKILLS-BD lote 16: TOP 1 con ORDER BY para que la fila elegida sea determinista si hubiera dos matriculas activas)
            IF @estadoResultado = 1 AND @idEstudiante IS NOT NULL
            BEGIN
                SELECT TOP 1 @idEstudianteGrupo = eg.id
                FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_estado_estudiante_grupo e ON e.id = eg.idEstado
                WHERE eg.idEstudiante = @idEstudiante AND eg.idGrupo = @idGrupo AND e.codigo = @codigoActiva
                ORDER BY eg.id;
            END

            IF @estadoResultado = 1 AND @idEstudianteGrupo IS NULL
            BEGIN
                SET @p1 = CONVERT(NVARCHAR(36), @idEstudiante);
                SET @p2 = CONVERT(NVARCHAR(36), @idGrupo);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'AQR_004', @p_param1 = @p1, @p_param2 = @p2,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END

            -- PASO 8: Registrar la asistencia una sola vez (AQR_009) o informar que ya estaba (AQR_008)
            IF @estadoResultado = 1
            BEGIN
                SET @escrituraIntentada = 1;
                EXEC dbo.usp_sincronizar_asistencia_estudiante_interno
                    @idEstudiante = @idEstudiante, @idSesion = @idSesion, @codigoEstado = @codigoPresente,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @idToma = @idToma, @registradoPorEstudiante = 1, @soloSiNoExiste = 1, @idUsuarioEjecutor = @idUsuarioEjecutorDefecto,
                    @detalleCreado = @detalleCreado OUTPUT;

                IF @estadoResultado = 1
                BEGIN
                    SET @yaRegistrado = CASE WHEN @detalleCreado = 1 THEN 0 ELSE 1 END;
                    -- Dos busquedas forzadas por las claves unicas de la fila propia: un join por toma o un recorrido de la PK de
                    -- DetalleAsistencia (plan que el optimizador elige con pocas filas) espera las filas aun sin confirmar de los
                    -- demas estudiantes y encadena bloqueos con N registros concurrentes. SKILLS-BD lote 12: estas dos lecturas siguen en
                    -- las tablas porque la pista FORCESEEK es parte del control de concurrencia (docs/arquitectura/excepciones-skills-bd.md).
                    SELECT @idAsistenciaPropia = a.id
                    FROM dbo.Asistencia a WITH (FORCESEEK)
                    WHERE a.estudianteGrupo = @idEstudianteGrupo AND a.sesion = @idSesion;
                    SELECT @fechaRegistro = da.fechaRegistroUtc
                    FROM dbo.DetalleAsistencia da WITH (FORCESEEK)
                    WHERE da.asistencia = @idAsistenciaPropia AND da.toma = @idToma;
                    SELECT @nombreAsignatura = g.nombreAsignatura, @nombreGrupo = g.nombre, @numeroSesion = s.numero
                    FROM dbo.uv_sesion_registro s INNER JOIN dbo.uv_grupo g ON g.id = s.idGrupo
                    WHERE s.id = @idSesion;

                    SET @p1 = CONVERT(NVARCHAR(36), @idEstudiante);
                    SET @p2 = CONVERT(NVARCHAR(36), @idToma);
                    SET @codigoMensaje = CASE WHEN @yaRegistrado = 1 THEN 'AQR_008' ELSE 'AQR_009' END;
                    EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = @codigoMensaje, @p_param1 = @p1, @p_param2 = @p2,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                END
            END

            -- PASO 9: Confirmar o revertir. Un rechazo o fallo de negocio revierte todo lo escrito en este registro (SKILLS-BD lote 16:
            -- antes se confirmaba lo alcanzado, p. ej. una cabecera Asistencia sin detalle si el nucleo fallaba entre las dos
            -- escrituras); con transaccion del llamador se vuelve al punto de guardado solo si el nucleo llego a escribir (los rechazos
            -- previos no escriben, y asi un llamador con INSERT-EXEC no recibe el error 3915 por un rechazo de negocio)
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1 AND @estadoResultado = 1
                BEGIN
                    COMMIT TRANSACTION;
                END
                ELSE IF XACT_STATE() <> 0
                BEGIN
                    ROLLBACK TRANSACTION;
                END
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND @escrituraIntentada = 1 AND @estadoResultado = 0 AND XACT_STATE() = 1
            BEGIN
                ROLLBACK TRANSACTION sp_asistencia_por_token;
                SET @savepointCreado = 0;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 10: Error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_asistencia_por_token;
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

    -- PASO 11: Resultado
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idToma                  = CASE WHEN @estadoResultado = 1 THEN @idToma ELSE NULL END,
        idSesion                = CASE WHEN @estadoResultado = 1 THEN @idSesion ELSE NULL END,
        idGrupo                 = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        nombreAsignatura        = CASE WHEN @estadoResultado = 1 THEN @nombreAsignatura ELSE NULL END,
        nombreGrupo             = CASE WHEN @estadoResultado = 1 THEN @nombreGrupo ELSE NULL END,
        numeroSesion            = CASE WHEN @estadoResultado = 1 THEN @numeroSesion ELSE NULL END,
        numeroToma              = CASE WHEN @estadoResultado = 1 THEN @numeroToma ELSE NULL END,
        yaRegistrado            = CASE WHEN @estadoResultado = 1 THEN @yaRegistrado ELSE NULL END,
        fechaRegistroUtc        = CASE WHEN @estadoResultado = 1 THEN @fechaRegistro ELSE NULL END;
END;
GO
