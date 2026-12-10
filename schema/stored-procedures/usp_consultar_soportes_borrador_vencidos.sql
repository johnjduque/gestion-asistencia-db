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
    DECLARE @referenciaUtc           DATETIME2(7) = CASE WHEN @fechaReferenciaUtc IS NULL THEN SYSUTCDATETIME() ELSE @fechaReferenciaUtc END;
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
