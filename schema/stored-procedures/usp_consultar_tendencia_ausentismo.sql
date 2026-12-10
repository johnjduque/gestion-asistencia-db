USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_tendencia_ausentismo (HU134). READ_QUERY_RESULTSET sin paginar. Solo lectura.
-- Serie temporal del ausentismo del periodo por SEMANA (calendario, inicia el lunes) o MES, segun la hora local institucional
-- (parametro TIEMPO/ZONA_HORARIA_SQLSERVER) del inicio de la sesion. Solo sesiones vencidas con registro; solo intervalos con datos.
-- Ausentismo del intervalo = faltas SJC / sesiones-estudiante (matriculas activas de cada sesion ejecutada), igual que los KPIs.
-- CULM-001 D.8 (CONTRACT D 9.2, DEC-012/DEC-024, HU134): porcentajeAusentismo por HORAS = ROUND(100 x SUM(horasFalta) /
-- SUM(horasSesion x matriculas activas de la sesion), 2) (NULL si el denominador es 0); las sesiones canceladas no cuentan (salen de
-- uv_cumplimiento_sesion_grupo). sesionesEjecutadas y faltasSinJustaCausa siguen en sesiones-estudiante. Columnas nuevas al final:
-- horasDictadasEstudiante y horasFalta (horas-estudiante, 2 decimales).
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n, CASE en lugar de ISNULL/COALESCE sobre variables, zona horaria
-- por uv_parametro (antes, la tabla) y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_tendencia_ausentismo]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @granularidad       NVARCHAR(6)      = N'SEMANA'
)
AS
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @idInstitucion UNIQUEIDENTIFIER;
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @codigoInscrita NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @g NVARCHAR(6);
    DECLARE @zona NVARCHAR(100);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Resolver ambito del ejecutor (usp_resolver_institucion_administrador_interno)
        EXEC dbo.usp_resolver_institucion_administrador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 0, @idInstitucion = @idInstitucion OUTPUT;

        -- PASO 2: granularidad SEMANA (por defecto) o MES (GEN_002)
        SET @g = UPPER(TRIM(CASE WHEN @granularidad IS NULL THEN N'SEMANA' ELSE @granularidad END));
        IF @g NOT IN (N'SEMANA', N'MES')
        BEGIN
            SET @msgP1 = CAST(N'granularidad' AS NVARCHAR(500));
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = @msgP1,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: Resolver ambito del ejecutor (usp_resolver_periodo_kpi_institucion_interno)
        EXEC dbo.usp_resolver_periodo_kpi_institucion_interno @idInstitucion = @idInstitucion, @idPeriodoSolicitado = @idPeriodoAcademico, @idPeriodo = @idPeriodo OUTPUT;

        -- PASO 4: zona horaria institucional del catalogo (por defecto, SA Pacific Standard Time)
        SELECT TOP 1 @zona = valor FROM dbo.uv_parametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1;
        SET @zona = CASE WHEN @zona IS NULL THEN 'SA Pacific Standard Time' ELSE @zona END;

        -- PASO 5: sesiones ejecutadas y faltas por intervalo (CASE sobre agregacion: conteos y sumas de los CTE agregados)
        WITH ejecutadas AS (
            SELECT  c.idSesion, c.idGrupo, c.horasSesion,
                    fechaLocal = CAST(c.fechaHoraInicio AT TIME ZONE 'UTC' AT TIME ZONE @zona AS DATE)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                            WHERE gp.idGrupo = c.idGrupo AND p.idInstitucion = @idInstitucion) AND c.idPeriodoAcademico = @idPeriodo
              AND   c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1
        ),
        activos AS (
            SELECT idGrupo, n = COUNT(*) FROM dbo.uv_estudiante_grupo WHERE codigoEstadoEstudiante = @codigoInscrita GROUP BY idGrupo
        ),
        faltas AS (
            -- CULM-001 B.2 (CONTRACT 2.9): una falta por estudiante y sesion segun el estado consolidado (uv_asistencia_sesion_horas);
            -- CULM-001 D.8: ademas las horas de falta sin justa causa de esas matriculas activas.
            SELECT  h.idSesion, f = SUM(CASE WHEN h.tieneFaltaSinJustaCausa = 1 THEN 1 ELSE 0 END), hf = CAST(SUM(h.horasFalta) AS DECIMAL(19,6))
            FROM    dbo.uv_asistencia_sesion_horas h
            INNER JOIN dbo.uv_estudiante_grupo eg ON eg.id = h.idEstudianteGrupo AND eg.codigoEstadoEstudiante = @codigoInscrita
            GROUP BY h.idSesion
        ),
        intervalo AS (
            SELECT  e.idSesion,
                    inicio = CASE @g WHEN N'MES' THEN DATEFROMPARTS(YEAR(e.fechaLocal), MONTH(e.fechaLocal), 1)
                                     ELSE DATEADD(DAY, -(DATEDIFF(DAY, '19000101', e.fechaLocal) % 7), e.fechaLocal) END,
                    fin = CASE @g WHEN N'MES' THEN EOMONTH(e.fechaLocal)
                                  ELSE DATEADD(DAY, 6, DATEADD(DAY, -(DATEDIFF(DAY, '19000101', e.fechaLocal) % 7), e.fechaLocal)) END,
                    sesionesEstudiante = CASE WHEN ac.n IS NULL THEN 0 ELSE ac.n END,
                    faltas = CASE WHEN fa.f IS NULL THEN 0 ELSE fa.f END,
                    horasDictadasEstudiante = CAST(e.horasSesion * CASE WHEN ac.n IS NULL THEN 0 ELSE ac.n END AS DECIMAL(19,6)),
                    horasFalta = CASE WHEN fa.hf IS NULL THEN 0 ELSE fa.hf END
            FROM    ejecutadas e
            LEFT JOIN activos ac ON ac.idGrupo = e.idGrupo
            LEFT JOIN faltas fa ON fa.idSesion = e.idSesion
        )
        -- PASO 6: retorno por intervalo
        SELECT
            inicioIntervalo = inicio,
            finIntervalo = fin,
            sesionesEjecutadas = SUM(sesionesEstudiante),
            faltasSinJustaCausa = SUM(faltas),
            porcentajeAusentismo = CAST(CASE WHEN SUM(horasDictadasEstudiante) = 0 THEN NULL ELSE ROUND(100.0 * SUM(horasFalta) / SUM(horasDictadasEstudiante), 2) END AS DECIMAL(5,2)),
            horasDictadasEstudiante = CAST(SUM(horasDictadasEstudiante) AS DECIMAL(14,2)),
            horasFalta = CAST(SUM(horasFalta) AS DECIMAL(14,2))
        FROM intervalo
        GROUP BY inicio, fin
        ORDER BY inicio ASC;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
