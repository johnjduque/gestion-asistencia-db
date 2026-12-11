USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_periodos_academicos_consulta_paginado (PAG-SERVIDOR lote 4, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Pantallas de periodos (administrador, decano y coordinador) con la busqueda, el estado y la paginacion resueltos en la BD (antes
-- GET /coordinador/periodos-academicos devolvia todos y el navegador filtraba, ordenaba y paginaba). Mismas columnas que la lista
-- completa (uv_periodo_academico), ordenadas de la mas reciente a la mas antigua (fechaInicio DESC, id), como las mostraba el portal.
-- @busqueda: sin tildes ni mayusculas sobre el codigo o el nombre del periodo.
-- @estado: PLANEACION, ACTIVO o CERRADO (el que calcula uv_periodo_academico); NULL todos.
-- Validacion compartida (correlacion, ejecutor, RBAC AD,DE,CD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_periodos_academicos_consulta_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estado         VARCHAR(20)      = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @estadoFiltro            VARCHAR(20);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD,DE,CD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD,DE,CD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: patron de busqueda (comodines escapados) y estado normalizado
        SET @patron = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
        SET @estadoFiltro = NULLIF(UPPER(TRIM(@estado)), '');

        -- PASO 3.1 (E2E F8): un estado fuera de los tres del catalogo (PERIODO/ESTADO_*) es una entrada invalida, no una lista vacia (GEN_002 -> 400)
        IF @estadoFiltro IS NOT NULL
           AND @estadoFiltro NOT IN (CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
                                     CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
                                     CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'estado',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: filas filtradas y paginadas
        SELECT  id                = pa.id,
                idInstitucion     = pa.idInstitucion,
                nombreInstitucion = pa.nombreInstitucion,
                nombre            = pa.nombre,
                codigo            = pa.codigo,
                fechaInicio       = pa.fechaInicio,
                fechaFin          = pa.fechaFin,
                anio              = pa.anio,
                estado            = pa.estado,
                totalRegistros    = COUNT(*) OVER()
        FROM    dbo.uv_periodo_academico pa
        WHERE   (@patron IS NULL
                 OR UPPER(pa.codigo) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(pa.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estadoFiltro IS NULL OR pa.estado = @estadoFiltro)
        ORDER BY pa.fechaInicio DESC, pa.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
