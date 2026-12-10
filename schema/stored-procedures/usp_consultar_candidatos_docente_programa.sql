USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_candidatos_docente_programa (HU091, picker de docentes existentes)
--
-- Resultset: READ_QUERY_RESULTSET con datos MINIMOS (D4, sin correo): idDocente, idUsuario,
-- codigoTipoIdentificacion, numeroIdentificacion, nombreCompleto. Candidato = docente activo con vinculo
-- en algun programa de la MISMA institucion del programa, sin vinculo con @idPrograma. Maximo de filas por
-- parametro DOCENTE/MAX_CANDIDATOS_BUSQUEDA; minimo de caracteres DOCENTE/BUSQUEDA_MIN_CARACTERES (DOC_007).
-- La uv_docente_programa se lee sin contexto de ejecutor porque la autorizacion es explicita (RBAC +
-- titularidad del programa) y el filtro de institucion se aplica aqui.
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera, TRY/CATCH de lectura y vinculo existente por uv_docente_programa
-- (antes, la tabla); mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_candidatos_docente_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPrograma         UNIQUEIDENTIFIER,
    @busqueda           NVARCHAR(50)
)
AS

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @maximo INT = dbo.ufn_obtener_parametro_int(NULL, 'DOCENTE', 'MAX_CANDIDATOS_BUSQUEDA');
    DECLARE @minimoCaracteres INT = dbo.ufn_obtener_parametro_int(NULL, 'DOCENTE', 'BUSQUEDA_MIN_CARACTERES');
    DECLARE @texto NVARCHAR(50) = NULLIF(TRIM(@busqueda), '');
    DECLARE @textoEscapado NVARCHAR(110) = REPLACE(REPLACE(REPLACE(@texto, '\', '\\'), '%', '\%'), '_', '\_');
    DECLARE @soloDigitos BIT = CASE WHEN @texto IS NOT NULL AND @texto NOT LIKE '%[^0-9]%' THEN 1 ELSE 0 END;
    DECLARE @patron NVARCHAR(120) = CASE WHEN @texto IS NULL THEN NULL ELSE CASE WHEN @soloDigitos = 1 THEN CONCAT(@textoEscapado, '%') ELSE CONCAT('%', @textoEscapado, '%') END END;
    DECLARE @idInstitucion UNIQUEIDENTIFIER;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validar perfil del ejecutor (RBAC COORDINADOR)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto,
                @codigoPerfilRequerido = 'CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: Validar titularidad del ejecutor sobre PROGRAMA
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_titularidad_jerarquica_interno
                @idUsuario = @idUsuarioDefecto,
                @idEntidadPadre = @idProgramaDefecto,
                @tipoEntidadPadre = 'PROGRAMA',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Validacion de negocio (DOC_007)
        IF @estadoResultado = 1 AND (@texto IS NULL OR LEN(@texto) < @minimoCaracteres)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'DOC_007',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END

        -- PASO 5: Validacion de entrada
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: Resolver la institucion del programa
        SELECT @idInstitucion = idInstitucion FROM dbo.uv_programa WHERE id = @idProgramaDefecto;

        -- PASO 7: Consulta y retorno de resultados
        SELECT TOP (@maximo)
            c.idDocente,
            c.idUsuario,
            c.codigoTipoIdentificacion,
            c.numeroIdentificacion,
            c.nombreCompleto
        FROM (
            SELECT DISTINCT d.idDocente, d.idUsuario, d.codigoTipoIdentificacion, d.numeroIdentificacion, d.nombreCompleto
            FROM dbo.uv_docente_programa d
            WHERE d.idInstitucion = @idInstitucion
              AND d.estaActivoUsuario = 1
              AND NOT EXISTS (SELECT 1 FROM dbo.uv_docente_programa x WHERE x.idDocente = d.idDocente AND x.idPrograma = @idProgramaDefecto)
              AND (
                    (@soloDigitos = 1 AND CAST(d.numeroIdentificacion AS NVARCHAR(12)) LIKE @patron ESCAPE '\')
                    OR (@soloDigitos = 0 AND d.nombreCompleto COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE '\')
                  )
        ) c
        ORDER BY c.nombreCompleto ASC, c.idDocente ASC;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
