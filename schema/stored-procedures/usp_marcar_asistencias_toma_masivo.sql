USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_asistencias_toma_masivo (PAG-SERVIDOR lote 6, 2026-12-07; POST /tomas/{id}/asistencias/masivas)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con tupla canonica + idToma, idSesion, idGrupo, totalRegistros
-- (NULL si estadoResultado = 0).
--
-- Acciones masivas de la toma resueltas en la BD (antes el navegador marcaba fila por fila con la lista completa y luego
-- enviaba el lote). Mismas reglas que usp_registrar_asistencias_toma: docente titular (GEN_002, SEC_001, TOM_001, SEC_002),
-- ventana [inicio - TOLERANCIA, fin + MARGEN) al escribir y al confirmar (SES_007..010), registro manual del docente
-- (registradoPorEstudiante = 0) y exito TOM_010 con la cantidad de estudiantes cambiados.
--   @accion = PRESENTES: cada matricula ACTIVA cuyo estado en la toma no es AN ni EX (sin registro o SJC) pasa a AN; las excusas
--             se respetan.
--   @accion = FALTANTES: cada matricula ACTIVA sin registro en la toma pasa a SJC.
--   Otro valor: GEN_002. Sin estudiantes por cambiar: exito con totalRegistros = 0 (no escribe).
-- Los estudiantes se eligen con la toma bloqueada, para que un registro concurrente no quede fuera ni se pise dos veces.
-- Bloqueos: Sesion (ventana) -> TomaAsistencia -> EstudianteGrupo -> Asistencia -> DetalleAsistencia.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_asistencias_toma_masivo]
(
    @idToma            UNIQUEIDENTIFIER,
    @accion            VARCHAR(20),
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @huboEscritura          BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @toleranciaMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @codigoActiva      NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @accionNormalizada VARCHAR(20) = UPPER(TRIM(@accion));
    DECLARE @codigoDestino     NVARCHAR(5);
    DECLARE @idSesion          UNIQUEIDENTIFIER;
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @totalEstudiantes  INT = 0;
    DECLARE @iterador          INT = 1;
    DECLARE @idEstudianteActual UNIQUEIDENTIFIER;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);

    DECLARE @EstudiantesATrabajar TABLE (secuencia INT IDENTITY(1,1), idEstudiante UNIQUEIDENTIFIER NOT NULL);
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

        -- PASO 2: Ejecutor, perfil docente, toma existente y titularidad (GEN_002, SEC_001, TOM_001, SEC_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupo OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 3: Accion del catalogo cerrado (GEN_002)
        IF @estadoResultado = 1
        BEGIN
            SET @codigoDestino = CASE @accionNormalizada WHEN 'PRESENTES' THEN N'AN' WHEN 'FALTANTES' THEN N'SJC' ELSE NULL END;
            IF @codigoDestino IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'accion',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: Escritura atomica: ventana, bloqueo de la toma, eleccion de estudiantes, sincronizacion y ventana al confirmar
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_asistencias_toma_masivo;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_validar_sesion_ventana_registro_interno
                @idSesion = @idSesion, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos;

            -- PASO 5: Con la toma bloqueada, estudiantes activos que la accion cambia
            IF @estadoResultado = 1
            BEGIN
                SELECT @idSesion = t.sesion FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK) WHERE t.id = @idTomaDefecto;

                INSERT INTO @EstudiantesATrabajar (idEstudiante)
                SELECT eg.idEstudiante
                FROM dbo.uv_estudiante_grupo eg
                OUTER APPLY (
                    SELECT TOP 1 codigo = rc.codigo
                    FROM dbo.uv_asistencia_registro a
                    INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = @idTomaDefecto
                    LEFT JOIN dbo.uv_razon_causa rc ON rc.id = da.idRazonCausa
                    WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = @idSesion
                ) d
                WHERE eg.idGrupo = @idGrupo
                  AND eg.codigoEstadoEstudiante = @codigoActiva
                  AND ((@codigoDestino = N'AN' AND (d.codigo IS NULL OR d.codigo NOT IN (N'AN', N'EX')))
                       OR (@codigoDestino = N'SJC' AND d.codigo IS NULL))
                ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC;
                SELECT @totalEstudiantes = COUNT(1) FROM @EstudiantesATrabajar;
            END

            -- PASO 6: Sincronizacion por estudiante (registro manual del docente)
            WHILE @iterador <= @totalEstudiantes AND @estadoResultado = 1
            BEGIN
                SELECT @idEstudianteActual = idEstudiante FROM @EstudiantesATrabajar WHERE secuencia = @iterador;
                SET @huboEscritura = 1;
                EXEC dbo.usp_sincronizar_asistencia_estudiante_interno
                    @idEstudiante = @idEstudianteActual, @idSesion = @idSesion, @codigoEstado = @codigoDestino,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @idToma = @idTomaDefecto, @registradoPorEstudiante = 0, @soloSiNoExiste = 0, @idUsuarioEjecutor = @idUsuarioEjecutorDefecto;
                SET @iterador += 1;
            END

            -- PASO 7: La ventana debe seguir abierta en el punto de confirmacion
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_validar_sesion_ventana_registro_interno
                    @idSesion = @idSesion, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos;
            END

            -- PASO 8: Mensaje de exito (TOM_010)
            IF @estadoResultado = 1
            BEGIN
                SET @p1 = CONVERT(NVARCHAR(36), @idTomaDefecto);
                SET @p2 = CONVERT(NVARCHAR(20), @totalEstudiantes);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_010', @p_param1 = @p1, @p_param2 = @p2,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- PASO 9: Confirmar o revertir la transaccion propia o el punto de guardado
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1 AND (@estadoResultado = 1 OR @huboEscritura = 0)
                BEGIN
                    COMMIT TRANSACTION;
                END
                ELSE IF XACT_STATE() <> 0
                BEGIN
                    ROLLBACK TRANSACTION;
                END
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND XACT_STATE() = 1 AND @estadoResultado = 0 AND @huboEscritura = 1
            BEGIN
                ROLLBACK TRANSACTION sp_asistencias_toma_masivo;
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
            ROLLBACK TRANSACTION sp_asistencias_toma_masivo;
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
        idToma                  = CASE WHEN @estadoResultado = 1 THEN @idTomaDefecto ELSE NULL END,
        idSesion                = CASE WHEN @estadoResultado = 1 THEN @idSesion ELSE NULL END,
        idGrupo                 = CASE WHEN @estadoResultado = 1 THEN @idGrupo ELSE NULL END,
        totalRegistros          = CASE WHEN @estadoResultado = 1 THEN @totalEstudiantes ELSE NULL END;
END;
GO
