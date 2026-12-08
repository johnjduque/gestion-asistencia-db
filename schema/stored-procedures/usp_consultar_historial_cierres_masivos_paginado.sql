USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_historial_cierres_masivos_paginado (PAG-SERVIDOR lote 4, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Admin -> Cierre masivo: historial de cierres paginado en la BD (antes el backend leia AuditoriaEvento con SQL propio y devolvia
-- todo el historial). Mismos eventos que esa consulta: accion CIERRE_MASIVO_PERIODO con resultado SUCCESS y metadato procesados;
-- el periodo se nombra con uv_periodo_academico (INNER JOIN: el periodo de un cierre exitoso existe, HU098; sin valores nulos). Del mas reciente al mas antiguo (occurredAt DESC, id).
-- Validacion compartida (correlacion, ejecutor, RBAC AD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_historial_cierres_masivos_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: cierres masivos exitosos, paginados
        SELECT  id             = a.id,
                periodoCodigo  = p.nombre,
                occurredAt     = a.occurredAt,
                metadata       = a.metadata,
                result         = a.result,
                actorId        = a.actorId,
                totalRegistros = COUNT(*) OVER()
        FROM    dbo.uv_auditoria_evento a
        INNER JOIN dbo.uv_periodo_academico p
        ON      p.id = TRY_CAST(a.resourceId AS UNIQUEIDENTIFIER)
        WHERE   a.action = 'CIERRE_MASIVO_PERIODO'
          AND   a.result = 'SUCCESS'
          AND   JSON_VALUE(a.metadata, '$.procesados') IS NOT NULL
        ORDER BY a.occurredAt DESC, a.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
