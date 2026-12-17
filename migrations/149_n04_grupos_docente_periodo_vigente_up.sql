-- ============================================================================
-- MIGRACION UP 149: N-04 (pruebas finales 2026-12-17), inicio del docente solo con el periodo vigente
--   usp_consultar_grupos_docente_paginado gana @soloPeriodoVigente (BIT = 0): con 1 devuelve solo los grupos cuyo periodo esta
--   vigente hoy (uv_grupo.grupoEstaHablitado, el criterio de usp_consultar_resumen_grupos_docente), asi "Asignaturas a cargo"
--   cuadra con "Alumnos matriculados". Sin el parametro el resultado no cambia ("Mis grupos"). Idempotente (CREATE OR ALTER).
--   Down: 149_n04_grupos_docente_periodo_vigente_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 149 UP: N-04, grupos del docente solo del periodo vigente';
GO
-- >>> schema/stored-procedures/usp_consultar_grupos_docente_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_grupos_docente_paginado (PAG-SERVIDOR lote 1, 2026-12-06)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Grupos donde el ejecutor es docente titular ("Mis grupos" e inicio del docente), con la busqueda, el nivel formativo y la
-- paginacion resueltos en la BD (antes llegaban todos al navegador por /docente/asignaturas). Mismo contenido que esa lista:
-- una fila por grupo con el programa alfabeticamente primero del grupo (E2E H-32), su tipo de programa (HU058), la matricula
-- activa y el cupo del grupo (uv_grupo) y su periodo academico. Orden: asignatura, grupo, programa, id del grupo.
-- @busqueda: sin tildes ni mayusculas sobre nombre de la asignatura, nombre del grupo, codigo de la asignatura o del grupo.
-- @idTipoPrograma: solo los grupos cuyo programa mostrado es de ese nivel formativo (NULL = todos).
-- @idGrupo: solo ese grupo si el ejecutor es su titular (abrir un grupo desde un enlace sin traer la lista; NULL = todos).
-- @soloPeriodoVigente (N-04, 2026-12-17): 1 = solo los grupos cuyo periodo esta vigente hoy (uv_grupo.grupoEstaHablitado, el mismo
--   criterio de usp_consultar_resumen_grupos_docente) para el inicio del docente; 0 o NULL = todos los periodos ("Mis grupos").
-- Validacion compartida (correlacion, ejecutor, RBAC DOCENTE, PAG_001) en usp_validar_consulta_paginada_interno; THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_grupos_docente_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @idTipoPrograma UNIQUEIDENTIFIER = NULL,
    @idGrupo        UNIQUEIDENTIFIER = NULL,
    @soloPeriodoVigente BIT          = 0,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor DOCENTE y paginacion
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'DO',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        -- PASO 3: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: patron de busqueda (comodines escapados)
        SET @patron = CASE WHEN NULLIF(TRIM(@busqueda), N'') IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;

        -- PASO 5: grupos del docente (una fila por grupo, programa alfabeticamente primero), filtrados y paginados
        SELECT  idAsignatura             = g.idAsignatura,
                nombreAsignatura         = g.nombreAsignatura,
                codigoAsignatura         = a.codigo,
                idGrupo                  = g.id,
                nombreGrupo              = g.nombre,
                codigoGrupo              = g.codigo,
                idPrograma               = pr.id,
                nombrePrograma           = pr.nombrePrograma,
                idTipoPrograma           = pr.idTipoPrograma,
                nombreTipoPrograma       = pr.nombreTipoPrograma,
                estudiantesActivos       = g.estudiantesActivos,
                capacidadMaximaPermitida = g.capacidadMaximaPermitida,
                nombreDocente            = di.nombreCompleto,
                idPeriodoAcademico       = g.idPeriodoAcademico,
                nombrePeriodoAcademico   = pa.nombre,
                totalRegistros           = COUNT(*) OVER()
        FROM    dbo.uv_grupo g
        INNER JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
        INNER JOIN dbo.uv_asignatura a ON a.id = g.idAsignatura
        INNER JOIN dbo.uv_programa pr
                ON pr.id = (SELECT TOP 1 gp.idPrograma
                            FROM dbo.uv_grupo_programa gp
                            INNER JOIN dbo.uv_programa p2 ON p2.id = gp.idPrograma
                            WHERE gp.idGrupo = g.id
                            ORDER BY p2.nombrePrograma, p2.id)
        LEFT JOIN dbo.uv_periodo_academico pa ON pa.id = g.idPeriodoAcademico
        WHERE   di.idUsuario = @idUsuarioValidado
          AND   (@idTipoPrograma IS NULL OR pr.idTipoPrograma = @idTipoPrograma)
          AND   (@idGrupo IS NULL OR g.id = @idGrupo)
          AND   (@soloPeriodoVigente IS NULL OR @soloPeriodoVigente = 0 OR g.grupoEstaHablitado = 1)
          AND   (@patron IS NULL
                 OR UPPER(g.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(g.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(a.codigo AS NVARCHAR(50))) LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(g.codigo AS NVARCHAR(50))) LIKE @patron ESCAPE N'\')
        ORDER BY g.nombreAsignatura, g.nombre, pr.nombrePrograma, g.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
PRINT 'MIGRACION 149 UP: OK';
GO
