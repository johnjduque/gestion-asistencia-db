-- ============================================================================
-- MIGRACION UP 98: depuracion de soportes en borrador (DEUDA-001 P1: TD-CULM001-D-04)
--   * Parametros ARCHIVO/ESTADO_HUERFANO (ORPHAN) y ARCHIVO/DIAS_DEPURACION_BORRADOR (7) y mensaje ARC_007 (seed 89).
--   * usp_consultar_soportes_borrador_vencidos (READ_QUERY_RESULTSET) y usp_marcar_soporte_huerfano (comando canonico): base de la
--     depuracion de soportes en borrador que hara la tarea programada del backend.
--   Los bloques son copia literal de schema/. Idempotente. Down: 98_deuda001_p1_depuracion_soportes_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 98 UP: depuracion de soportes en borrador (DEUDA-001 P1: TD-CULM001-D-04)';
GO
-- >>> schema/seed/89_deuda001_p1_soportes_depuracion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-001 P1 / TD-CULM001-D-04 (migracion 98): depuracion de soportes en borrador (DRAFT) que nunca se adjuntaron.
--   ARCHIVO/ESTADO_HUERFANO           estado del soporte depurado (ORPHAN; sin literal quemado en los SP)
--   ARCHIVO/DIAS_DEPURACION_BORRADOR  dias que un borrador espera antes de ser depurado (7)
--   ARC_007: el soporte no es elegible para depuracion (adjuntado o aun no vencido).
-- Idempotente (MERGE por clave natural); los parametros no pisan `valor` si el administrador ya lo cambio.
-- Mismo contenido que migrations/98_deuda001_p1_depuracion_soportes_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('ARCHIVO', 'ESTADO_HUERFANO',          N'ORPHAN', 'STRING', N'ORPHAN'),
    ('ARCHIVO', 'DIAS_DEPURACION_BORRADOR', N'7',      'INT',    N'7')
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
    ('ARC_007', 'BUSINESS_ERROR', 'MEDIO', N'El soporte no se puede depurar: está adjuntado a una solicitud o aún no venció el plazo.')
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
    ('ARC_007', 'BUSINESS_ERROR', 'MEDIO', N'TD-CULM001-D-04: el soporte no es elegible para depuracion (estado distinto de borrador o fechaRegistroUtc posterior a la referencia menos ARCHIVO/DIAS_DEPURACION_BORRADOR dias); sin cambios.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
-- >>> schema/stored-procedures/usp_consultar_soportes_borrador_vencidos.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_soportes_borrador_vencidos (DEUDA-001 P1, TD-CULM001-D-04)
--
-- Soportes en borrador (ARCHIVO/ESTADO_BORRADOR) que nunca se adjuntaron a una solicitud y cuyo plazo vencio:
-- fechaRegistroUtc <= referencia - ARCHIVO/DIAS_DEPURACION_BORRADOR dias (limite inclusivo), con referencia =
-- @fechaReferenciaUtc o, si es NULL, SYSUTCDATETIME(). Los resultados salen del mas antiguo al mas reciente (fechaRegistroUtc, id).
-- Lo consume la tarea programada del servidor, que borra el objeto en el almacenamiento y luego marca la fila con
-- usp_marcar_soporte_huerfano. @maximoRegistros acota el lote (1..1000); fuera de ese rango se rechaza con THROW 51000
-- (DBCODE=GEN_002). Sin ejecutor (consulta tecnica de sistema, como usp_consultar_tomas_qr_por_rotar); exige idCorrelacion.
-- Resultset: READ_QUERY_RESULTSET (idArchivoSoporte, usuarioPropietario, fechaRegistroUtc), NON_GOLDEN_PATH_EXTENSION.
-- Solo lectura: sin XACT_ABORT ni ROLLBACK (el rechazo se lee con INSERT ... EXEC en el llamador y en las pruebas).
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_soportes_borrador_vencidos]
(
    @idCorrelacion       UNIQUEIDENTIFIER,
    @fechaReferenciaUtc  DATETIME2(7) = NULL,
    @maximoRegistros     INT = 100
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoBorrador          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_BORRADOR') AS VARCHAR(10));
    DECLARE @diasDepuracion          INT = TRY_CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'DIAS_DEPURACION_BORRADOR') AS INT);
    DECLARE @referenciaUtc           DATETIME2(7) = IIF(@fechaReferenciaUtc IS NULL, SYSUTCDATETIME(), @fechaReferenciaUtc);
    DECLARE @limiteUtc               DATETIME2(7);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: tamano del lote entre 1 y 1000 (GEN_002)
        IF @estadoResultado = 1 AND (@maximoRegistros IS NULL OR @maximoRegistros < 1 OR @maximoRegistros > 1000)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'maximoRegistros',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 3: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 4: limite de vencimiento (si el plazo no esta configurado, ningun soporte vence)
        SET @limiteUtc = DATEADD(DAY, -@diasDepuracion, @referenciaUtc);

        -- PASO 5: borradores vencidos, del mas antiguo al mas reciente
        SELECT TOP (@maximoRegistros)
            idArchivoSoporte   = a.id,
            usuarioPropietario = a.idUsuarioPropietario,
            fechaRegistroUtc   = a.fechaRegistroUtc
        FROM dbo.uv_archivo_soporte_registro a
        WHERE a.estado = @estadoBorrador
          AND a.idSolicitudRevisionAsistencia IS NULL
          AND a.fechaRegistroUtc <= @limiteUtc
        ORDER BY a.fechaRegistroUtc ASC, a.id ASC;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion, se propaga al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_marcar_soporte_huerfano.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_soporte_huerfano (DEUDA-001 P1, TD-CULM001-D-04)
