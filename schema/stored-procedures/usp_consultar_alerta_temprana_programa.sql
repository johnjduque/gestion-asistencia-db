USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_alerta_temprana_programa (HU066, HU070). READ_QUERY_RESULTSET paginado. Solo lectura.
-- Una fila por persona: % = el mayor de sus matriculas activas, faltas = suma, clasificacion = la peor (D6).
-- ============================================================================
-- SKILLS-BD lote 10 (2026-11-26): DECLARE en la cabecera (los posteriores se asignan con SET en su paso) y TRY/CATCH de lectura
-- que relanza. Mismo resultado y mismo plan (OPTION (RECOMPILE)).
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_alerta_temprana_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @semaforo           NVARCHAR(5)      = NULL,
    @filtroTexto        NVARCHAR(100)    = NULL
,
    @idPrograma UNIQUEIDENTIFIER = NULL)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @filtro NVARCHAR(100) = NULLIF(TRIM(@filtroTexto), '');
    DECLARE @tamanoMaximo INT;
    DECLARE @msgP2 NVARCHAR(500);
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
        EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
        SET @tamanoMaximo = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO')), '') AS INT);
        -- PASO 2: Validacion de negocio (PAG_001)
        IF @numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
            OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647
        BEGIN
            SET @msgP1 = CAST(@numeroPagina AS NVARCHAR(500));
            SET @msgP2 = CAST(@tamanoPagina AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @msgP1,
                @p_param2 = @msgP2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        -- PASO 3: Validacion de negocio (GEN_002)
        IF @semaforo IS NOT NULL AND @semaforo NOT IN (N'VERDE', N'AMBAR', N'ROJO')
        BEGIN
            SET @msgP1 = CAST(N'semaforo' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_interno)
        EXEC dbo.usp_resolver_periodo_kpi_interno @idPrograma = @idPrograma, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 5: Consulta y retorno de resultados
        WITH persona AS (
            SELECT  r.idEstudiante,
                    totalMatriculasActivas = COUNT(*),
                    porcentajeInasistencia = MAX(r.porcentajeInasistencia),
                    faltasSinJustaCausa = SUM(r.faltasSinJustaCausa),
                    tomasDictadas = SUM(r.tomasDictadas),
                    horasDictadas = SUM(r.horasDictadas),
                    horasFalta = SUM(r.horasFalta),
                    peor = MAX(CASE r.codigoPermanencia WHEN N'PERDIDA' THEN 3 WHEN N'RIESGO' THEN 2 ELSE 1 END)
            FROM    dbo.uv_resumen_asistencia_estudiante_programa_grupo r
            WHERE   r.idPrograma = @idPrograma AND r.idPeriodoAcademico = @idPeriodo AND r.codigoEstadoEstudiante = N'A'
            GROUP BY r.idEstudiante
        )
        -- PASO 6: Consulta y retorno de resultados
        SELECT
            idEstudiante = pe.idEstudiante,
            nombreCompleto = u.nombreCompleto,
            numeroIdentificacion = u.numeroIdentificacion,
            correo = u.correo,
            totalMatriculasActivas = pe.totalMatriculasActivas,
            porcentajeInasistencia = pe.porcentajeInasistencia,
            faltasSinJustaCausa = pe.faltasSinJustaCausa,
            codigoPermanencia = CASE pe.peor WHEN 3 THEN N'PERDIDA' WHEN 2 THEN N'RIESGO' ELSE N'REGULAR' END,
            semaforo = CASE pe.peor WHEN 3 THEN N'ROJO' WHEN 2 THEN N'AMBAR' ELSE N'VERDE' END,
            totalRegistros = COUNT(*) OVER(),
            -- CULM-001 B.2 (NB-2): unidades de la inasistencia por horas
            tomasDictadas = pe.tomasDictadas,
            horasDictadas = pe.horasDictadas,
            horasFalta = pe.horasFalta
        FROM persona pe
        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = pe.idEstudiante
        INNER JOIN dbo.uv_usuario u ON u.id = ei.idUsuario
        WHERE (@semaforo IS NULL OR (CASE pe.peor WHEN 3 THEN N'ROJO' WHEN 2 THEN N'AMBAR' ELSE N'VERDE' END) = @semaforo)
          AND (@filtro IS NULL
               OR CHARINDEX(@filtro, u.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
               OR CHARINDEX(@filtro, CONVERT(NVARCHAR(20), u.numeroIdentificacion)) > 0
               OR CHARINDEX(@filtro, u.correo COLLATE Latin1_General_100_CI_AI) > 0)
        ORDER BY pe.porcentajeInasistencia DESC, u.nombreCompleto ASC, pe.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
        OPTION (RECOMPILE); -- @idPrograma/@idPeriodo se resuelven en los pasos 1 y 4 y los filtros son opcionales: sin RECOMPILE ~240 s con 5000 estudiantes
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
