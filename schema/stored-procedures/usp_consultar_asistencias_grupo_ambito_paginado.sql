USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_asistencias_grupo_ambito_paginado (CULM-001 A.2-2; F-COO-003; CONTRACT §8.2.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET + totalRegistros (THROW ante ejecutor nulo o fuera de
-- ambito). Asistencias del grupo de GET /api/v1/grupos/{grupoId}/asistencias (WORM #4: columnas de
-- AsistenciaConsultadaDTO). INNER JOIN desde uv_detalle_asistencia / uv_asistencia (vistas congeladas, solo lectura):
-- "ausencia = sin fila" (§E). Filtro opcional por sesion.
-- Ambito validado ANTES de leer filas (ejecutor activo): DOCENTE titular y ADMINISTRADOR de la institucion del grupo ven
-- todas; COORDINADOR activo del programa del grupo solo las de los estudiantes con EstudiantePrograma en sus programas
-- (DEC-031 §4). Grupo inexistente o fuera de ambito: THROW 51000 con DBCODE=SEC_002 (403).
-- @tamanoPagina NULL = todas las filas (A2-C3); con valor, 1..100. Solo lectura.
-- ============================================================================
-- SKILLS-BD lote 11 (2026-11-26): ambito del ejecutor por vistas uv_* (antes, las tablas) y TRY/CATCH de lectura que relanza.
-- Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asistencias_grupo_ambito_paginado]
(
    @idGrupo           UNIQUEIDENTIFIER,
    @idSesion          UNIQUEIDENTIFIER = NULL,
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL THEN 2147483647 ELSE CASE WHEN @tamanoPagina < 1 THEN 1 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END END;
    DECLARE @offset INT = CASE WHEN @tamanoPagina IS NULL THEN 0 ELSE (@pagina - 1) * @tamano END;
    DECLARE @ejecutorActivo BIT = 0;
    DECLARE @verTodos BIT = 0;
    DECLARE @esCoordinador BIT = 0;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: correlacion obligatoria
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001', @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: ambito del grupo, antes de leer filas
        IF @estadoResultado = 1
        BEGIN
            SET @ejecutorActivo = CASE WHEN EXISTS (SELECT 1 FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEjecutor AND u.estaActivoUsuario = 1) THEN 1 ELSE 0 END;

            SET @verTodos = CASE WHEN @ejecutorActivo = 1 AND (
                    EXISTS (SELECT 1 FROM dbo.uv_grupo_registro g INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                            WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioEjecutor)
                 OR EXISTS (SELECT 1 FROM dbo.uv_grupo_registro g
                            INNER JOIN dbo.uv_grupo_programa gpx ON gpx.idGrupo = g.id   -- CULM-001 B2NM: vigencia S1
                            INNER JOIN dbo.uv_programa p ON p.id = gpx.idPrograma
                            INNER JOIN dbo.uv_facultad f ON f.id = p.idFacultad
                            INNER JOIN dbo.uv_administrador ad ON ad.idInstitucion = f.idInstitucion
                            WHERE g.id = @idGrupo AND ad.idUsuario = @idUsuarioEjecutor)) THEN 1 ELSE 0 END;

            SET @esCoordinador = CASE WHEN @ejecutorActivo = 1 AND EXISTS (
                    -- CULM-001 B2NM (DEC-020): coordinador de algun programa del grupo, o decano de su facultad.
                    SELECT 1 FROM dbo.uv_grupo_registro g
                    INNER JOIN dbo.uv_grupo_programa gpa ON gpa.idGrupo = g.id
                    INNER JOIN dbo.uv_programa p ON p.id = gpa.idPrograma
                    LEFT JOIN dbo.uv_coordinador_identidad c ON c.id = p.idCoordinador AND c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1
                    LEFT JOIN dbo.uv_facultad fa ON fa.id = p.idFacultad
                    LEFT JOIN dbo.uv_decano_identidad dc ON dc.id = fa.idDecano AND dc.idUsuario = @idUsuarioEjecutor
                    WHERE g.id = @idGrupo AND (c.id IS NOT NULL OR dc.id IS NOT NULL)) THEN 1 ELSE 0 END;

            IF @verTodos = 0 AND @esCoordinador = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SEC_002',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: asistencias registradas del grupo (el coordinador, solo las de los estudiantes de sus programas)
        SELECT
            asistencia     = da.id,
            estudiante     = eg.idEstudiante,
            grupo          = eg.idGrupo,
            sesion         = a.idSesion,
            presente       = da.asistio,
            estado         = da.codigoRazonCausa,
            observacion    = CAST(N'' AS NVARCHAR(500)),
            totalRegistros = COUNT(*) OVER()
        FROM dbo.uv_detalle_asistencia da
        INNER JOIN dbo.uv_asistencia a ON a.id = da.idAsistencia
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.id = a.idEstudianteGrupo
        WHERE eg.idGrupo = @idGrupo
          AND (@idSesion IS NULL OR a.idSesion = @idSesion)
          AND (@verTodos = 1
               OR eg.id IN (SELECT v.idEstudianteGrupo FROM dbo.ufn_estudiantes_grupo_visibles(@idGrupo, @idUsuarioEjecutor) v))   -- CULM-001 B2NM R6
        ORDER BY a.idSesion ASC, eg.idEstudiante ASC, da.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