--
-- Marca como huerfano (ARCHIVO/ESTADO_HUERFANO) un soporte en borrador (ARCHIVO/ESTADO_BORRADOR) cuyo plazo vencio. Lo llama la tarea
-- programada del servidor DESPUES de borrar el objeto en el almacenamiento (si el borrado falla, no se llama y se reintenta).
-- Con UPDLOCK, HOLDLOCK revalida que siga vencido (sin solicitud y fechaRegistroUtc <= referencia - ARCHIVO/DIAS_DEPURACION_BORRADOR dias;
-- referencia = @fechaReferenciaUtc o, si es NULL, SYSUTCDATETIME()) y actualiza estado y fechaCambioEstadoUtc.
-- Idempotente: si ya esta huerfano, exito sin cambios. Inexistente: ARC_001. Adjuntado o aun no vencido: ARC_007, sin cambios.
-- Comando de sistema (sin ejecutor, como usp_consultar_soportes_borrador_vencidos). Resultset: MUTATION_COMMAND_RESULTSET (4 columnas).
-- Ownership transaccional: transaccion propia o SAVE TRANSACTION si el llamador ya tiene una; un rechazo no escribio nada.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_soporte_huerfano]
(
    @idArchivoSoporte    UNIQUEIDENTIFIER,
    @idCorrelacion       UNIQUEIDENTIFIER,
    @fechaReferenciaUtc  DATETIME2(7) = NULL
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idArchivoDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idArchivoSoporte, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoBorrador          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_BORRADOR') AS VARCHAR(10));
    DECLARE @estadoHuerfano          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_HUERFANO') AS VARCHAR(10));
    DECLARE @diasDepuracion          INT = TRY_CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'DIAS_DEPURACION_BORRADOR') AS INT);
    DECLARE @referenciaUtc           DATETIME2(7) = IIF(@fechaReferenciaUtc IS NULL, SYSUTCDATETIME(), @fechaReferenciaUtc);
    DECLARE @estadoActual            VARCHAR(10);
    DECLARE @fechaRegistroUtc        DATETIME2(7);
    DECLARE @idSolicitud             UNIQUEIDENTIFIER;
    DECLARE @existe                  BIT = 0;
    DECLARE @conteoTransaccionesInicial INT;
    DECLARE @transaccionPropia       BIT = 0;
    DECLARE @savepointCreado         BIT = 0;
    DECLARE @estadoTransaccionCatch  INT;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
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

        -- PASO 2: transaccion propia (o savepoint si el llamador ya tiene una)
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
                SAVE TRANSACTION usp_marcar_soporte_huerfano;
                SET @savepointCreado = 1;
            END

            -- PASO 3: lectura del soporte con bloqueo (revalida el estado y el plazo)
            SELECT @existe = 1,
                   @estadoActual = a.estado,
                   @fechaRegistroUtc = a.fechaRegistroUtc,
                   @idSolicitud = a.solicitudRevisionAsistencia
            FROM dbo.ArchivoSoporte a WITH (UPDLOCK, HOLDLOCK)
            WHERE a.id = @idArchivoDefecto;

            -- PASO 4: inexistente (ARC_001)
            IF @existe = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ARC_001',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
                SET @estadoResultado = 0;
            END
            -- PASO 5: ya huerfano: exito idempotente sin cambios; borrador vencido: se marca; otro caso: ARC_007
            ELSE IF @estadoActual = @estadoHuerfano
            BEGIN
                SET @estadoResultado = 1;
            END
            ELSE IF @estadoActual = @estadoBorrador AND @idSolicitud IS NULL
                    AND @fechaRegistroUtc <= DATEADD(DAY, -@diasDepuracion, @referenciaUtc)
            BEGIN
                UPDATE dbo.ArchivoSoporte
                SET estado = @estadoHuerfano,
                    fechaCambioEstadoUtc = SYSUTCDATETIME()
                WHERE id = @idArchivoDefecto;
            END
            ELSE
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ARC_007',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
                SET @estadoResultado = 0;
            END

            -- PASO 6: mensaje de exito
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_005',
                    @p_param1 = 'ArchivoSoporte',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            END
        END

        -- PASO 7: finalizacion respetando el ownership: commit solo si el resultado es exitoso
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
        -- Con savepoint (transaccion del llamador) un rechazo no escribio nada: no hay nada que revertir.
    END TRY
    BEGIN CATCH
        -- PASO 8: reversion respetando el ownership y SYS_001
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
            ROLLBACK TRANSACTION usp_marcar_soporte_huerfano;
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
        SET @estadoResultado = 0;
    END CATCH

    -- BLOQUE FINAL: retorno unificado (4 columnas canonicas)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
PRINT 'MIGRACION 98 UP: completada';
GO
