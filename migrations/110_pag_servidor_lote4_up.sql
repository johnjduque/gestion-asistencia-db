-- ============================================================================
-- MIGRACION UP 110: paginacion en servidor, lote 4 (periodos e historial de cierres masivos)
--   PAG-SERVIDOR (decision de John 2026-12-06: todas las tablas paginan y filtran en la BD).
--   Crea usp_consultar_periodos_academicos_consulta_paginado y usp_consultar_historial_cierres_masivos_paginado y concede EXECUTE al
--   rol runtime. No cambia SP ni vistas existentes. Contrato: docs/work-items/PAG-SERVIDOR/CONTRACT.md.
--   Down: 110_pag_servidor_lote4_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 110 UP: paginacion en servidor, lote 4 (periodos e historial de cierres masivos)';
GO
-- >>> schema/stored-procedures/usp_consultar_periodos_academicos_consulta_paginado.sql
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
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
        SET @estadoFiltro = NULLIF(UPPER(TRIM(@estado)), '');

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
-- >>> schema/stored-procedures/usp_consultar_historial_cierres_masivos_paginado.sql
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
-- >>> schema/security/rol_asistencias_runtime_pag_servidor_lote4.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 4 (2026-12-07): periodos y historial de cierres masivos paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_periodos_academicos_consulta_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_periodos_academicos_consulta_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_historial_cierres_masivos_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_historial_cierres_masivos_paginado] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 110 UP: completada';
GO
