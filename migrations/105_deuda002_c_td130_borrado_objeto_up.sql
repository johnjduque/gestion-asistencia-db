-- ============================================================================
-- MIGRACION UP 105: reintento por BD del borrado del objeto de soportes huerfanos (DEUDA-002 C: TD-130)
--   * ArchivoSoporte.fechaBorradoObjetoUtc (DATETIME2(7) NULL) y CK_ArchivoSoporte_BorradoObjeto (solo un huerfano puede tener la marca).
--   * Mensaje ARC_008 (seed 91).
--   * usp_consultar_soportes_huerfanos_pendientes_borrado (READ_QUERY_RESULTSET) y usp_marcar_objeto_soporte_borrado (comando canonico).
--   Los bloques son copia literal de schema/. Idempotente. Down: 105_deuda002_c_td130_borrado_objeto_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 105 UP: reintento por BD del borrado del objeto de soportes huerfanos (DEUDA-002 C: TD-130)';
GO
-- >>> columna y restriccion (schema/tables/ArchivoSoporte.sql)
IF COL_LENGTH('dbo.ArchivoSoporte', 'fechaBorradoObjetoUtc') IS NULL
    ALTER TABLE [dbo].[ArchivoSoporte] ADD [fechaBorradoObjetoUtc] datetime2(7) NULL;
GO
IF NOT EXISTS (
    SELECT 1 FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'CK_ArchivoSoporte_BorradoObjeto'
)
    ALTER TABLE [dbo].[ArchivoSoporte] WITH CHECK ADD CONSTRAINT [CK_ArchivoSoporte_BorradoObjeto]
        CHECK ([fechaBorradoObjetoUtc] IS NULL OR [estado] = 'ORPHAN');
GO
-- >>> schema/seed/91_deuda002_c_td130_mensajes.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-002 C / TD-130 (migracion 105): reintento por BD del borrado del objeto de un soporte huerfano.
--   ARC_008: el soporte no es huerfano, asi que no se puede registrar el borrado de su objeto.
-- Idempotente (MERGE por clave natural). Mismo contenido que migrations/105_deuda002_c_td130_borrado_objeto_up.sql.
MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('ARC_008', 'BUSINESS_ERROR', 'MEDIO', N'El soporte no se puede marcar como borrado: no está huérfano.')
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
    ('ARC_008', 'BUSINESS_ERROR', 'MEDIO', N'TD-130: el soporte no esta en estado huerfano (ARCHIVO/ESTADO_HUERFANO); no se registra el borrado del objeto; sin cambios.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
-- >>> schema/stored-procedures/usp_consultar_soportes_huerfanos_pendientes_borrado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_soportes_huerfanos_pendientes_borrado (DEUDA-002 C, TD-130)
--
-- Soportes huerfanos (ARCHIVO/ESTADO_HUERFANO) cuyo objeto en el almacenamiento aun no se confirmo como borrado
-- (ArchivoSoporte.fechaBorradoObjetoUtc IS NULL). usp_marcar_soporte_huerfano pasa el soporte a huerfano ANTES de que el servidor borre el
-- objeto; si ese borrado falla, el soporte queda aqui y la tarea programada lo reintenta en cada pasada hasta llamar a
-- usp_marcar_objeto_soporte_borrado. Los resultados salen del cambio de estado mas antiguo al mas reciente (fechaCambioEstadoUtc, id).
-- @maximoRegistros acota el lote (1..1000); fuera de ese rango se rechaza con THROW 51000 (DBCODE=GEN_002). Sin ejecutor (consulta tecnica
-- de sistema, como usp_consultar_soportes_borrador_vencidos); exige idCorrelacion.
-- Resultset: READ_QUERY_RESULTSET (idArchivoSoporte, usuarioPropietario, fechaCambioEstadoUtc), NON_GOLDEN_PATH_EXTENSION.
-- Solo lectura: sin XACT_ABORT ni ROLLBACK (el rechazo se lee con INSERT ... EXEC en el llamador y en las pruebas).
-- Lee la tabla porque fechaBorradoObjetoUtc no forma parte de uv_archivo_soporte_registro (su lista de columnas esta congelada por prueba).
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_soportes_huerfanos_pendientes_borrado]
(
    @idCorrelacion       UNIQUEIDENTIFIER,
    @maximoRegistros     INT = 100
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoHuerfano          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_HUERFANO') AS VARCHAR(10));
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

        -- PASO 4: huerfanos sin borrado confirmado, del mas antiguo al mas reciente
        SELECT TOP (@maximoRegistros)
            idArchivoSoporte     = a.id,
            usuarioPropietario   = a.usuarioPropietario,
            fechaCambioEstadoUtc = a.fechaCambioEstadoUtc
        FROM dbo.ArchivoSoporte a
        WHERE a.estado = @estadoHuerfano
          AND a.fechaBorradoObjetoUtc IS NULL
        ORDER BY a.fechaCambioEstadoUtc ASC, a.id ASC;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion, se propaga al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_marcar_objeto_soporte_borrado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_objeto_soporte_borrado (DEUDA-002 C, TD-130)
--
-- Registra en ArchivoSoporte.fechaBorradoObjetoUtc el instante UTC en que el servidor confirmo el borrado del objeto de un soporte
-- huerfano (ARCHIVO/ESTADO_HUERFANO) en el almacenamiento (o que ya no existia). Lo llama la tarea programada DESPUES de borrar el objeto; si el
-- borrado falla no se llama y usp_consultar_soportes_huerfanos_pendientes_borrado lo vuelve a entregar en la pasada siguiente.
-- Con UPDLOCK, HOLDLOCK revalida el estado. Idempotente: si ya tiene marca, exito sin cambios (la marca original se conserva).
-- Inexistente: ARC_001. Que no sea huerfano (borrador o adjuntado): ARC_008, sin cambios. No modifica estado ni fechaCambioEstadoUtc.
-- Comando de sistema (sin ejecutor). Resultset: MUTATION_COMMAND_RESULTSET (4 columnas).
-- Ownership transaccional: transaccion propia o SAVE TRANSACTION si el llamador ya tiene una; un rechazo no escribio nada.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): job del servidor sin @idUsuarioEjecutor; exige @idCorrelacion.
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_objeto_soporte_borrado]
(
    @idArchivoSoporte    UNIQUEIDENTIFIER,
    @idCorrelacion       UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idArchivoDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idArchivoSoporte, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estadoHuerfano          VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_HUERFANO') AS VARCHAR(10));
    DECLARE @estadoActual            VARCHAR(10);
    DECLARE @fechaBorradoUtc         DATETIME2(7);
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
                SAVE TRANSACTION sp_marcar_objeto_borrado;
                SET @savepointCreado = 1;
            END

            -- PASO 3: lectura del soporte con bloqueo (revalida el estado)
            SELECT @existe = 1,
                   @estadoActual = a.estado,
                   @fechaBorradoUtc = a.fechaBorradoObjetoUtc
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
            -- PASO 5: huerfano: se marca (o ya estaba marcado: exito idempotente sin cambios); otro estado: ARC_008
            ELSE IF @estadoActual = @estadoHuerfano
            BEGIN
                IF @fechaBorradoUtc IS NULL
                BEGIN
                    UPDATE dbo.ArchivoSoporte
                    SET fechaBorradoObjetoUtc = SYSUTCDATETIME()
                    WHERE id = @idArchivoDefecto;
                END
            END
            ELSE
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ARC_008',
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
            ROLLBACK TRANSACTION sp_marcar_objeto_borrado;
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
PRINT 'MIGRACION 105 UP: completada';
GO
