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
