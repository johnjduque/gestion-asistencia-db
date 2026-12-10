USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_grupos_paginado
--
-- Clasificacion (DB-GP-001C):
--   NON_GOLDEN_PATH_EXTENSION        no forma parte de docs/contracts/DB_BASELINE_CONTRACT.md
--   NOT_BACKEND_CONSUMED             ningun backend/API la consume
--   NOT_PART_OF_LB002_JPA_PILOT      el piloto JPA usa las vistas base congeladas, no uv_auth_*
--
-- Resultset: READ_QUERY_RESULTSET (filas de datos + totalRegistros). NO es un
-- MUTATION_COMMAND_RESULTSET: el resultset canonico de 4 columnas
-- (idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado)
-- aplica solo a los SP de comando/mutacion del Golden Path, por eso este SP queda
-- excluido de esa regla en test/test_contract_closure.sql. Las fallas se propagan
-- con THROW (VAL_001 para usuario ejecutor invalido).
--
-- DEC-077 (cambio aditivo): tres columnas AL FINAL del resultset, despues de totalRegistros (no mueven las previas):
-- idProgramaResponsable / nombreProgramaResponsable (programa responsable del grupo, ufn_programas_grupo_responsable; NULL si el
-- grupo no tiene programas vigentes) y esResponsable (BIT: el ejecutor coordina ese programa, ufn_programas_coordinador; 0 para
-- cualquier ejecutor que no sea su coordinador, p. ej. docente, decano o administrador).
-- BD-9 (2026-11-22, cambio aditivo): nombreDocente AL FINAL = nombre completo del titular del grupo (uv_docente_identidad), para que el
-- coordinador de OTRO programa de un grupo compartido vea al titular aunque este no este vinculado a su programa (NULL si no hay titular).
--
-- E2E H-32 / H-33 (migracion 92, cambios aditivos): @codigoCaracter AL FINAL de los parametros filtra por el caracter de la asignatura en los
-- planes de los programas que coordina el ejecutor (el mismo codigo que usp_consultar_asignaturas_coordinador_paginado); idPeriodoAcademico y
-- nombrePeriodoAcademico AL FINAL del resultset (despues de nombreDocente) para que las pantallas muestren y filtren por periodo.
-- La busqueda de texto (nombre del grupo, codigo o asignatura) ya no distingue tildes ni mayusculas.
--
-- SESSION_CONTEXT es estado de la conexion fisica: este SP captura el contexto
-- previo, aplica el del usuario ejecutor solo durante la consulta y SIEMPRE
-- restaura el previo (en exito y ante excepcion).
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera, programa responsable por uv_programa (antes, la tabla) y
-- comentario del CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_grupos_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @idAsignatura       UNIQUEIDENTIFIER = NULL,
    @filtroTexto        NVARCHAR(100)    = NULL,
    @numeroPagina       INT              = 1,
    @tamanoPagina       INT              = 10,
    @codigoCaracter     NVARCHAR(50)     = NULL
)
AS
    -- 1. Normalizacion de parametros con funciones de catalogo (sin valores quemados ni ISNULL)
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    -- Normalizacion de paginacion protegida (minimo 1, maximo 100)
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 10 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;

    -- Normalizacion de filtro de texto
    DECLARE @filtroNormalizado NVARCHAR(102) = CASE WHEN TRIM(@filtroTexto) IS NULL OR TRIM(@filtroTexto) = '' THEN NULL ELSE CONCAT('%', TRIM(@filtroTexto), '%') END;

    -- Normalizacion del caracter (vacio = sin filtro)
    DECLARE @caracterNormalizado NVARCHAR(50) = NULLIF(TRIM(@codigoCaracter), N'');

    -- 2. Variables de diagnostico y validacion
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    -- Contexto de sesion previo de la conexion (valor original, sin conversion), para restaurarlo.
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- PASO 1: 3. Validacion obligatoria de identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: 4. Validacion obligatoria de usuario ejecutor (no nulo y no GUID vacio)
        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: Validacion de entrada
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: 5. Establecer identidad temporal en el contexto de sesion para la vista securizada uv_auth_grupo
        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        -- PASO 5: 6. Consulta optimizada y deterministica a la vista securizada
        SELECT
            g.id,
            g.codigo,
            g.nombre,
            g.idAsignatura,
            g.nombreAsignatura,
            g.idDocente,
            g.capacidadMaximaPermitida,
            g.estudiantesActivos,
            g.cuposDisponibles,
            g.grupoEstaHablitado,
            g.fechaInicioPeriodoAcademico,
            g.fechaFinPeriodoAcademico,
            COUNT(*) OVER() AS totalRegistros,
            pr.idPrograma AS idProgramaResponsable,
            pr.nombre AS nombreProgramaResponsable,
            CAST(CASE WHEN pr.idPrograma IS NOT NULL
                     AND EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioDefecto) cp WHERE cp.idPrograma = pr.idPrograma) THEN 1 ELSE 0 END AS BIT) AS esResponsable,
            di.nombreCompleto AS nombreDocente,
            g.idPeriodoAcademico,
            per.nombre AS nombrePeriodoAcademico
        FROM dbo.uv_auth_grupo g
        INNER JOIN dbo.uv_periodo_academico per ON per.id = g.idPeriodoAcademico
        LEFT JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
        OUTER APPLY (SELECT TOP (1) r.idPrograma, nombre = p.nombrePrograma
                     FROM dbo.ufn_programas_grupo_responsable(g.id) r
                     INNER JOIN dbo.uv_programa p ON p.id = r.idPrograma) pr
        WHERE
            (@idPeriodoAcademico IS NULL OR g.idPeriodoAcademico = @idPeriodoAcademico)
            AND (@idAsignatura IS NULL OR g.idAsignatura = @idAsignatura)
            AND (
                @filtroNormalizado IS NULL
                OR g.nombre COLLATE Latin1_General_100_CI_AI LIKE @filtroNormalizado
                OR g.codigo LIKE @filtroNormalizado
                OR g.nombreAsignatura COLLATE Latin1_General_100_CI_AI LIKE @filtroNormalizado
            )
            AND (
                @caracterNormalizado IS NULL
                OR EXISTS (SELECT 1
                           FROM dbo.uv_asignatura_plan_estudio v
                           INNER JOIN dbo.uv_grupo_programa gp ON gp.idGrupo = g.id AND gp.idPrograma = v.idPrograma
                           INNER JOIN dbo.ufn_programas_coordinador(@idUsuarioDefecto) cp ON cp.idPrograma = v.idPrograma
                           WHERE v.idAsignatura = g.idAsignatura AND v.estaActivoVinculo = 1 AND v.codigoCaracter = @caracterNormalizado)
            )
        ORDER BY g.nombreAsignatura ASC, g.codigo ASC, g.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;

        -- PASO 6: 7. Restaurar el contexto previo de la conexion (no forzar NULL)
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;

    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): se restaura el contexto y el error, incluido el
        -- rechazo de validacion, se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO
