USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_decanos_paginado (PAG-SERVIDOR lote 3, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Admin -> Decanos e inicio del administrador con la busqueda, el estado y la paginacion resueltos en la BD (antes /admin/decanos
-- devolvia todos). Mismas columnas y orden que la lista completa (uv_decano: nombre completo, id), con UNA fila por decano (como lo
-- muestra el portal): si el decano lo es de varias facultades se toma la de nombre alfabeticamente primero.
-- @busqueda: sin tildes ni mayusculas sobre nombres, apellidos, nombre completo, facultad o numero de documento.
-- @estaActivo: 1 activos, 0 inactivos, NULL todos (estado efectivo del rol: estaActivoDecano).
-- Validacion compartida (correlacion, ejecutor, RBAC AD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_decanos_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estaActivo     BIT              = NULL,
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
        SELECT  id                   = d.id,
                idUsuario            = d.idUsuario,
                numeroIdentificacion = d.numeroIdentificacion,
                nombreCompleto       = d.nombreCompleto,
                idFacultad           = d.idFacultad,
                nombreFacultad       = d.nombreFacultad,
                estaActivoDecano     = CAST(d.estaActivoDecano AS BIT),
                primerNombre         = d.primerNombre,
                segundoNombre        = d.segundoNombre,
                primerApellido       = d.primerApellido,
                segundoApellido      = d.segundoApellido,
                correo               = d.correo,
                tipoIdentificacion   = d.TipoIdentificacion,
                totalRegistros       = COUNT(*) OVER()
        FROM    (SELECT u.id, u.idUsuario, u.numeroIdentificacion, u.nombreCompleto, u.idFacultad, u.nombreFacultad,
                        u.estaActivoDecano, u.primerNombre, u.segundoNombre, u.primerApellido, u.segundoApellido, u.correo,
                        u.TipoIdentificacion,
                        orden = ROW_NUMBER() OVER (PARTITION BY u.id ORDER BY u.nombreFacultad, u.idFacultad)
                 FROM dbo.uv_decano u) d
        WHERE   d.orden = 1
          AND   (@patron IS NULL
                 OR UPPER(d.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(d.nombreFacultad) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(d.numeroIdentificacion AS NVARCHAR(50))) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estaActivo IS NULL OR CAST(d.estaActivoDecano AS BIT) = @estaActivo)
        ORDER BY d.nombreCompleto, d.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
