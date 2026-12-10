USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_resumen_tomas_sesion_paginado (PAG-SERVIDOR lote 6, 2026-12-07; GET /sesiones/{sesionId}/tomas/resumen/paginado)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (THROW 51000 con el mensaje tecnico si la validacion
-- falla: GEN_002, SEC_001, SEC_002, PAG_001; validacion compartida usp_validar_consulta_sesion_docente_paginada_interno). Mismas
-- columnas que usp_consultar_resumen_tomas_sesion, sin valores NULL en los minutos (un estudiante sin asistencia en la sesion trae
-- 0 minutos clasificados, toda la sesion sin registro y NO_DISPONIBLE), mas:
--   estadosTomasJson: arreglo JSON [{"idToma":"uuid","codigo":"AN|SJC|EX|null"}] con el estado del estudiante en cada toma de la
--   sesion, en orden de toma (antes el navegador pedia todas las paginas de cada toma para armar la matriz estudiante x toma).
--   totalRegistros: estudiantes que cumplen la busqueda.
-- @busqueda: sin tildes ni mayusculas sobre el nombre del estudiante. Orden nombreCompletoEstudiante, idEstudiante.
-- @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_resumen_tomas_sesion_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idSesion          UNIQUEIDENTIFIER,
    @busqueda          NVARCHAR(100) = NULL,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idSesionDefecto  UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idSesion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoActiva     NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000);
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000);
    DECLARE @estadoResultado BIT;
    DECLARE @patron NVARCHAR(220);
    DECLARE @offset INT;
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Validar correlacion, ejecutor, docente titular de la sesion y paginacion (PAG_001); patron y desplazamiento
        EXEC dbo.usp_validar_consulta_sesion_docente_paginada_interno
            @idSesion = @idSesion, @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion,
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina, @busqueda = @busqueda,
            @patron = @patron OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: Pagina del resumen por estudiante inscrito, con su estado en cada toma
        SELECT
            idEstudiante                 = eg.idEstudiante,
            nombreCompletoEstudiante     = eg.nombreCompletoEstudiante,
            minutosSesion                = ms.minutosSesion,
            minutosAsistidos             = h.minutosAsistidos,
            minutosFalta                 = h.minutosFalta,
            minutosExcusa                = h.minutosExcusa,
            minutosSinRegistro           = h.minutosSinRegistro,
            codigoEstadoSesionEstudiante = h.codigoEstadoSesionEstudiante,
            tomasAusentes                = h.tomasAusentes,
            estadosTomasJson             = (
                SELECT idToma = t.id, codigo = d.codigo
                FROM dbo.uv_toma_asistencia_registro t
                OUTER APPLY (
                    SELECT TOP 1 codigo = rc.codigo
                    FROM dbo.uv_asistencia_registro a
                    INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = t.id
                    LEFT JOIN dbo.uv_razon_causa rc ON rc.id = da.idRazonCausa
                    WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = t.idSesion
                ) d
                WHERE t.idSesion = s.id
                ORDER BY t.numero ASC, t.id ASC
                FOR JSON PATH, INCLUDE_NULL_VALUES),
            totalRegistros               = COUNT(1) OVER()
        FROM dbo.uv_sesion s
        CROSS APPLY (SELECT minutosSesion = CASE WHEN s.fechaHoraFin > s.fechaHoraInicio THEN DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin) ELSE 0 END) ms
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = s.idGrupo AND eg.codigoEstadoEstudiante = @codigoActiva
        -- Minutos del estudiante: su fila de uv_asistencia_sesion_horas o, si aun no tiene asistencia en la sesion, los valores de
        -- partida (0 minutos clasificados, toda la sesion sin registro, NO_DISPONIBLE); asi ninguna columna llega en NULL.
        CROSS APPLY (
            SELECT hs.minutosAsistidos, hs.minutosFalta, hs.minutosExcusa, hs.minutosSinRegistro, hs.codigoEstadoSesionEstudiante,
                   hs.tomasAusentes
            FROM dbo.uv_asistencia_sesion_horas hs
            WHERE hs.idSesion = s.id AND hs.idEstudianteGrupo = eg.id
            UNION ALL
            SELECT 0, 0, 0, ms.minutosSesion, CAST(N'NO_DISPONIBLE' AS NVARCHAR(20)), 0
            WHERE NOT EXISTS (SELECT 1 FROM dbo.uv_asistencia_sesion_horas hx WHERE hx.idSesion = s.id AND hx.idEstudianteGrupo = eg.id)
        ) h
        WHERE s.id = @idSesionDefecto
          AND (UPPER(eg.nombreCompletoEstudiante) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
        ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
