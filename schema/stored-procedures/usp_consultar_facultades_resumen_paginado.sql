USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_facultades_resumen_paginado (PAG-SERVIDOR lote 3, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Admin -> Facultades con la busqueda, el estado y la paginacion resueltos en la BD (antes /admin/facultades devolvia todas y el
-- navegador filtraba). Mismas columnas y orden que la lista completa (uv_facultad_resumen: institucion, facultad, id).
-- @busqueda: sin tildes ni mayusculas sobre el nombre de la facultad o del decano.
-- @estaActiva: 1 activas, 0 inactivas, NULL todas.
-- Validacion compartida (correlacion, ejecutor, RBAC AD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_facultades_resumen_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estaActiva     BIT              = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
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

        -- PASO 3: patron de busqueda (comodines escapados)
        SET @patron = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;

        -- PASO 4: filas filtradas y paginadas
        SELECT  id                      = f.id,
                nombreFacultad          = f.nombreFacultad,
                idInstitucion           = f.idInstitucion,
                nombreInstitucion       = f.nombreInstitucion,
                idDecano                = f.idDecano,
                nombreCompletoDecano    = f.nombreCompletoDecano,
                estaActivaFacultad      = CAST(f.estaActivaFacultad AS BIT),
                estaActivaTextoFacultad = f.estaActivaTextoFacultad,
                totalProgramas          = f.totalProgramas,
                totalEstudiantes        = f.totalEstudiantes,
                totalRegistros          = COUNT(*) OVER()
        FROM    dbo.uv_facultad_resumen f
        WHERE   (@patron IS NULL
                 OR UPPER(f.nombreFacultad) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(f.nombreCompletoDecano) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estaActiva IS NULL OR CAST(f.estaActivaFacultad AS BIT) = @estaActiva)
        ORDER BY f.nombreInstitucion, f.nombreFacultad, f.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
