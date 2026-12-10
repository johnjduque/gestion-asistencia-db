USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- CULM-001 B2NM (DEC-019): asignaturas de los programas del coordinador (reemplaza AsignaturaJpaRepository.HQL_POR_PROGRAMA).
-- CIERRE-W2A (punto 2): @codigoCaracter opcional (codigo del catalogo CaracterAsignaturaPlan, p. ej. OBL/OPT) filtra en la base.
-- 1 fila por (asignatura, plan de sus programas). @idPrograma ajeno -> COO_003 (403); sin @idPrograma incluye todos sus programas (S4).
-- =============================================================================
-- SKILLS-BD lote 6 (2026-11-26): DECLARE en la cabecera, PASO n, IF con BEGIN/END y TRY/CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asignaturas_coordinador_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT,
    @tamanoPagina      INT,
    @idPrograma        UNIQUEIDENTIFIER = NULL,
    @busqueda          NVARCHAR(100) = NULL,
    @estaActiva        BIT = NULL,
    @codigoCaracter    NVARCHAR(50) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 20 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoRechazo NVARCHAR(10);
    DECLARE @patron NVARCHAR(220) = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion y el ejecutor
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            SET @codigoRechazo = 'VAL_001';
        END

        -- PASO 2: Validar el ambito del ejecutor
        IF @codigoRechazo IS NULL AND @estadoResultado = 1 AND @idPrograma IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = @idPrograma)
        BEGIN
            SET @codigoRechazo = 'COO_003';
        END

        -- PASO 3: Rechazar con el mensaje del catalogo
        IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
        BEGIN
            IF @codigoRechazo IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo, @p_param1 = N'UsuarioEjecutor',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            END;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Consulta y retorno de resultados
        SELECT
            idAsignatura          = v.idAsignatura,
            codigo                = v.codigoAsignatura,
            nombre                = v.nombreAsignatura,
            credito               = v.credito,
            idArea                = v.idArea,
            nombreArea            = v.nombreArea,
            idComponente          = v.idComponente,
            nombreComponente      = v.nombreComponente,
            idPlanEstudio         = v.idPlanEstudio,
            inpPlanEstudio        = v.inpPlanEstudio,
            idPrograma            = v.idPrograma,
            nombrePrograma        = v.nombrePrograma,
            idSemestrePlanEstudio = v.idSemestrePlanEstudio,
            numeroSemestre        = v.numeroSemestre,
            codigoSemestre        = v.codigoSemestre,
            codigoCaracter        = v.codigoCaracter,
            nombreCaracter        = v.nombreCaracter,
            estaActivoVinculo     = v.estaActivoVinculo,
            estaActivaAsignatura  = v.estaActivaAsignatura,
            compartida            = CAST(CASE WHEN v.totalProgramasActivos > 1 THEN 1 ELSE 0 END AS BIT),
            horasSemanales        = v.horasSemanales,   -- SES-GEN-01: NULL = sin cargar
            totalRegistros        = COUNT(*) OVER()
        FROM dbo.uv_asignatura_plan_estudio v
        WHERE v.estaActivoVinculo = 1
          AND v.idPrograma IN (SELECT cp.idPrograma FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE @idPrograma IS NULL OR cp.idPrograma = @idPrograma)
          AND (@estaActiva IS NULL OR v.estaActivaAsignatura = @estaActiva)
          AND (NULLIF(TRIM(@codigoCaracter), N'') IS NULL OR v.codigoCaracter = TRIM(@codigoCaracter))
          AND (@patron IS NULL OR UPPER(v.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\' OR UPPER(v.codigoAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
        ORDER BY v.nombrePrograma ASC, v.numeroSemestre ASC, v.nombreAsignatura ASC, v.idAsignatura ASC, v.idPlanEstudio ASC
        OFFSET @offset ROWS FETCH NEXT @tamano ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
