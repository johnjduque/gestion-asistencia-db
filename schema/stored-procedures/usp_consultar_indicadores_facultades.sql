USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_indicadores_facultades (E2E P3 Ola 1 F5, 2026-12-10)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET de UNA fila (sin paginacion).
-- Admin -> Facultades: los cuatro indicadores de la cabecera (total, activas, inactivas y con decano titular) calculados en la BD sobre
-- uv_facultad; antes la pantalla pedia /admin/facultades completo (con los totales de programas y estudiantes de cada facultad, 8 a 9 s con
-- cientos de facultades) solo para contarlas. Sin los totales por fila, la consulta no recorre programas ni matriculas.
-- Validacion compartida (correlacion, ejecutor, RBAC AD) en usp_validar_consulta_paginada_sin_contexto_interno con pagina 1 y tamano 1;
-- THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_indicadores_facultades]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @numeroPaginaFijo        INT = 1;
    DECLARE @tamanoPaginaFijo        INT = 1;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPaginaFijo, @tamanoPagina = @tamanoPaginaFijo,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: indicadores en una fila (sumas condicionales sobre la vista de facultades)
        SELECT  total     = COUNT(*),
                activas   = COUNT(CASE WHEN CAST(f.estaActivaFacultad AS BIT) = 1 THEN 1 END),
                inactivas = COUNT(CASE WHEN CAST(f.estaActivaFacultad AS BIT) = 0 THEN 1 END),
                conDecano = COUNT(CASE WHEN f.idDecano IS NOT NULL THEN 1 END)
        FROM    dbo.uv_facultad f;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
