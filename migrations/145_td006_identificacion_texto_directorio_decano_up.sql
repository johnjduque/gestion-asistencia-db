-- ============================================================================
-- MIGRACION UP 145: TD-006, directorio de estudiantes y alta de decano con el numero en texto
--   La 144 (decision 10B parte 2) reescribio estos tres procedimientos desde la version con INT; la 145 deja la
--   version final (NVARCHAR(20), sin ISNULL, COALESCE ni IIF). Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 145 UP: TD-006, directorio de estudiantes y alta de decano';
GO
-- >>> schema/stored-procedures/usp_consultar_directorio_estudiantes_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_directorio_estudiantes_paginado (CULM-001 A.2-1; F-COO-001, F-COO-002, F-DOC-013; CONTRACT §8.2.1)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET + totalRegistros (THROW ante ejecutor nulo).
-- Directorio de estudiantes de GET /api/v1/estudiantes y /{id} con el AMBITO DENTRO DEL SP (union si el ejecutor
-- tiene varios roles; el ejecutor debe ser un usuario activo):
--   * ADMINISTRADOR: solo su institucion (DEC-031 §3): estudiantes con EstudiantePrograma en un programa de su
--     institucion o con EstudianteGrupo en un grupo de su institucion. Un estudiante sin ningun vinculo no tiene
--     institucion resoluble y no aparece (fail-closed).
--   * COORDINADOR activo: estudiantes con EstudiantePrograma en sus programas.
--   * DOCENTE: estudiantes con alguna matricula (en cualquier estado: padron historico) en sus grupos.
--   * Cualquier otro rol: ambito vacio.
-- Modo listado (@idEstudiante NULL): 12 columnas + idPrograma, nombrePrograma y semestreActual al final (migracion 63; 15), orden primerApellido, primerNombre, numeroIdentificacion, id;
-- paginacion protegida (pagina >= 1, tamano 1..100). Los filtros solo restringen dentro del ambito: igualdad para tipo
-- y numero de documento, LIKE con escape de %, _ y \ sobre UPPER(nombreCompleto) y LOWER(correo), y EXISTS sobre
-- uv_estudiante para los academicos.
-- Modo detalle (@idEstudiante no nulo): las 11 columnas del estudiante mas 12 de contexto academico (institucion,
-- facultad, programa, plan, asignatura y grupo, con id y nombre) LIMITADAS AL AMBITO del ejecutor: una fila por
-- contexto visible o una sola con contexto NULL. Fuera de ambito: 0 filas (el backend responde 404). Solo lectura.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): ambito y contexto por uv_administrador, uv_coordinador_identidad, uv_docente_identidad,
-- uv_programa, uv_asignatura_plan_estudio, uv_grupo, uv_estudiante_grupo, uv_estudiante_programa y la vista nueva
-- uv_estudiante_programa_semestre (antes, las tablas), IF con BEGIN/END y TRY/CATCH de lectura; mismo resultado.
-- E2E P3 V2B-229: @busqueda (una sola caja) busca por nombre, correo o numero de documento (parcial, sin tildes en el nombre); se suma a los
-- filtros @nombre, @correo y @numeroIdentificacion, que siguen exactos como antes. Parametro opcional al final: los llamadores existentes no cambian.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_directorio_estudiantes_paginado]
(
    @idUsuarioEjecutor    UNIQUEIDENTIFIER,
    @idCorrelacion        UNIQUEIDENTIFIER,
    @idEstudiante         UNIQUEIDENTIFIER = NULL,
    @idTipoIdentificacion UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion NVARCHAR(20)              = NULL,
    @nombre               NVARCHAR(100)    = NULL,
    @correo               NVARCHAR(100)    = NULL,
    @idInstitucion        UNIQUEIDENTIFIER = NULL,
    @idFacultad           UNIQUEIDENTIFIER = NULL,
    @idPrograma           UNIQUEIDENTIFIER = NULL,
    @idGrupo              UNIQUEIDENTIFIER = NULL,
    @activo               BIT              = NULL,
    @numeroPagina         INT              = 1,
    @tamanoPagina         INT              = 20,
    @busqueda             NVARCHAR(100)    = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 20 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @textoNombre NVARCHAR(100) = NULLIF(TRIM(@nombre), N'');
    DECLARE @textoCorreo NVARCHAR(100) = NULLIF(TRIM(@correo), N'');
    DECLARE @patronNombre NVARCHAR(320) = CASE WHEN @textoNombre IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoNombre), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronCorreo NVARCHAR(320) = CASE WHEN @textoCorreo IS NULL THEN NULL ELSE CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoCorreo), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @textoBusqueda NVARCHAR(100) = NULLIF(TRIM(@busqueda), N'');
    DECLARE @patronBusquedaMay NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronBusquedaMin NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @filtroAcademico BIT = CASE WHEN @idInstitucion IS NULL AND @idFacultad IS NULL AND @idPrograma IS NULL AND @idGrupo IS NULL THEN 0 ELSE 1 END;
    DECLARE @ejecutorActivo BIT = 0;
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

        -- PASO 2.1 (CULM-001 B2NM, S4/A.2): un programa fuera de la coordinacion del ejecutor -> COO_003 (403); no aplica a administrador ni docente.
        IF @estadoResultado = 1 AND @idPrograma IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor))
           AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = @idPrograma)
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_administrador ad WHERE ad.idUsuario = @idUsuarioEjecutor)
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_docente_identidad dd WHERE dd.idUsuario = @idUsuarioEjecutor)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'COO_003',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SET @ejecutorActivo = CASE WHEN EXISTS (SELECT 1 FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEjecutor AND u.estaActivoUsuario = 1) THEN 1 ELSE 0 END;

        -- PASO 3: modo listado
        IF @idEstudiante IS NULL
        BEGIN
            ;WITH ambito AS (
                -- ADMINISTRADOR: matriculas en grupos de su institucion
                SELECT eg.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_asignatura_plan_estudio v ON v.idInstitucion = ad.idInstitucion AND v.estaActivoVinculo = 1
                INNER JOIN dbo.uv_grupo g ON g.idAsignatura = v.idAsignatura
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
                UNION
                -- ADMINISTRADOR: inscripciones en programas de su institucion
                SELECT ep.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_programa p ON p.idInstitucion = ad.idInstitucion
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
                UNION
                -- COORDINADOR activo: inscripciones en sus programas
                SELECT ep.idEstudiante
                FROM dbo.uv_coordinador_identidad c
                INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND @ejecutorActivo = 1
                UNION
                -- DOCENTE: matriculas (cualquier estado) en sus grupos
                SELECT eg.idEstudiante
                FROM dbo.uv_docente_identidad d
                INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE d.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
            )
            SELECT
                id                   = e.id,
                idUsuario            = u.id,
                tipoIdentificacionId = u.idTipoIdentificacion,
                numeroIdentificacion = u.numeroIdentificacion,
                primerApellido       = u.primerApellido,
                segundoApellido      = u.segundoApellido,
                primerNombre         = u.primerNombre,
                segundoNombre        = u.segundoNombre,
                nombreCompleto       = CAST(u.nombreCompleto AS NVARCHAR(400)),
                correo               = u.correo,
                estaActivoUsuario    = u.estaActivoUsuario,
                totalRegistros       = COUNT(*) OVER(),
                idPrograma           = pr.idPrograma,
                nombrePrograma       = pr.nombrePrograma,
                semestreActual       = pr.semestreActual
            FROM dbo.uv_estudiante_identidad e
            INNER JOIN dbo.uv_usuario u ON u.id = e.idUsuario
            -- Programa del estudiante dentro del ambito del ejecutor (coordinador: los que coordina; administrador: su institucion) y,
            -- con @idPrograma, solo ese; si hay varios, el de menor nombre. Docente: sin programa.
            OUTER APPLY (
                SELECT TOP (1) idPrograma = p.id, nombrePrograma = p.nombrePrograma, semestreActual = CAST(ep.semestreActual AS INT)
                FROM dbo.uv_estudiante_programa_semestre ep
                INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                WHERE ep.idEstudiante = e.id
                  AND (@idPrograma IS NULL OR ep.idPrograma = @idPrograma)
                  AND (EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = p.id)
                       OR EXISTS (SELECT 1 FROM dbo.uv_administrador ad
                                  WHERE ad.idUsuario = @idUsuarioEjecutor AND ad.idInstitucion = p.idInstitucion))
                ORDER BY p.nombrePrograma ASC, p.id ASC
            ) pr
            WHERE e.id IN (SELECT amb.idEstudiante FROM ambito amb)
              AND (@idTipoIdentificacion IS NULL OR u.idTipoIdentificacion = @idTipoIdentificacion)
              AND (@numeroIdentificacion IS NULL OR u.numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion))
              AND (@patronNombre IS NULL OR UPPER(u.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patronNombre ESCAPE N'\')
              AND (@patronCorreo IS NULL OR LOWER(u.correo) LIKE @patronCorreo ESCAPE N'\')
              AND (@activo IS NULL OR u.estaActivoUsuario = @activo)
              AND (@textoBusqueda IS NULL
                   OR UPPER(u.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patronBusquedaMay ESCAPE N'\'
                   OR LOWER(u.correo) LIKE @patronBusquedaMin ESCAPE N'\'
                   OR CAST(u.numeroIdentificacion AS NVARCHAR(20)) LIKE @patronBusquedaMin ESCAPE N'\')
              AND (@filtroAcademico = 0 OR EXISTS (
                    SELECT 1 FROM dbo.uv_estudiante x
                    WHERE x.id = e.id
                      AND (@idInstitucion IS NULL OR x.idInstitucion = @idInstitucion)
                      AND (@idFacultad IS NULL OR x.idFacultad = @idFacultad)
                      AND (@idPrograma IS NULL OR (x.idPrograma = @idPrograma AND x.tieneVinculoPrograma = 1))
                      AND (@idGrupo IS NULL OR x.idGrupo = @idGrupo)))
            ORDER BY u.primerApellido ASC, u.primerNombre ASC, u.numeroIdentificacion ASC, e.id ASC
            OFFSET @offset ROWS
            FETCH NEXT @tamano ROWS ONLY;
        END
        ELSE
        BEGIN
            -- PASO 4: modo detalle (contextos limitados al ambito del ejecutor)
            ;WITH ambito AS (
                -- ADMINISTRADOR: matriculas en grupos de su institucion
                SELECT eg.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_asignatura_plan_estudio v ON v.idInstitucion = ad.idInstitucion AND v.estaActivoVinculo = 1
                INNER JOIN dbo.uv_grupo g ON g.idAsignatura = v.idAsignatura
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.idEstudiante = @idEstudiante
                UNION
                -- ADMINISTRADOR: inscripciones en programas de su institucion
                SELECT ep.idEstudiante
                FROM dbo.uv_administrador ad
                INNER JOIN dbo.uv_programa p ON p.idInstitucion = ad.idInstitucion
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE ad.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND ep.idEstudiante = @idEstudiante
                UNION
                -- COORDINADOR activo: inscripciones en sus programas
                SELECT ep.idEstudiante
                FROM dbo.uv_coordinador_identidad c
                INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                INNER JOIN dbo.uv_estudiante_programa ep ON ep.idPrograma = p.id
                WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND @ejecutorActivo = 1 AND ep.idEstudiante = @idEstudiante
                UNION
                -- DOCENTE: matriculas (cualquier estado) en sus grupos
                SELECT eg.idEstudiante
                FROM dbo.uv_docente_identidad d
                INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = g.id
                WHERE d.idUsuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.idEstudiante = @idEstudiante
            ),
            contexto AS (
                SELECT DISTINCT
                    x.idInstitucion, x.nombreInstitucion, x.idFacultad, x.nombreFacultad, x.idPrograma, x.nombrePrograma,
                    x.idPlanEstudio, inpPlanEstudio = CAST(x.inpPlanEstudio AS NVARCHAR(20)), x.idAsignatura, x.nombreAsignatura,
                    x.idGrupo, x.nombreGrupo
                FROM dbo.uv_estudiante x
                WHERE x.id = @idEstudiante
                  AND @ejecutorActivo = 1
                  AND (EXISTS (SELECT 1 FROM dbo.uv_administrador ad WHERE ad.idUsuario = @idUsuarioEjecutor AND ad.idInstitucion = x.idInstitucion)
                       OR EXISTS (SELECT 1 FROM dbo.uv_coordinador_identidad c INNER JOIN dbo.uv_programa p ON p.idCoordinador = c.id
                                  WHERE c.idUsuario = @idUsuarioEjecutor AND c.estaActivoRolCoordinador = 1 AND p.id = x.idPrograma AND x.tieneVinculoPrograma = 1)
                       OR EXISTS (SELECT 1 FROM dbo.uv_docente_identidad d INNER JOIN dbo.uv_grupo g ON g.idDocente = d.id
                                  WHERE d.idUsuario = @idUsuarioEjecutor AND g.id = x.idGrupo))
            )
            SELECT
                id                   = e.id,
                idUsuario            = u.id,
                tipoIdentificacionId = u.idTipoIdentificacion,
                numeroIdentificacion = u.numeroIdentificacion,
                primerApellido       = u.primerApellido,
                segundoApellido      = u.segundoApellido,
                primerNombre         = u.primerNombre,
                segundoNombre        = u.segundoNombre,
                nombreCompleto       = CAST(u.nombreCompleto AS NVARCHAR(400)),
                correo               = u.correo,
                estaActivoUsuario    = u.estaActivoUsuario,
                idInstitucion        = c.idInstitucion,
                nombreInstitucion    = c.nombreInstitucion,
                idFacultad           = c.idFacultad,
                nombreFacultad       = c.nombreFacultad,
                idPrograma           = c.idPrograma,
                nombrePrograma       = c.nombrePrograma,
                idPlanEstudio        = c.idPlanEstudio,
                inpPlanEstudio       = c.inpPlanEstudio,
                idAsignatura         = c.idAsignatura,
                nombreAsignatura     = c.nombreAsignatura,
                idGrupo              = c.idGrupo,
                nombreGrupo          = c.nombreGrupo
            FROM dbo.uv_estudiante_identidad e
            INNER JOIN dbo.uv_usuario u ON u.id = e.idUsuario
            LEFT JOIN contexto c ON 1 = 1
            WHERE e.id = @idEstudiante
              AND e.id IN (SELECT amb.idEstudiante FROM ambito amb)
            ORDER BY c.nombreInstitucion ASC, c.nombreFacultad ASC, c.nombrePrograma ASC, c.nombreAsignatura ASC, c.nombreGrupo ASC, c.idGrupo ASC;
        END
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_crear_decano.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 D.9-a (F-ADM-024): DEC_020 si la persona ya es decano activo (sobre la firma con @idTipoIdIdentificacion de D.5).
-- FIX-CIERRE-001: la facultad se resuelve por id o por nombre exacto (sin LIKE); una facultad indicada que no existe -> FAC_001 sin crear nada;
-- sin facultad (id y nombre nulos o vacios) se crea el decano sin facultad (HU178).
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE del cuerpo a la cabecera, PASO en el CATCH, IF con BEGIN/END, IIF en lugar de COALESCE y
-- estado del rol por uv_decano_rol (antes, la tabla).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_decano]
(
    @idDecano               UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion    NVARCHAR(20),
    @primerNombre            NVARCHAR(50),
    @segundoNombre           NVARCHAR(50),
    @primerApellido          NVARCHAR(50),
    @segundoApellido         NVARCHAR(50),
    @correo                  NVARCHAR(100),
    @idFacultad              UNIQUEIDENTIFIER = NULL,
    @nombreFacultad          NVARCHAR(150)    = NULL,
    @password                NVARCHAR(500),
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion  UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idDecanoDefecto          UNIQUEIDENTIFIER = @idDecano;
    DECLARE @idFacultadDefecto        UNIQUEIDENTIFIER = @idFacultad;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreFacultadDef        NVARCHAR(150)    = TRIM(@nombreFacultad);


    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    -- Control de ownership transaccional (ver docs/procedimiento-transacciones)
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @facultadIndicada           NVARCHAR(150);
    DECLARE @estadoTransaccionCatch     INT;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Validación de presencia del identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de perfil RBAC del usuario ejecutor si es suministrado
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2 (FIX-CIERRE-001): la facultad destino se resuelve solo por identificador o por nombre EXACTO (sin distinguir mayusculas ni
        -- espacios extremos). Antes el nombre coincidia por LIKE '%x%' y se tomaba la primera facultad alfabetica. Si se indica una facultad
        -- (id o nombre) y no existe -> FAC_001 y no se crea nada; si no se indica ninguna, el decano se crea sin facultad (HU178). Se decide
        -- ANTES de abrir la transaccion: el rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC.
        IF @estadoResultado = 1 AND @idFacultadDefecto IS NULL AND @nombreFacultadDef IS NOT NULL AND @nombreFacultadDef <> ''
        BEGIN
            SELECT TOP 1 @idFacultadDefecto = id
            FROM [dbo].[uv_facultad]
            WHERE LOWER(TRIM(nombreFacultad)) = LOWER(@nombreFacultadDef)
            ORDER BY id ASC;
        END

        IF @estadoResultado = 1
           AND (@idFacultad IS NOT NULL OR (@nombreFacultadDef IS NOT NULL AND @nombreFacultadDef <> ''))
           AND (@idFacultadDefecto IS NULL OR NOT EXISTS (SELECT 1 FROM [dbo].[uv_facultad] WHERE id = @idFacultadDefecto))
        BEGIN
            SET @facultadIndicada = CASE WHEN @idFacultad IS NULL THEN @nombreFacultadDef ELSE CONVERT(NVARCHAR(36), @idFacultad) END;
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_001',
                @p_param1 = @facultadIndicada,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2.5 (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (DEC_020 o DEC_021) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'DECANO',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2.6 (E2E F-02): la facultad indicada ya tiene un titular activo distinto: FAC_003 antes de abrir la transaccion (sin escrituras ni
        --          reversion, apto para INSERT ... EXEC). usp_crear_decano_interno repite la comprobacion bajo bloqueo para las altas simultaneas.
        IF @estadoResultado = 1 AND @idFacultadDefecto IS NOT NULL
           AND EXISTS (SELECT 1 FROM dbo.Facultad f
                       INNER JOIN dbo.uv_decano_rol d ON d.id = f.decano
                       WHERE f.id = @idFacultadDefecto AND d.estaActivoRolDecano = 1
                         AND (@idPersonaExistente IS NULL OR d.idUsuario <> @idPersonaExistente))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'FAC_003',
                @p_param1 = @idFacultadDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: apertura de transaccion (o savepoint) y delegacion de persona + rol Decano al nucleo usp_crear_decano_interno (DEC-065 (5))
        IF @estadoResultado = 1
        BEGIN
            SET @conteoTransaccionesInicial = @@TRANCOUNT;

            IF @conteoTransaccionesInicial = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION usp_crear_decano;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_decano_interno
                @idDecano = @idDecanoDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = @idFacultadDefecto,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 5: Finalización de la transacción respetando ownership (ver docs/procedimiento-transacciones)
        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1
            BEGIN
                IF @estadoResultado = 1
                BEGIN
                    COMMIT TRANSACTION;
                END
                ELSE
                BEGIN
                    ROLLBACK TRANSACTION;
                END
            END
            ELSE IF XACT_STATE() = -1
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1
        BEGIN
            IF XACT_STATE() = 1 AND @estadoResultado = 0
            BEGIN
                ROLLBACK TRANSACTION usp_crear_decano;
            END
            -- XACT_STATE() = -1 con transacción externa: no es propietaria, no se toca (ver PASO 10 del contrato)
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: reversion respetando ownership; transaccion externa condenada se propaga; si no, SYS_001
        SET @estadoTransaccionCatch = XACT_STATE();

        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION usp_crear_decano;
        END

        -- Transacción externa quedó doomed y no nos pertenece: propagar la excepción original al propietario
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
GO
-- >>> schema/stored-procedures/usp_crear_decano_con_facultad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_crear_decano_con_facultad (CULM-001 / DEC-065 (5); HU116, F-ADM-024)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con la tupla canonica (idCorrelacion, mensajeUsuarioResultado,
-- mensajeTecnicoResultado, estadoResultado) + idDecano, idFacultad, nombreFacultad (NULL si estadoResultado = 0).
--
-- El administrador registra, en UNA transaccion, a la persona decano y la facultad que titulara. Las validaciones de la facultad y del decano
-- (que no escriben) se resuelven ANTES de abrir la transaccion; el resto de la escritura es todo o nada:
--   * RBAC ADMINISTRADOR (SEC_001), igual que usp_crear_decano y usp_crear_facultad; ejecutor obligatorio (GEN_002);
--   * nombre de la facultad de 3 a 50 caracteres (GEN_002) y unico (GEN_003), como usp_crear_facultad;
--   * institucion existente (GEN_001); si se omite, la primera activa (misma regla de usp_crear_facultad);
--   * la persona no puede ser ya decano activo (DEC_020).
--   Luego, dentro de la transaccion: usp_crear_decano_interno (persona + rol) y usp_crear_facultad_interno (con ese decano). Cualquier error
--   revierte persona, rol y facultad: no queda ninguna persona huerfana.
-- @codigoFacultad se acepta por compatibilidad con el formulario; dbo.Facultad no tiene columna de codigo, de modo que no se persiste.
-- Transaccion propia o SAVE TRANSACTION cuando el llamador ya tiene una.
-- ============================================================================
-- SKILLS-BD lote 4 (2026-11-25): rol de decano por uv_decano_rol (antes, la tabla) e IF con BEGIN/END; mismo comportamiento.
-- TD-093 (migracion 96, 2026-12-04): la persona y el rol se validan con usp_resolver_persona_alta_interno (tipo y numero de documento y
-- correo); antes se buscaba solo por correo o numero, sin el tipo.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_decano_con_facultad]
(
    @idDecano               UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion   NVARCHAR(20),
    @primerNombre           NVARCHAR(50),
    @segundoNombre          NVARCHAR(50),
    @primerApellido         NVARCHAR(50),
    @segundoApellido        NVARCHAR(50),
    @correo                 NVARCHAR(100),
    @password               NVARCHAR(500),
    @nombreFacultad         NVARCHAR(150),
    @codigoFacultad         NVARCHAR(20)     = NULL,
    @idInstitucion          UNIQUEIDENTIFIER,
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor      UNIQUEIDENTIFIER = NULL,
    @idTipoIdIdentificacion UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTipoPersona            UNIQUEIDENTIFIER;
    DECLARE @idPersonaExistente       UNIQUEIDENTIFIER;
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucionDefecto     UNIQUEIDENTIFIER = @idInstitucion;
    DECLARE @idDecanoDefecto          UNIQUEIDENTIFIER = @idDecano;
    DECLARE @idFacultadNueva          UNIQUEIDENTIFIER = NEWID();
    DECLARE @nombreFacultadDef        NVARCHAR(150)    = TRIM(@nombreFacultad);

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @estadoTransaccionCatch INT;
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

        -- PASO 2: ejecutor obligatorio y perfil ADMINISTRADOR
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: institucion por defecto (primera activa), igual que usp_crear_facultad
        IF @estadoResultado = 1 AND @idInstitucionDefecto IS NULL
        BEGIN
            SELECT TOP 1 @idInstitucionDefecto = id
            FROM dbo.uv_institucion
            WHERE estaActivaInstitucion = 1
            ORDER BY id ASC;
        END

        -- PASO 4: validaciones de la facultad (mismos codigos que usp_crear_facultad), ANTES de crear la persona
        IF @estadoResultado = 1 AND (@nombreFacultadDef IS NULL OR LEN(@nombreFacultadDef) < 3 OR LEN(@nombreFacultadDef) > 50)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'Nombre de Facultad',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Longitud invalida (3-50). Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND EXISTS (SELECT 1 FROM dbo.uv_facultad WHERE nombreFacultad = @nombreFacultadDef COLLATE Latin1_General_100_CI_AI)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_003',
                @p_param1 = 'Facultad',
                @p_param2 = 'nombre',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Conflicto de unicidad para nombre: ', @nombreFacultadDef, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1 AND (@idInstitucionDefecto IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_institucion WHERE id = @idInstitucionDefecto))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = 'Institucion',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5 (TD-093; D.9-a, DEC-073): persona por tipo y numero de documento y por correo (ADS_004 si son personas distintas), rol ya
        --          asignado (DEC_020 o DEC_021) y, si es persona nueva, correo institucional (VCE_008). Se decide ANTES de abrir la transaccion: el
        --          rechazo no escribe y el SP sigue siendo apto para INSERT ... EXEC (DEC-036).
        IF @estadoResultado = 1
        BEGIN
            SET @idTipoPersona = @idTipoIdIdentificacion;
            EXEC dbo.usp_resolver_persona_alta_interno
                @idTipoIdIdentificacion = @idTipoPersona OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @correo = @correo,
                @codigoRol = 'DECANO',
                @validarCorreoInstitucional = 1,
                @idUsuario = @idPersonaExistente OUTPUT,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 6: transaccion unica (propia o savepoint): persona + rol Decano y despues la facultad con ese decano
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION svp_crear_decano_facultad;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_crear_decano_interno
                @idDecano = @idDecanoDefecto OUTPUT,
                @numeroIdentificacion = @numeroIdentificacion,
                @primerNombre = @primerNombre,
                @segundoNombre = @segundoNombre,
                @primerApellido = @primerApellido,
                @segundoApellido = @segundoApellido,
                @correo = @correo,
                @password = @password,
                @idFacultad = NULL,
                @idTipoIdIdentificacion = @idTipoIdIdentificacion,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_crear_facultad_interno
                    @id = @idFacultadNueva,
                    @nombre = @nombreFacultadDef,
                    @idInstitucion = @idInstitucionDefecto,
                    @idDecano = @idDecanoDefecto,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END

            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'Decano y facultad',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' IdDecano: ', @idDecanoDefecto, ' IdFacultad: ', @idFacultadNueva, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- Cierre respetando el ownership: un fallo tras abrir la transaccion revierte persona, rol y facultad
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1
                BEGIN
                    IF @estadoResultado = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    ELSE
                    BEGIN
                        ROLLBACK TRANSACTION;
                    END
                END
                ELSE IF XACT_STATE() = -1
                BEGIN
                    ROLLBACK TRANSACTION;
                END
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND XACT_STATE() = 1 AND @estadoResultado = 0
            BEGIN
                ROLLBACK TRANSACTION svp_crear_decano_facultad;
            END
        END
    END TRY
    BEGIN CATCH
        SET @estadoTransaccionCatch = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION svp_crear_decano_facultad;
        END

        -- Transaccion externa condenada que no nos pertenece: se propaga al propietario
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idDecano                = CASE WHEN @estadoResultado = 1 THEN @idDecanoDefecto ELSE NULL END,
        idFacultad              = CASE WHEN @estadoResultado = 1 THEN @idFacultadNueva ELSE NULL END,
        nombreFacultad          = CASE WHEN @estadoResultado = 1 THEN @nombreFacultadDef ELSE NULL END;
END;
GO
GO
