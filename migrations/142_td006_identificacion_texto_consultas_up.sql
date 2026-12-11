-- ============================================================================
-- MIGRACION UP 142: TD-006, procedimientos de consulta con el numero de identificacion en texto
--   TD-006: el numero de identificacion pasa a texto (NVARCHAR(20)); lleva a la BD 4 procedimientos con el parametro en texto.
--   Misma firma salvo el tipo de @numeroIdentificacion. Requiere la migracion 140.
--   Down: 142_td006_identificacion_texto_consultas_down.sql. Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 142 UP: TD-006, procedimientos de consulta con el numero de identificacion en texto';
GO
-- >>> schema/stored-procedures/usp_buscar_estudiante_por_documento_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_buscar_estudiante_por_documento_grupo (CULM-001 A.2-15; DEC-027; F-DOC-013; CONTRACT §8.2.3 A2-DB-9)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW ante ejecutor nulo, fuera de ambito o documento
-- invalido). Busqueda del estudiante a matricular a mano (GET /api/v1/grupos/{grupoId}/estudiantes/busqueda) y unica via
-- para resolver el estudiante de una matricula manual sin correo:
--   * Titularidad dentro del SP: el ejecutor debe ser el DOCENTE titular del grupo (Grupo.docente -> Docente.usuario);
--     si no, o el grupo no existe: THROW 51000 con DBCODE=SEC_002 (403).
--   * Documento nulo o @numeroIdentificacion <= 0: THROW 51000 con DBCODE=VAL_001 (400).
--   * Busqueda EXACTA por (Usuario.tipoIdIdentificacion, Usuario.numeroIdentificacion) de un usuario CON fila Estudiante
--     (un usuario que solo es docente, coordinador, decano o administrador da 0 filas). Sin LIKE y sin listar: 0 o 1 fila.
--   * Alcance institucional: solo devuelve al estudiante si no tiene vinculos (alta pendiente de matricula; excepcion
--     deliberada al fail-closed de DEC-031 §3, A2-C1) o si alguno de sus vinculos (EstudiantePrograma o EstudianteGrupo)
--     es de la institucion del grupo. Uno de otra institucion da 0 filas, igual que uno inexistente.
--   * Datos minimos: nombres, nombreCompleto, numeroIdentificacion, correoEnmascarado (primer caracter + '***' +
--     '@dominio'; el correo real nunca sale) y codigoEstadoMatriculaGrupo (su matricula en ESE grupo o NULL).
-- Solo lectura.
-- ============================================================================
-- SKILLS-BD lote 7 (2026-11-26): lecturas por uv_grupo, uv_docente_identidad, uv_usuario, uv_estudiante_identidad,
-- uv_estudiante_programa, uv_estudiante_grupo y uv_programa (antes, las tablas) y TRY/CATCH de lectura; mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_buscar_estudiante_por_documento_grupo]
(
    @idGrupo              UNIQUEIDENTIFIER,
    @idTipoIdentificacion UNIQUEIDENTIFIER,
    @numeroIdentificacion NVARCHAR(20),
    @idCorrelacion        UNIQUEIDENTIFIER,
    @idUsuarioEjecutor    UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idInstitucionGrupo   UNIQUEIDENTIFIER;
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

        -- PASO 3: titularidad del docente ejecutor sobre el grupo (SEC_002)
        IF @estadoResultado = 1
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_grupo g
                           INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                           WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioEjecutor AND d.estaActivoUsuario = 1)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SEC_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: documento obligatorio y con formato valido (VAL_001; TD-006: texto de 4 a 20 letras o digitos)
        SET @numeroIdentificacion = dbo.ufn_normalizar_numero_identificacion(@numeroIdentificacion);
        IF @estadoResultado = 1 AND (@idTipoIdentificacion IS NULL OR @numeroIdentificacion IS NULL OR dbo.ufn_validar_numero_identificacion(@numeroIdentificacion) = 0)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001', @p_param1 = 'numeroIdentificacion',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 5: institucion del grupo
        SELECT @idInstitucionGrupo = p.idInstitucion
        FROM dbo.uv_grupo_programa gpx   -- CULM-001 B2NM: vigencia S1
        INNER JOIN dbo.uv_programa p ON p.id = gpx.idPrograma
        WHERE gpx.idGrupo = @idGrupo;

        -- PASO 6: busqueda exacta de un estudiante, con alcance institucional y datos minimos
        SELECT TOP 1
            idEstudiante               = e.id,
            primerNombre               = u.primerNombre,
            segundoNombre              = u.segundoNombre,
            primerApellido             = u.primerApellido,
            segundoApellido            = u.segundoApellido,
            nombreCompleto             = CAST(CONCAT(LTRIM(RTRIM(CONCAT(u.primerNombre, N' ', u.segundoNombre))), N' ',
                                             LTRIM(RTRIM(CONCAT(u.primerApellido, N' ', u.segundoApellido)))) AS NVARCHAR(400)),
            numeroIdentificacion       = u.numeroIdentificacion,
            correoEnmascarado          = CAST(CASE WHEN CHARINDEX(N'@', u.correo) > 1 THEN CONCAT(LEFT(u.correo, 1), N'***', SUBSTRING(u.correo, CHARINDEX(N'@', u.correo), LEN(u.correo))) ELSE CONCAT(LEFT(u.correo, 1), N'***') END AS NVARCHAR(120)),
            codigoEstadoMatriculaGrupo = (SELECT TOP 1 eg.codigoEstadoEstudiante FROM dbo.uv_estudiante_grupo eg
                                          WHERE eg.idEstudiante = e.id AND eg.idGrupo = @idGrupo
                                          ORDER BY eg.id)
        FROM dbo.uv_usuario u
        INNER JOIN dbo.uv_estudiante_identidad e ON e.idUsuario = u.id
        WHERE u.idTipoIdentificacion = @idTipoIdentificacion
          AND u.numeroIdentificacion = @numeroIdentificacion
          AND (
                -- sin vinculos: alta pendiente de matricula (A2-C1)
                (NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa ep WHERE ep.idEstudiante = e.id)
                 AND NOT EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo eg WHERE eg.idEstudiante = e.id))
                -- algun vinculo en la institucion del grupo
                OR EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa ep
                           INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                           WHERE ep.idEstudiante = e.id AND p.idInstitucion = @idInstitucionGrupo)
                OR EXISTS (SELECT 1 FROM dbo.uv_estudiante_grupo eg
                           INNER JOIN dbo.uv_grupo_programa gpx ON gpx.idGrupo = eg.idGrupo   -- CULM-001 B2NM: vigencia S1
                           INNER JOIN dbo.uv_programa p ON p.id = gpx.idPrograma
                           WHERE eg.idEstudiante = e.id AND p.idInstitucion = @idInstitucionGrupo)
              )
        ORDER BY e.id;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_candidatos_docente_programa.sql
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
                    (@soloDigitos = 1 AND d.numeroIdentificacion LIKE @patron ESCAPE '\')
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
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @textoNombre NVARCHAR(100) = NULLIF(TRIM(@nombre), N'');
    DECLARE @textoCorreo NVARCHAR(100) = NULLIF(TRIM(@correo), N'');
    DECLARE @patronNombre NVARCHAR(320) = IIF(@textoNombre IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoNombre), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
    DECLARE @patronCorreo NVARCHAR(320) = IIF(@textoCorreo IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoCorreo), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
    DECLARE @textoBusqueda NVARCHAR(100) = NULLIF(TRIM(@busqueda), N'');
    DECLARE @patronBusquedaMay NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @patronBusquedaMin NVARCHAR(320) = CASE WHEN @textoBusqueda IS NULL THEN NULL ELSE
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(LOWER(@textoBusqueda), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%') END;
    DECLARE @filtroAcademico BIT = IIF(@idInstitucion IS NULL AND @idFacultad IS NULL AND @idPrograma IS NULL AND @idGrupo IS NULL, 0, 1);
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

        SET @ejecutorActivo = IIF(EXISTS (SELECT 1 FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEjecutor AND u.estaActivoUsuario = 1), 1, 0);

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
-- >>> schema/stored-procedures/usp_consultar_docentes_programa.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_docentes_programa (HU062 / HU089 / HU063)
--
-- Resultset: READ_QUERY_RESULTSET (filas de uv_auth_docente_programa + totalRegistros). NO es un
-- MUTATION_COMMAND_RESULTSET. Las fallas de RBAC/titularidad se propagan con THROW (mensaje tecnico
-- de catalogo, que lleva el codigo para el clasificador del backend).
-- Solo lectura: sin XACT_ABORT (las fallas se propagan con THROW sin condenar la transaccion del llamador).
-- Paginacion normalizada (pagina >= 1, tamano 1..100) igual que usp_consultar_grupos_paginado.
-- Busqueda: solo digitos => prefijo de numeroIdentificacion; en otro caso => contiene en nombreCompleto.
-- SESSION_CONTEXT se aplica solo durante la consulta y SIEMPRE se restaura.
-- MEJORAS-SERGIO-2026-11-18 (migracion 56): sin filtro ni columnas de tipo de vinculacion.
-- ============================================================================
-- SKILLS-BD lote 5 (2026-11-26): DECLARE en la cabecera (antes, dentro del BEGIN) y comentario del CATCH de lectura;
-- mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_docentes_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPrograma         UNIQUEIDENTIFIER,
    @numeroPagina       INT              = 1,
    @tamanoPagina       INT              = 10,
    @busqueda           NVARCHAR(50)     = NULL,
    @estaActivo         BIT              = NULL,
    @idDocente          UNIQUEIDENTIFIER = NULL,
    @idUsuario          UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @pagina INT = CASE WHEN @numeroPagina IS NULL OR @numeroPagina < 1 THEN 1 ELSE @numeroPagina END;
    DECLARE @tamano INT = CASE WHEN @tamanoPagina IS NULL OR @tamanoPagina < 1 THEN 10 ELSE CASE WHEN @tamanoPagina > 100 THEN 100 ELSE @tamanoPagina END END;
    DECLARE @offset INT = (@pagina - 1) * @tamano;

    DECLARE @texto NVARCHAR(50) = NULLIF(TRIM(@busqueda), '');
    DECLARE @textoEscapado NVARCHAR(110) = REPLACE(REPLACE(REPLACE(@texto, '\', '\\'), '%', '\%'), '_', '\_');
    DECLARE @soloDigitos BIT = CASE WHEN @texto IS NOT NULL AND @texto NOT LIKE '%[^0-9]%' THEN 1 ELSE 0 END;
    DECLARE @patron NVARCHAR(120) = CASE WHEN @texto IS NULL THEN NULL ELSE CASE WHEN @soloDigitos = 1 THEN CONCAT(@textoEscapado, '%') ELSE CONCAT('%', @textoEscapado, '%') END END;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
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

        -- PASO 4: Validacion de entrada
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 5: Fijar el contexto del ejecutor para las vistas uv_auth_*
        EXEC dbo.usp_establecer_contexto_usuario_ejecutor @p_idUsuario = @idUsuarioDefecto;

        -- PASO 6: Consulta y retorno de resultados
        SELECT
            d.idDocentePrograma, d.idDocente, d.idUsuario,
            d.idTipoIdentificacion, d.codigoTipoIdentificacion, d.numeroIdentificacion,
            d.primerNombre, d.segundoNombre, d.primerApellido, d.segundoApellido,
            d.nombreCompleto, d.correo,
            d.idPrograma, d.nombrePrograma, d.idFacultad, d.nombreFacultad, d.idInstitucion,
            d.fechaVinculacionUtc, d.estaActivoVinculacion, d.estaActivoUsuario, d.estaActivoDocentePrograma,
            d.totalGruposPrograma,
            COUNT(*) OVER() AS totalRegistros
        FROM dbo.uv_auth_docente_programa d
        WHERE d.idPrograma = @idProgramaDefecto
          AND (@estaActivo IS NULL OR d.estaActivoDocentePrograma = @estaActivo)
          AND (@idDocente IS NULL OR d.idDocente = @idDocente)
          AND (@idUsuario IS NULL OR d.idUsuario = @idUsuario)
          AND (
                @patron IS NULL
                OR (@soloDigitos = 1 AND d.numeroIdentificacion LIKE @patron ESCAPE '\')
                OR (@soloDigitos = 0 AND d.nombreCompleto COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE '\')
              )
        ORDER BY d.nombreCompleto ASC, d.idDocente ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;

        -- PASO 7: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 8: consulta de lectura (READ_QUERY_RESULTSET): se restaura el contexto y el error, incluido el
        -- rechazo de validacion, se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
