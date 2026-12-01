-- ============================================================================
-- MIGRACION UP 80: campana E2E 2026-11-30, paquete D (padron y busquedas)
--   H-24: uv_estudiante agrega una fila sin grupo por cada EstudiantePrograma sin matriculas en grupos de ese programa (un estudiante vinculado a un
--         programa existe aunque no tenga grupos). H-59 (usp_consultar_kpis_institucion) NO va en esta migracion: depende de vistas de resumen que ninguna migracion anterior actualiza; llega con el deploy de schema/.
--   H-28: las busquedas de texto (CHARINDEX / LIKE) comparan con COLLATE Latin1_General_100_CI_AI (sin distinguir mayusculas, tildes ni la enie).
--   H-30: usp_buscar_estudiantes_institucion_paginado tambien busca por correo.
--   Down: 80_e2e_d_padron_busquedas_down.sql (restaura el texto anterior de cada objeto).
-- Sin cambios de columnas ni de parametros de los SP (mismo resultset); solo CREATE OR ALTER, por lo que los permisos del rol runtime se conservan. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 80 UP: padron y busquedas';
GO
-- ---- schema/views/uv_docente_programa.sql (dependencia: vista al dia con el esquema actual)

-- HU062/HU089: una fila por vinculo (docente, programa). No depende de los grupos (un docente recien
-- vinculado aparece con totalGruposPrograma = 0). uv_docente y uv_auth_docente no cambian.
-- MEJORAS-SERGIO-2026-11-18 (migracion 56): sin columnas de tipo de vinculacion.
CREATE OR ALTER VIEW [dbo].[uv_docente_programa]
AS
SELECT		idDocentePrograma = dp.id,
			idDocente = di.id,
			di.idUsuario,

			idTipoIdentificacion = u.idTipoIdentificacion,
			codigoTipoIdentificacion = u.TipoIdentificacion,
			u.numeroIdentificacion,
			u.primerNombre,
			u.segundoNombre,
			u.primerApellido,
			u.segundoApellido,
			u.nombreCompleto,
			u.correo,

			idPrograma = pr.id,
			pr.nombrePrograma,
			pr.idFacultad,
			pr.nombreFacultad,
			pr.idInstitucion,

			dp.fechaVinculacionUtc,
			estaActivoVinculacion = dp.estado,
			estaActivoUsuario = u.estaActivoUsuario,
			estaActivoDocentePrograma = IIF(dp.estado = 1 AND u.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 1, 0),

			totalGruposPrograma = (
				SELECT	COUNT(DISTINCT x.idGrupo)
				FROM	uv_docente x
				WHERE	x.id = di.id AND x.idPrograma = pr.id
			)
FROM		DocentePrograma dp
INNER JOIN	uv_docente_identidad di
ON			dp.docente = di.id
INNER JOIN	uv_usuario u
ON			di.idUsuario = u.id
INNER JOIN	uv_programa pr
ON			dp.programa = pr.id
GO

-- ---- schema/views/uv_auth_docente_programa.sql (dependencia: vista al dia con el esquema actual)

-- Vista con ambito (fail-closed): sin contexto de ejecutor => 0 filas. Admin de la institucion, decano de
-- la facultad, coordinador del programa de la fila, o el propio docente.
CREATE OR ALTER VIEW [dbo].[uv_auth_docente_programa]
AS
SELECT  d.idDocentePrograma,
        d.idDocente,
        d.idUsuario,
        d.idTipoIdentificacion,
        d.codigoTipoIdentificacion,
        d.numeroIdentificacion,
        d.primerNombre,
        d.segundoNombre,
        d.primerApellido,
        d.segundoApellido,
        d.nombreCompleto,
        d.correo,
        d.idPrograma,
        d.nombrePrograma,
        d.idFacultad,
        d.nombreFacultad,
        d.idInstitucion,
        d.fechaVinculacionUtc,
        d.estaActivoVinculacion,
        d.estaActivoUsuario,
        d.estaActivoDocentePrograma,
        d.totalGruposPrograma
FROM    dbo.uv_docente_programa d
WHERE   dbo.ufn_obtener_usuario_ejecutor_contexto() IS NOT NULL
   AND  (
            EXISTS (
                SELECT 1 FROM dbo.Administrador a
                WHERE a.usuario = dbo.ufn_obtener_usuario_ejecutor_contexto() AND a.institucion = d.idInstitucion
            )
        OR  EXISTS (
                SELECT 1 FROM dbo.Decano dec INNER JOIN dbo.Facultad f ON dec.id = f.decano
                WHERE dec.usuario = dbo.ufn_obtener_usuario_ejecutor_contexto() AND f.id = d.idFacultad
            )
        OR  EXISTS (
                SELECT 1 FROM dbo.Coordinador c INNER JOIN dbo.Programa pr ON c.id = pr.coordinador
                WHERE c.usuario = dbo.ufn_obtener_usuario_ejecutor_contexto() AND pr.id = d.idPrograma
            )
        OR  d.idUsuario = dbo.ufn_obtener_usuario_ejecutor_contexto()
        );
GO

-- ---- schema/views/uv_asignatura.sql (dependencia: vista al dia con el esquema actual)

-- CULM-001 B2NM (DEC-019): catalogo de asignaturas, 1 fila por asignatura. La pertenencia a planes vive en
-- uv_asignatura_plan_estudio (tabla puente AsignaturaPlanEstudio).
CREATE OR ALTER  VIEW [dbo].[uv_asignatura]
AS
SELECT		id = a.id,
			codigo = a.codigo,
			nombre = a.nombre,
			credito = a.credito,
			horasSemanales = a.horasSemanales,
			idArea = ar.id,
			nombreArea = ar.nombre,
			idComponente = co.id,
			nombreComponente = co.nombre,
			estaActivaAsignatura = a.estado,
			estaActivaTextoAsignatura = IIF(a.estado = 1, 'SI', 'NO'),
			totalPlanesActivos = (SELECT COUNT(*) FROM AsignaturaPlanEstudio x WHERE x.asignatura = a.id AND x.estaActivo = 1)

FROM		Asignatura a
INNER JOIN	uv_area ar
ON			a.area = ar.id
INNER JOIN	uv_componente co
ON			a.componente = co.id
GO

-- ---- schema/views/uv_asignatura_plan_estudio.sql (dependencia: vista al dia con el esquema actual)

-- CULM-001 B2NM (CONTRACT 2.5): 1 fila por vinculo (asignatura, semestre de un plan), con caracter y programa.
CREATE OR ALTER VIEW [dbo].[uv_asignatura_plan_estudio]
AS
SELECT  idAsignaturaPlanEstudio = ape.id,
        idAsignatura = a.id,
        codigoAsignatura = a.codigo,
        nombreAsignatura = a.nombre,
        credito = a.credito,
        horasSemanales = a.horasSemanales,
        idArea = a.idArea,
        nombreArea = a.nombreArea,
        idComponente = a.idComponente,
        codigoComponente = co.codigo,
        nombreComponente = a.nombreComponente,
        estaActivaAsignatura = a.estaActivaAsignatura,
        idSemestrePlanEstudio = sp.id,
        idSemestre = sp.idSemestre,
        numeroSemestre = sp.numeroSemestre,
        codigoSemestre = s.codigo,
        idPlanEstudio = pe.id,
        inpPlanEstudio = pe.inp,
        estaActivoPlan = pe.estaActivoPlanEstudio,
        idPrograma = pr.id,
        nombrePrograma = pr.nombrePrograma,
        idFacultad = pr.idFacultad,
        idInstitucion = pr.idInstitucion,
        idCaracter = ca.id,
        codigoCaracter = ca.codigo,
        nombreCaracter = ca.nombre,
        ordenCaracter = ca.orden,
        estaActivoVinculo = ape.estaActivo,
        fechaVinculacionUtc = ape.fechaVinculacionUtc,
        fechaDesvinculacionUtc = ape.fechaDesvinculacionUtc,
        totalProgramasActivos = (SELECT COUNT(DISTINCT p2.programa)
                                 FROM AsignaturaPlanEstudio x
                                 INNER JOIN SemestrePlanEstudio sx ON sx.id = x.semestrePlanEstudio
                                 INNER JOIN PlanEstudio p2 ON p2.id = sx.planEstudio
                                 WHERE x.asignatura = a.id AND x.estaActivo = 1)
FROM    AsignaturaPlanEstudio ape
INNER JOIN uv_asignatura a ON a.id = ape.asignatura
INNER JOIN Componente co ON co.id = a.idComponente
INNER JOIN uv_semestre_plan_estudio sp ON sp.id = ape.semestrePlanEstudio
INNER JOIN uv_semestre s ON s.id = sp.idSemestre
INNER JOIN uv_plan_estudio pe ON pe.id = sp.idPlanEstudio
INNER JOIN uv_programa pr ON pr.id = pe.idPrograma
INNER JOIN CaracterAsignaturaPlan ca ON ca.id = ape.caracter
GO

-- ---- schema/views/uv_estudiante.sql

-- CULM-001 B2NM (DEC-020, R6): 1 fila por (estudiante, grupo, programa del grupo); ya no exige EstudiantePrograma.
-- tieneVinculoPrograma = 1 cuando el estudiante tiene EstudiantePrograma en ese programa.
-- H-24 (E2E 2026-11-30): "estudiante registrado" = todo estudiante vinculado a un programa, tenga o no grupos. La segunda rama agrega una fila
-- por cada EstudiantePrograma sin ninguna matricula en grupos de ese programa (grupo, asignatura y plan en NULL, tieneVinculoPrograma = 1); las filas
-- por grupo de la primera rama no cambian. Quien filtre por grupo (idGrupo = x) o cuente grupos (COUNT DISTINCT idGrupo) no ve la fila sin grupo.
CREATE OR ALTER     VIEW	[dbo].[uv_estudiante]
AS
SELECT		ei.id,
			ei.idUsuario,
			ei.numeroIdentificacion,
			ei.nombreCompleto,
			ei.estaActivoUsuario,

			idInstitucion = pr.idInstitucion,
			nombreInstitucion = pr.nombreInstitucion,

			idFacultad = pr.idFacultad,
			nombreFacultad = pr.nombreFacultad,
			idPrograma = pr.id,
			nombrePrograma = pr.nombrePrograma,

			idPlanEstudio = gp.idPlanEstudio,
			inpPlanEstudio = gp.inpPlanEstudio,
			idAsignatura = a.id,
			nombreAsignatura = a.nombre,
			idGrupo = g.id,
			nombreGrupo = g.nombre,

			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,

			estaActivoEstudiante = IIF(ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 1, 0),
			estaActivoTextoEstudiante = IIF(ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 'SI', 'NO'),
			tieneVinculoPrograma = CAST(IIF(EXISTS (SELECT 1 FROM EstudiantePrograma ep WHERE ep.estudiante = ei.id AND ep.programa = pr.id), 1, 0) AS BIT)

FROM		uv_estudiante_identidad ei
INNER JOIN	uv_estudiante_grupo eg
ON			ei.id = eg.idEstudiante
INNER JOIN	uv_grupo g
ON			eg.idGrupo = g.id
INNER JOIN	uv_asignatura a
ON			g.idAsignatura = a.id
INNER JOIN	uv_grupo_programa gp
ON			gp.idGrupo = g.id
INNER JOIN	uv_programa pr
ON			gp.idPrograma = pr.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'ES') p

UNION ALL

SELECT		ei.id,
			ei.idUsuario,
			ei.numeroIdentificacion,
			ei.nombreCompleto,
			ei.estaActivoUsuario,

			pr.idInstitucion,
			pr.nombreInstitucion,

			pr.idFacultad,
			pr.nombreFacultad,
			pr.id,
			pr.nombrePrograma,

			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS INT),
			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS NVARCHAR(50)),
			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS NVARCHAR(50)),

			p.id,
			p.codigo,
			p.nombre,

			IIF(ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 1, 0),
			IIF(ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 'SI', 'NO'),
			CAST(1 AS BIT)

FROM		EstudiantePrograma ep
INNER JOIN	uv_estudiante_identidad ei
ON			ei.id = ep.estudiante
INNER JOIN	uv_programa pr
ON			pr.id = ep.programa
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'ES') p
WHERE		NOT EXISTS (SELECT 1
						FROM	uv_estudiante_grupo eg
						INNER JOIN uv_grupo_programa gp
						ON		gp.idGrupo = eg.idGrupo
						WHERE	eg.idEstudiante = ei.id AND gp.idPrograma = pr.id)
GO

-- ---- schema/stored-procedures/usp_buscar_asignaturas_paginado.sql

-- ============================================================================
-- usp_buscar_asignaturas_paginado (HU143 busqueda transversal de asignaturas)
--
-- Catalogo de asignaturas con su programa, facultad, plan, semestre, area, componente y creditos. Es transversal a
-- los programas y planes del ambito del ejecutor: el ADMINISTRADOR busca en todas las facultades de su institucion y
-- el DECANO solo en su facultad (decision del dueno del producto, 2026-11-02). @busqueda compara contra el codigo y el
-- nombre de la asignatura; @idFacultad y @estaActiva acotan el resultado.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfiles ADMINISTRADOR o DECANO; programas de uv_auth_programa (fail-closed) restringidos a la institucion
-- que administra el ejecutor (uv_administrador) o a la facultad a su cargo (uv_decano).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_buscar_asignaturas_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idFacultad         UNIQUEIDENTIFIER = NULL,
    @estaActiva         BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'ADMINISTRADOR,DECANO',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados
        WITH programasAmbito AS (
            SELECT  p.id, p.nombrePrograma, p.idFacultad, p.nombreFacultad
            FROM    dbo.uv_auth_programa p
            WHERE   p.idInstitucion IN (SELECT a.idInstitucion FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuario)
               OR   p.idFacultad IN (SELECT d.idFacultad FROM dbo.uv_decano d WHERE d.idUsuario = @idUsuario)
        )
        -- CULM-001 B2NM (DEC-019): 1 fila por asignatura (catalogo); planes = vinculos activos en el ambito, totalPlanes = su conteo.
        SELECT
            idAsignatura          = a.id,
            codigo                = a.codigo,
            nombre                = a.nombre,
            credito               = a.credito,
            nombreArea            = a.nombreArea,
            nombreComponente      = a.nombreComponente,
            planes                = CAST((SELECT STRING_AGG(CONCAT(v.nombrePrograma, N' · Plan ', v.inpPlanEstudio, N' · S', v.numeroSemestre), N'; ')
                                          WITHIN GROUP (ORDER BY v.nombrePrograma, v.inpPlanEstudio)
                                          FROM dbo.uv_asignatura_plan_estudio v
                                          INNER JOIN programasAmbito pa ON pa.id = v.idPrograma
                                          WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1
                                            AND (@idFacultad IS NULL OR pa.idFacultad = @idFacultad)) AS NVARCHAR(1000)),
            totalPlanes           = (SELECT COUNT(*)
                                     FROM dbo.uv_asignatura_plan_estudio v
                                     INNER JOIN programasAmbito pa ON pa.id = v.idPrograma
                                     WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1
                                       AND (@idFacultad IS NULL OR pa.idFacultad = @idFacultad)),
            estaActivaAsignatura  = a.estaActivaAsignatura,
            totalRegistros        = COUNT(*) OVER()
        FROM dbo.uv_asignatura a
        WHERE
            EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                    INNER JOIN programasAmbito pa ON pa.id = v.idPrograma
                    WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1 AND (@idFacultad IS NULL OR pa.idFacultad = @idFacultad))
            AND (@estaActiva IS NULL OR a.estaActivaAsignatura = @estaActiva)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, a.codigo COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, a.nombre COLLATE Latin1_General_100_CI_AI) > 0
            )
        ORDER BY a.nombre ASC, a.codigo ASC, a.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_buscar_estudiantes_institucion_paginado.sql

-- ============================================================================
-- usp_buscar_estudiantes_institucion_paginado (HU157 buscador de estudiantes del administrador)
--
-- Una fila por estudiante de la institucion del administrador ejecutor con las facultades y programas en que esta
-- matriculado y su numero de grupos. Es la entrada a la ficha unificada (usp_consultar_historial_estudiante).
-- @busqueda compara contra nombre, documento y correo, sin distinguir mayusculas ni tildes (H-28, H-30); @idFacultad y @estaActivo acotan el resultado.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil ADMINISTRADOR; filas de uv_auth_estudiante (fail-closed) restringidas a la institucion que
-- administra (uv_administrador). El decano usa su propio directorio (/decano/estudiantes).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- P3 regresion 2026-11-22 (D1): facultades y programas salen solo de los EstudiantePrograma del estudiante (tieneVinculoPrograma = 1);
-- uv_estudiante expande cada grupo a TODOS los programas de su asignatura compartida y inflaba la lista. totalGrupos sigue contando sus grupos.
-- H-24 (E2E 2026-11-30): el universo es todo estudiante con EstudiantePrograma en la institucion, tenga o no grupos (uv_estudiante aporta una
-- fila sin grupo por cada programa donde el estudiante no tiene matriculas); un estudiante sin grupos aparece con totalGrupos = 0.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_buscar_estudiantes_institucion_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idFacultad         UNIQUEIDENTIFIER = NULL,
    @estaActivo         BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil ADMINISTRADOR y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'ADMINISTRADOR',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados
        WITH matriculas AS (
            SELECT  e.id, e.idUsuario, e.numeroIdentificacion, e.nombreCompleto, e.estaActivoUsuario,
                    e.idFacultad, e.nombreFacultad, e.nombrePrograma, e.idGrupo, e.tieneVinculoPrograma
            FROM    dbo.uv_auth_estudiante e
            WHERE   e.idInstitucion IN (SELECT a.idInstitucion FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuario)
        ),
        candidatos AS (
            SELECT  m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario,
                    totalGrupos = COUNT(DISTINCT m.idGrupo)
            FROM    matriculas m
            WHERE   (@idFacultad IS NULL OR EXISTS (SELECT 1 FROM matriculas mf WHERE mf.id = m.id AND mf.idFacultad = @idFacultad AND mf.tieneVinculoPrograma = 1))
            GROUP BY m.id, m.idUsuario, m.numeroIdentificacion, m.nombreCompleto, m.estaActivoUsuario
        )
        SELECT
            idEstudiante          = c.id,
            idUsuario             = c.idUsuario,
            numeroIdentificacion  = c.numeroIdentificacion,
            nombreCompleto        = c.nombreCompleto,
            correo                = u.correo,
            estaActivoUsuario     = c.estaActivoUsuario,
            facultades            = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombreFacultad), N', ') WITHIN GROUP (ORDER BY x.nombreFacultad)
                                     FROM (SELECT DISTINCT nombreFacultad FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            programas             = (SELECT STRING_AGG(CONVERT(NVARCHAR(MAX), x.nombrePrograma), N', ') WITHIN GROUP (ORDER BY x.nombrePrograma)
                                     FROM (SELECT DISTINCT nombrePrograma FROM matriculas WHERE id = c.id AND tieneVinculoPrograma = 1) x),
            totalGrupos           = c.totalGrupos,
            totalRegistros        = COUNT(*) OVER(),
            -- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
            primerNombre          = u.primerNombre,
            segundoNombre         = u.segundoNombre,
            primerApellido        = u.primerApellido,
            segundoApellido       = u.segundoApellido,
            -- Tipo de documento (codigo corto: CC, TI...), al final para no mover las columnas previas
            tipoIdentificacion    = u.TipoIdentificacion
        FROM candidatos c
        LEFT JOIN dbo.uv_usuario u ON u.id = c.idUsuario
        WHERE
            (@estaActivo IS NULL OR c.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, c.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), c.numeroIdentificacion)) > 0
                OR CHARINDEX(@busquedaFiltro, u.correo COLLATE Latin1_General_100_CI_AI) > 0
            )
        ORDER BY c.nombreCompleto ASC, c.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_alerta_temprana_programa.sql

-- ============================================================================
-- usp_consultar_alerta_temprana_programa (HU066, HU070). READ_QUERY_RESULTSET paginado. Solo lectura.
-- Una fila por persona: % = el mayor de sus matriculas activas, faltas = suma, clasificacion = la peor (D6).
-- ============================================================================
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
BEGIN
    SET NOCOUNT ON;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @msgP1 NVARCHAR(500);
    DECLARE @idPeriodo UNIQUEIDENTIFIER;
    DECLARE @filtro NVARCHAR(100) = NULLIF(TRIM(@filtroTexto), '');

    -- PASO 1: Resolver ambito del ejecutor (usp_resolver_programa_coordinador_interno)
    EXEC dbo.usp_resolver_programa_coordinador_interno @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion, @validarUmbrales = 1, @idPrograma = @idPrograma OUTPUT, @idProgramaSolicitado = @idPrograma;
    DECLARE @tamanoMaximo INT = TRY_CAST(NULLIF(TRIM(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO')), '') AS INT);
    -- PASO 2: Validacion de negocio (PAG_001)
    IF @numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1 OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
    BEGIN
        SET @msgP1 = CAST(@numeroPagina AS NVARCHAR(500));
        DECLARE @msgP2 NVARCHAR(500) = CAST(@tamanoPagina AS NVARCHAR(500));
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'PAG_001',
            @p_param1 = @msgP1,
            @p_param2 = @msgP2,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        THROW 51000, @mensajeTecnicoResultado, 1;
    END
    DECLARE @offset INT = (@numeroPagina - 1) * @tamanoPagina;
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
END;
GO

-- ---- schema/stored-procedures/usp_consultar_asignaturas_asociables_paginado.sql

-- =============================================================================
-- CULM-001 B2NM (DEC-019, R3): asignaturas activas de la institucion del plan sin vinculo activo en el. 1 fila por asignatura,
-- con planes = "Programa · Plan inp · S n" de sus vinculos activos. Plan inexistente -> PLA_002; plan ajeno -> SEC_002.
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asignaturas_asociables_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idPlanEstudio     UNIQUEIDENTIFIER,
    @numeroPagina      INT,
    @tamanoPagina      INT,
    @busqueda          NVARCHAR(100) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoRechazo NVARCHAR(10);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        SET @codigoRechazo = 'VAL_001';

    DECLARE @idPrograma UNIQUEIDENTIFIER, @idInstitucion UNIQUEIDENTIFIER;
    IF @codigoRechazo IS NULL AND @estadoResultado = 1
    BEGIN
        SELECT @idPrograma = pe.programa, @idInstitucion = f.institucion
        FROM dbo.PlanEstudio pe
        INNER JOIN dbo.Programa p ON p.id = pe.programa
        INNER JOIN dbo.Facultad f ON f.id = p.facultad
        WHERE pe.id = @idPlanEstudio;
        IF @idPrograma IS NULL
            SET @codigoRechazo = 'PLA_002';
        ELSE IF NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = @idPrograma)
            SET @codigoRechazo = 'SEC_002';
    END

    IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
    BEGIN
        IF @codigoRechazo IS NOT NULL
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = N'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        THROW 51000, @mensajeTecnicoResultado, 1;
    END

    DECLARE @patron NVARCHAR(220) = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

    SELECT
        idAsignatura     = a.id,
        codigo           = a.codigo,
        nombre           = a.nombre,
        credito          = a.credito,
        nombreArea       = a.nombreArea,
        nombreComponente = a.nombreComponente,
        planes           = CAST((SELECT STRING_AGG(CONCAT(v.nombrePrograma, N' · Plan ', v.inpPlanEstudio, N' · S', v.numeroSemestre), N'; ')
                                 WITHIN GROUP (ORDER BY v.nombrePrograma, v.inpPlanEstudio)
                                 FROM dbo.uv_asignatura_plan_estudio v
                                 WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1) AS NVARCHAR(1000)),
        totalRegistros   = COUNT(*) OVER()
    FROM dbo.uv_asignatura a
    WHERE a.estaActivaAsignatura = 1
      AND EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1 AND v.idInstitucion = @idInstitucion)
      AND NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v WHERE v.idAsignatura = a.id AND v.estaActivoVinculo = 1 AND v.idPlanEstudio = @idPlanEstudio)
      AND (@patron IS NULL OR UPPER(a.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\' OR UPPER(a.codigo) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
    ORDER BY a.nombre ASC, a.codigo ASC, a.id ASC
    OFFSET @offset ROWS FETCH NEXT @tamano ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_asignaturas_coordinador_paginado.sql

-- =============================================================================
-- CULM-001 B2NM (DEC-019): asignaturas de los programas del coordinador (reemplaza AsignaturaJpaRepository.HQL_POR_PROGRAMA).
-- CIERRE-W2A (punto 2): @codigoCaracter opcional (codigo del catalogo CaracterAsignaturaPlan, p. ej. OBL/OPT) filtra en la base.
-- 1 fila por (asignatura, plan de sus programas). @idPrograma ajeno -> COO_003 (403); sin @idPrograma incluye todos sus programas (S4).
-- =============================================================================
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
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoRechazo NVARCHAR(10);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        SET @codigoRechazo = 'VAL_001';

    IF @codigoRechazo IS NULL AND @estadoResultado = 1 AND @idPrograma IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = @idPrograma)
        SET @codigoRechazo = 'COO_003';

    IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
    BEGIN
        IF @codigoRechazo IS NOT NULL
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = N'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        THROW 51000, @mensajeTecnicoResultado, 1;
    END

    DECLARE @patron NVARCHAR(220) = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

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
        compartida            = CAST(IIF(v.totalProgramasActivos > 1, 1, 0) AS BIT),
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
END;
GO

-- ---- schema/stored-procedures/usp_consultar_asignaturas_plan_paginado.sql

-- =============================================================================
-- CULM-001 B2NM (DEC-019): malla de un plan (coordinador y decano). 1 fila por vinculo activo de la tabla puente.
-- Plan inexistente o fuera del ambito (coordinador: sus programas; decano: su facultad) -> PLA_002 (404).
-- compartida = 1 si la asignatura tiene vinculos activos en mas de un programa. Paginado con COUNT(*) OVER().
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asignaturas_plan_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idPlanEstudio     UNIQUEIDENTIFIER,
    @numeroPagina      INT,
    @tamanoPagina      INT,
    @numeroSemestre    INT = NULL,
    @codigoCaracter    NVARCHAR(3) = NULL,
    @busqueda          NVARCHAR(100) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoRechazo NVARCHAR(10);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        SET @codigoRechazo = 'VAL_001';

    IF @codigoRechazo IS NULL AND @estadoResultado = 1
       AND NOT EXISTS (SELECT 1 FROM dbo.PlanEstudio pe
                       WHERE pe.id = @idPlanEstudio
                         AND (pe.programa IN (SELECT idPrograma FROM dbo.ufn_programas_ambito_ejecutor(@idUsuarioEjecutor))))
        SET @codigoRechazo = 'PLA_002';

    IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
    BEGIN
        IF @codigoRechazo IS NOT NULL
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = N'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        THROW 51000, @mensajeTecnicoResultado, 1;
    END

    DECLARE @patron NVARCHAR(220) = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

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
        compartida            = CAST(IIF(v.totalProgramasActivos > 1, 1, 0) AS BIT),
        horasSemanales        = v.horasSemanales,   -- SES-GEN-01: NULL = sin cargar
        totalRegistros        = COUNT(*) OVER()
    FROM dbo.uv_asignatura_plan_estudio v
    WHERE v.idPlanEstudio = @idPlanEstudio
      AND v.estaActivoVinculo = 1
      AND (@numeroSemestre IS NULL OR v.numeroSemestre = @numeroSemestre)
      AND (NULLIF(TRIM(@codigoCaracter), N'') IS NULL OR v.codigoCaracter = TRIM(@codigoCaracter))
      AND (@patron IS NULL OR UPPER(v.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\' OR UPPER(v.codigoAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
    ORDER BY v.numeroSemestre ASC, v.nombreAsignatura ASC, v.codigoAsignatura ASC, v.idAsignatura ASC
    OFFSET @offset ROWS FETCH NEXT @tamano ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_candidatos_docente_programa.sql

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
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_candidatos_docente_programa]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPrograma         UNIQUEIDENTIFIER,
    @busqueda           NVARCHAR(50)
)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @maximo INT = dbo.ufn_obtener_parametro_int(NULL, 'DOCENTE', 'MAX_CANDIDATOS_BUSQUEDA');
    DECLARE @minimoCaracteres INT = dbo.ufn_obtener_parametro_int(NULL, 'DOCENTE', 'BUSQUEDA_MIN_CARACTERES');
    DECLARE @texto NVARCHAR(50) = NULLIF(TRIM(@busqueda), '');
    DECLARE @textoEscapado NVARCHAR(110) = REPLACE(REPLACE(REPLACE(@texto, '\', '\\'), '%', '\%'), '_', '\_');
    DECLARE @soloDigitos BIT = IIF(@texto IS NOT NULL AND @texto NOT LIKE '%[^0-9]%', 1, 0);
    DECLARE @patron NVARCHAR(120) = IIF(@texto IS NULL, NULL, IIF(@soloDigitos = 1, CONCAT(@textoEscapado, '%'), CONCAT('%', @textoEscapado, '%')));
    DECLARE @idInstitucion UNIQUEIDENTIFIER;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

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
            @codigoPerfilRequerido = 'COORDINADOR',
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

    -- PASO 6: Consulta y retorno de resultados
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
          AND NOT EXISTS (SELECT 1 FROM dbo.DocentePrograma x WHERE x.docente = d.idDocente AND x.programa = @idProgramaDefecto)
          AND (
                (@soloDigitos = 1 AND CAST(d.numeroIdentificacion AS NVARCHAR(12)) LIKE @patron ESCAPE '\')
                OR (@soloDigitos = 0 AND d.nombreCompleto COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE '\')
              )
    ) c
    ORDER BY c.nombreCompleto ASC, c.idDocente ASC;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_coordinadores_facultad_paginado.sql

-- ============================================================================
-- usp_consultar_coordinadores_facultad_paginado (CIERRE-W1B, punto 3: coordinadores del decano con filtros y
-- paginacion en servidor)
--
-- Directorio de los coordinadores de la facultad del decano ejecutor: UNA fila por coordinador, con su primer programa
-- (por nombre) si tiene alguno en la facultad, o sin programa si aun no lo tiene (HU121/HU122 D2). Cada fila trae los
-- nombres separados, el correo, el estado del usuario/rol y, del programa, los docentes con vinculacion activa y los
-- grupos habilitados (certificacion F3).
-- @busqueda compara contra nombre, documento, correo y programa (subcadena, sin comodines); @estaActivo filtra por el
-- estado efectivo del coordinador; @sinPrograma = 1 deja solo los que no tienen programa y 0 solo los que si.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas de los comandos.
-- Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil DECANO; solo coordinadores cuya facultad es la que tiene a su cargo. Un decano sin facultad no ve filas.
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_coordinadores_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @estaActivo         BIT              = NULL,
    @sinPrograma        BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil DECANO y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'DECANO',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados (el ambito es la facultad del decano ejecutor)
        WITH coordinadores AS (
            SELECT  c.id, c.idUsuario, c.numeroIdentificacion, c.nombreCompleto, c.idPrograma, c.nombrePrograma,
                    c.estaActivoCoordinador, c.primerNombre, c.segundoNombre, c.primerApellido, c.segundoApellido,
                    c.correo, c.estaActivoRolCoordinador, c.nombreFacultad,
                    orden = ROW_NUMBER() OVER (PARTITION BY c.id ORDER BY c.nombrePrograma ASC, c.idPrograma ASC)
            FROM    dbo.uv_coordinador c
            WHERE   c.idFacultad IN (SELECT d.idFacultad FROM dbo.uv_decano d WHERE d.idUsuario = @idUsuario AND d.idFacultad IS NOT NULL)
        )
        SELECT
            c.id,
            c.idUsuario,
            c.numeroIdentificacion,
            c.nombreCompleto,
            c.idPrograma,
            c.nombrePrograma,
            c.estaActivoCoordinador,
            c.primerNombre,
            c.segundoNombre,
            c.primerApellido,
            c.segundoApellido,
            c.correo,
            c.estaActivoRolCoordinador,
            c.nombreFacultad,
            totalDocentes = (SELECT COUNT(DISTINCT dp.idDocente) FROM dbo.uv_docente_programa dp
                              WHERE dp.idPrograma = c.idPrograma AND dp.estaActivoDocentePrograma = 1),
            totalGrupos = (SELECT COUNT(*) FROM dbo.uv_grupo_programa gp
                            WHERE gp.idPrograma = c.idPrograma AND gp.grupoEstaHablitado = 1),
            totalRegistros = COUNT(*) OVER()
        FROM coordinadores c
        WHERE c.orden = 1
            AND (@estaActivo IS NULL OR c.estaActivoCoordinador = @estaActivo)
            AND (@sinPrograma IS NULL OR (@sinPrograma = 1 AND c.idPrograma IS NULL) OR (@sinPrograma = 0 AND c.idPrograma IS NOT NULL))
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, c.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), c.numeroIdentificacion)) > 0
                OR CHARINDEX(@busquedaFiltro, ISNULL(c.correo, N'') COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, ISNULL(c.nombrePrograma, N'') COLLATE Latin1_General_100_CI_AI) > 0
            )
        ORDER BY c.nombreCompleto ASC, c.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_directorio_estudiantes_paginado.sql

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
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_directorio_estudiantes_paginado]
(
    @idUsuarioEjecutor    UNIQUEIDENTIFIER,
    @idCorrelacion        UNIQUEIDENTIFIER,
    @idEstudiante         UNIQUEIDENTIFIER = NULL,
    @idTipoIdentificacion UNIQUEIDENTIFIER = NULL,
    @numeroIdentificacion INT              = NULL,
    @nombre               NVARCHAR(100)    = NULL,
    @correo               NVARCHAR(100)    = NULL,
    @idInstitucion        UNIQUEIDENTIFIER = NULL,
    @idFacultad           UNIQUEIDENTIFIER = NULL,
    @idPrograma           UNIQUEIDENTIFIER = NULL,
    @idGrupo              UNIQUEIDENTIFIER = NULL,
    @activo               BIT              = NULL,
    @numeroPagina         INT              = 1,
    @tamanoPagina         INT              = 20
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
    DECLARE @filtroAcademico BIT = IIF(@idInstitucion IS NULL AND @idFacultad IS NULL AND @idPrograma IS NULL AND @idGrupo IS NULL, 0, 1);
    DECLARE @ejecutorActivo BIT = 0;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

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
       AND NOT EXISTS (SELECT 1 FROM dbo.Administrador ad WHERE ad.usuario = @idUsuarioEjecutor)
       AND NOT EXISTS (SELECT 1 FROM dbo.Docente dd WHERE dd.usuario = @idUsuarioEjecutor)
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

    SET @ejecutorActivo = IIF(EXISTS (SELECT 1 FROM dbo.Usuario u WHERE u.id = @idUsuarioEjecutor AND u.estado = 1), 1, 0);

    -- PASO 3: modo listado
    IF @idEstudiante IS NULL
    BEGIN
        ;WITH ambito AS (
            -- ADMINISTRADOR: matriculas en grupos de su institucion
            SELECT eg.estudiante AS idEstudiante
            FROM dbo.Administrador ad
            INNER JOIN dbo.Facultad f ON f.institucion = ad.institucion
            INNER JOIN dbo.Programa p ON p.facultad = f.id
            INNER JOIN dbo.PlanEstudio pe ON pe.programa = p.id
            INNER JOIN dbo.SemestrePlanEstudio spe ON spe.planEstudio = pe.id
            INNER JOIN dbo.AsignaturaPlanEstudio ape ON ape.semestrePlanEstudio = spe.id AND ape.estaActivo = 1 INNER JOIN dbo.Asignatura a ON a.id = ape.asignatura
            INNER JOIN dbo.Grupo g ON g.asignatura = a.id
            INNER JOIN dbo.EstudianteGrupo eg ON eg.grupo = g.id
            WHERE ad.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
            UNION
            -- ADMINISTRADOR: inscripciones en programas de su institucion
            SELECT ep.estudiante
            FROM dbo.Administrador ad
            INNER JOIN dbo.Facultad f ON f.institucion = ad.institucion
            INNER JOIN dbo.Programa p ON p.facultad = f.id
            INNER JOIN dbo.EstudiantePrograma ep ON ep.programa = p.id
            WHERE ad.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
            UNION
            -- COORDINADOR activo: inscripciones en sus programas
            SELECT ep.estudiante
            FROM dbo.Coordinador c
            INNER JOIN dbo.Programa p ON p.coordinador = c.id
            INNER JOIN dbo.EstudiantePrograma ep ON ep.programa = p.id
            WHERE c.usuario = @idUsuarioEjecutor AND c.estado = 1 AND @ejecutorActivo = 1
            UNION
            -- DOCENTE: matriculas (cualquier estado) en sus grupos
            SELECT eg.estudiante
            FROM dbo.Docente d
            INNER JOIN dbo.Grupo g ON g.docente = d.id
            INNER JOIN dbo.EstudianteGrupo eg ON eg.grupo = g.id
            WHERE d.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1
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
            SELECT TOP (1) idPrograma = p.id, nombrePrograma = p.nombre, semestreActual = CAST(ep.semestreActual AS INT)
            FROM dbo.EstudiantePrograma ep
            INNER JOIN dbo.Programa p ON p.id = ep.programa
            WHERE ep.estudiante = e.id
              AND (@idPrograma IS NULL OR ep.programa = @idPrograma)
              AND (EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutor) cp WHERE cp.idPrograma = p.id)
                   OR EXISTS (SELECT 1 FROM dbo.Administrador ad INNER JOIN dbo.Facultad f ON f.institucion = ad.institucion
                              WHERE ad.usuario = @idUsuarioEjecutor AND f.id = p.facultad))
            ORDER BY p.nombre ASC, p.id ASC
        ) pr
        WHERE e.id IN (SELECT amb.idEstudiante FROM ambito amb)
          AND (@idTipoIdentificacion IS NULL OR u.idTipoIdentificacion = @idTipoIdentificacion)
          AND (@numeroIdentificacion IS NULL OR u.numeroIdentificacion = @numeroIdentificacion)
          AND (@patronNombre IS NULL OR UPPER(u.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patronNombre ESCAPE N'\')
          AND (@patronCorreo IS NULL OR LOWER(u.correo) LIKE @patronCorreo ESCAPE N'\')
          AND (@activo IS NULL OR u.estaActivoUsuario = @activo)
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
    -- PASO 4: modo detalle (contextos limitados al ambito del ejecutor)
    BEGIN
        ;WITH ambito AS (
            SELECT eg.estudiante AS idEstudiante
            FROM dbo.Administrador ad
            INNER JOIN dbo.Facultad f ON f.institucion = ad.institucion
            INNER JOIN dbo.Programa p ON p.facultad = f.id
            INNER JOIN dbo.PlanEstudio pe ON pe.programa = p.id
            INNER JOIN dbo.SemestrePlanEstudio spe ON spe.planEstudio = pe.id
            INNER JOIN dbo.AsignaturaPlanEstudio ape ON ape.semestrePlanEstudio = spe.id AND ape.estaActivo = 1 INNER JOIN dbo.Asignatura a ON a.id = ape.asignatura
            INNER JOIN dbo.Grupo g ON g.asignatura = a.id
            INNER JOIN dbo.EstudianteGrupo eg ON eg.grupo = g.id
            WHERE ad.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.estudiante = @idEstudiante
            UNION
            SELECT ep.estudiante
            FROM dbo.Administrador ad
            INNER JOIN dbo.Facultad f ON f.institucion = ad.institucion
            INNER JOIN dbo.Programa p ON p.facultad = f.id
            INNER JOIN dbo.EstudiantePrograma ep ON ep.programa = p.id
            WHERE ad.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND ep.estudiante = @idEstudiante
            UNION
            SELECT ep.estudiante
            FROM dbo.Coordinador c
            INNER JOIN dbo.Programa p ON p.coordinador = c.id
            INNER JOIN dbo.EstudiantePrograma ep ON ep.programa = p.id
            WHERE c.usuario = @idUsuarioEjecutor AND c.estado = 1 AND @ejecutorActivo = 1 AND ep.estudiante = @idEstudiante
            UNION
            SELECT eg.estudiante
            FROM dbo.Docente d
            INNER JOIN dbo.Grupo g ON g.docente = d.id
            INNER JOIN dbo.EstudianteGrupo eg ON eg.grupo = g.id
            WHERE d.usuario = @idUsuarioEjecutor AND @ejecutorActivo = 1 AND eg.estudiante = @idEstudiante
        ),
        contexto AS (
            SELECT DISTINCT
                x.idInstitucion, x.nombreInstitucion, x.idFacultad, x.nombreFacultad, x.idPrograma, x.nombrePrograma,
                x.idPlanEstudio, inpPlanEstudio = CAST(x.inpPlanEstudio AS NVARCHAR(20)), x.idAsignatura, x.nombreAsignatura,
                x.idGrupo, x.nombreGrupo
            FROM dbo.uv_estudiante x
            WHERE x.id = @idEstudiante
              AND @ejecutorActivo = 1
              AND (EXISTS (SELECT 1 FROM dbo.Administrador ad WHERE ad.usuario = @idUsuarioEjecutor AND ad.institucion = x.idInstitucion)
                   OR EXISTS (SELECT 1 FROM dbo.Coordinador c INNER JOIN dbo.Programa p ON p.coordinador = c.id
                              WHERE c.usuario = @idUsuarioEjecutor AND c.estado = 1 AND p.id = x.idPrograma AND x.tieneVinculoPrograma = 1)
                   OR EXISTS (SELECT 1 FROM dbo.Docente d INNER JOIN dbo.Grupo g ON g.docente = d.id
                              WHERE d.usuario = @idUsuarioEjecutor AND g.id = x.idGrupo))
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
END;
GO

-- ---- schema/stored-procedures/usp_consultar_docentes_facultad_paginado.sql

-- ============================================================================
-- usp_consultar_docentes_facultad_paginado (HU128 filtro de profesores por programa asignado; HU136 directorio de
-- profesores de la institucion para el administrador, decision de John 2026-11-05)
--
-- Directorio de los docentes de la facultad del decano ejecutor: una fila por docente con los programas en que
-- tiene un vinculo activo (DocentePrograma.estado = 1) y su numero de grupos en ellos. @idPrograma deja solo los
-- docentes con vinculo activo en ese programa (los programas listados siguen siendo todos los de la facultad).
-- @busqueda compara contra nombre y documento; @estaActivo filtra por el estado del usuario.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil DECANO (la facultad a su cargo) o ADMINISTRADOR (las facultades de su institucion); filas de
-- uv_auth_docente_programa (fail-closed). @idFacultad (HU136) acota a una facultad dentro de ese ambito.
-- HU136 (ajuste aprobado por John 2026-11-05): para el ADMINISTRADOR, @estadoVinculo = ACTIVO (por defecto, como
-- HU128), SIN_VINCULO (docentes de la institucion que tuvieron vinculo y hoy no tienen ninguno activo, p. ej.
-- retirados de todos sus programas) o TODOS. Un docente que nunca tuvo vinculo no se puede atribuir a una
-- institucion y no aparece (fail-closed). El DECANO siempre ve solo vinculos activos. Programas, grupos y los
-- filtros de facultad y programa cuentan solo vinculos activos; la ultima columna es tieneVinculoActivo.
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_docentes_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @busqueda           NVARCHAR(100)    = NULL,
    @estaActivo         BIT              = NULL,
    @idFacultad         UNIQUEIDENTIFIER = NULL,
    @estadoVinculo      VARCHAR(20)      = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @modoVinculo             VARCHAR(20);
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil DECANO o ADMINISTRADOR y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'DECANO,ADMINISTRADOR',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- El modo de vinculo solo aplica al ADMINISTRADOR; el DECANO conserva el comportamiento de HU128.
        SET @modoVinculo = IIF(EXISTS (SELECT 1 FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuario)
                                   AND UPPER(TRIM(@estadoVinculo)) IN ('SIN_VINCULO', 'TODOS'),
                               UPPER(TRIM(@estadoVinculo)), 'ACTIVO');

        -- PASO 2: Consulta y retorno de resultados
        WITH vinculos AS (
            SELECT  dp.idDocente, dp.idUsuario, dp.numeroIdentificacion, dp.nombreCompleto, dp.correo,
                    dp.primerNombre, dp.segundoNombre, dp.primerApellido, dp.segundoApellido,
                    dp.idTipoIdentificacion, dp.codigoTipoIdentificacion,
                    dp.estaActivoUsuario, dp.idPrograma, dp.nombrePrograma, dp.idFacultad, dp.totalGruposPrograma,
                    dp.estaActivoVinculacion
            FROM    dbo.uv_auth_docente_programa dp
            WHERE   (dp.estaActivoVinculacion = 1 OR @modoVinculo <> 'ACTIVO')
               AND  (dp.idFacultad IN (SELECT d.idFacultad FROM dbo.uv_decano d WHERE d.idUsuario = @idUsuario)
                     OR EXISTS (SELECT 1 FROM dbo.uv_administrador a
                                WHERE a.idUsuario = @idUsuario AND a.idInstitucion = dp.idInstitucion))
        ),
        activos AS (
            SELECT * FROM vinculos WHERE estaActivoVinculacion = 1
        ),
        docentes AS (
            SELECT  v.idDocente, v.idUsuario, v.numeroIdentificacion, v.nombreCompleto, v.correo, v.estaActivoUsuario,
                    v.primerNombre, v.segundoNombre, v.primerApellido, v.segundoApellido,
                    v.idTipoIdentificacion, v.codigoTipoIdentificacion,
                    totalProgramas = COUNT(DISTINCT IIF(v.estaActivoVinculacion = 1, v.idPrograma, NULL)),
                    totalGrupos = SUM(IIF(v.estaActivoVinculacion = 1, v.totalGruposPrograma, 0)),
                    programas = STRING_AGG(IIF(v.estaActivoVinculacion = 1, CONVERT(NVARCHAR(MAX), v.nombrePrograma), NULL), N', ')
                                WITHIN GROUP (ORDER BY v.nombrePrograma),
                    tieneVinculoActivo = CAST(MAX(IIF(v.estaActivoVinculacion = 1, 1, 0)) AS BIT)
            FROM    vinculos v
            GROUP BY v.idDocente, v.idUsuario, v.numeroIdentificacion, v.nombreCompleto, v.correo, v.estaActivoUsuario,
                     v.primerNombre, v.segundoNombre, v.primerApellido, v.segundoApellido,
                     v.idTipoIdentificacion, v.codigoTipoIdentificacion
        )
        SELECT
            d.idDocente,
            d.idUsuario,
            d.numeroIdentificacion,
            d.nombreCompleto,
            d.correo,
            d.estaActivoUsuario,
            d.programas,
            d.totalProgramas,
            d.totalGrupos,
            totalRegistros = COUNT(*) OVER(),
            d.tieneVinculoActivo,
            -- CIERRE-W1B (punto 4): nombres separados y tipo de documento, al final para no mover las columnas previas
            d.primerNombre,
            d.segundoNombre,
            d.primerApellido,
            d.segundoApellido,
            d.idTipoIdentificacion,
            d.codigoTipoIdentificacion
        FROM docentes d
        WHERE
            (@modoVinculo = 'TODOS' OR d.tieneVinculoActivo = IIF(@modoVinculo = 'ACTIVO', 1, 0))
            AND (@idPrograma IS NULL OR EXISTS (SELECT 1 FROM activos v WHERE v.idDocente = d.idDocente AND v.idPrograma = @idPrograma))
            AND (@idFacultad IS NULL OR EXISTS (SELECT 1 FROM activos v WHERE v.idDocente = d.idDocente AND v.idFacultad = @idFacultad))
            AND (@estaActivo IS NULL OR d.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, d.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), d.numeroIdentificacion)) > 0
            )
        ORDER BY d.nombreCompleto ASC, d.idDocente ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_docentes_programa.sql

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
BEGIN
    SET NOCOUNT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idProgramaDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPrograma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 10, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;

    DECLARE @texto NVARCHAR(50) = NULLIF(TRIM(@busqueda), '');
    DECLARE @textoEscapado NVARCHAR(110) = REPLACE(REPLACE(REPLACE(@texto, '\', '\\'), '%', '\%'), '_', '\_');
    DECLARE @soloDigitos BIT = IIF(@texto IS NOT NULL AND @texto NOT LIKE '%[^0-9]%', 1, 0);
    DECLARE @patron NVARCHAR(120) = IIF(@texto IS NULL, NULL, IIF(@soloDigitos = 1, CONCAT(@textoEscapado, '%'), CONCAT('%', @textoEscapado, '%')));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');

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
                @codigoPerfilRequerido = 'COORDINADOR',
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
                OR (@soloDigitos = 1 AND CAST(d.numeroIdentificacion AS NVARCHAR(12)) LIKE @patron ESCAPE '\')
                OR (@soloDigitos = 0 AND d.nombreCompleto COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE '\')
              )
        ORDER BY d.nombreCompleto ASC, d.idDocente ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamano ROWS ONLY;

        -- PASO 7: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_estudiantes_facultad_paginado.sql

-- ============================================================================
-- usp_consultar_estudiantes_facultad_paginado (HU104 directorio, HU105 busqueda)
--
-- Directorio consolidado de los estudiantes de la facultad del decano ejecutor: una fila por estudiante con
-- los programas en que esta matriculado y su numero de grupos. @busqueda compara contra nombre y documento.
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de paginacion se propagan con THROW (DBCODE=PAG_001).
-- Ambito: filas de uv_auth_estudiante (fail-closed sin contexto) restringidas a las facultades cuyo decano es
-- el ejecutor; cualquier otro usuario recibe 0 filas.
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- MEJORAS-SERGIO-2026-11-18: codigoTipoIdentificacion (sigla del tipo de documento) al final del resultset (cambio aditivo).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_estudiantes_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @estaActivo         BIT              = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @busquedaFiltro       NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @offset               INT;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');

    BEGIN TRY
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        WITH matriculas AS (
            SELECT  e.id, e.idUsuario, e.numeroIdentificacion, e.nombreCompleto, e.estaActivoUsuario,
                    e.idPrograma, e.nombrePrograma, e.idGrupo
            FROM    dbo.uv_auth_estudiante e
            WHERE   e.idFacultad IN (
                        SELECT f.id FROM dbo.Facultad f INNER JOIN dbo.Decano d ON d.id = f.decano
                        WHERE d.usuario = @idUsuarioDefecto
                    )
               AND  (@idPrograma IS NULL OR e.idPrograma = @idPrograma)
        ),
        estudiantes AS (
            SELECT  id, idUsuario, numeroIdentificacion, nombreCompleto, estaActivoUsuario,
                    COUNT(DISTINCT idGrupo) AS totalGrupos
            FROM    matriculas
            GROUP BY id, idUsuario, numeroIdentificacion, nombreCompleto, estaActivoUsuario
        ),
        programas AS (
            SELECT  id, STRING_AGG(CONVERT(NVARCHAR(MAX), nombrePrograma), N', ') WITHIN GROUP (ORDER BY nombrePrograma) AS programas
            FROM    (SELECT DISTINCT id, nombrePrograma FROM matriculas) mp
            GROUP BY id
        )
        SELECT
            es.id                   AS idEstudiante,
            es.idUsuario,
            es.numeroIdentificacion,
            es.nombreCompleto,
            u.correo,
            es.estaActivoUsuario,
            pr.programas,
            es.totalGrupos,
            COUNT(*) OVER()         AS totalRegistros,
            u.TipoIdentificacion    AS codigoTipoIdentificacion
        FROM estudiantes es
        INNER JOIN programas pr ON pr.id = es.id
        LEFT JOIN dbo.uv_usuario u ON u.id = es.idUsuario
        WHERE
            (@estaActivo IS NULL OR es.estaActivoUsuario = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, es.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), es.numeroIdentificacion)) > 0
            )
        ORDER BY es.nombreCompleto ASC, es.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_estudiantes_grupo_ambito_paginado.sql

-- ============================================================================
-- usp_consultar_estudiantes_grupo_ambito_paginado (CULM-001 A.2-2; F-COO-003; CONTRACT §8.2.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET + totalRegistros (THROW ante ejecutor nulo o fuera de
-- ambito). Estudiantes del grupo de GET /api/v1/grupos/{grupoId}/estudiantes (WORM #3: columnas de EstudianteGrupoDTO),
-- en TODOS los estados (DR-007), orden nombreCompleto, id.
-- Ambito validado ANTES de leer filas (ejecutor activo):
--   * DOCENTE titular del grupo (Grupo.docente) y ADMINISTRADOR de la institucion del grupo: todos los estudiantes.
--   * COORDINADOR activo del programa del grupo (asignatura -> semestre -> plan -> programa): solo los estudiantes con
--     EstudiantePrograma en alguno de sus programas (DEC-031 §4; B2 completa la relacion N:M).
--   * Grupo inexistente o fuera de ambito: THROW 51000 con el mensaje tecnico de SEC_002 (DBCODE=SEC_002 -> 403).
-- @tamanoPagina NULL = todas las filas (A2-C3: el contrato WORM fija listas completas); con valor, 1..100. Solo lectura.
-- CIERRE-W1A (docs/work-items/CIERRE-W1A-docente-reclamos-padron/CONTRACT.md): @busqueda opcional AL FINAL (el resultset NO cambia): subcadena
-- (CHARINDEX, sin distinguir mayusculas ni tildes: H-28) en el nombre completo o el documento, aplicada ANTES de paginar; totalRegistros cuenta con el filtro.
-- NULL o vacio = sin filtro (comportamiento anterior). El ambito se valida antes de leer filas, igual que sin busqueda.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_estudiantes_grupo_ambito_paginado]
(
    @idGrupo           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = NULL,
    @busqueda          NVARCHAR(100) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL, 2147483647, IIF(@tamanoPagina < 1, 1, IIF(@tamanoPagina > 100, 100, @tamanoPagina)));
    DECLARE @offset INT = IIF(@tamanoPagina IS NULL, 0, (@pagina - 1) * @tamano);
    DECLARE @busquedaFiltro NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @ejecutorActivo BIT = 0;
    DECLARE @verTodos BIT = 0;
    DECLARE @esCoordinador BIT = 0;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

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
        SET @ejecutorActivo = IIF(EXISTS (SELECT 1 FROM dbo.Usuario u WHERE u.id = @idUsuarioEjecutor AND u.estado = 1), 1, 0);

        SET @verTodos = IIF(@ejecutorActivo = 1 AND (
                EXISTS (SELECT 1 FROM dbo.Grupo g INNER JOIN dbo.Docente d ON d.id = g.docente
                        WHERE g.id = @idGrupo AND d.usuario = @idUsuarioEjecutor)
             OR EXISTS (SELECT 1 FROM dbo.Grupo g
                        INNER JOIN dbo.uv_grupo_programa gpx ON gpx.idGrupo = g.id   -- CULM-001 B2NM: vigencia S1
                        INNER JOIN dbo.Programa p ON p.id = gpx.idPrograma
                        INNER JOIN dbo.Facultad f ON f.id = p.facultad
                        INNER JOIN dbo.Administrador ad ON ad.institucion = f.institucion
                        WHERE g.id = @idGrupo AND ad.usuario = @idUsuarioEjecutor)), 1, 0);

        SET @esCoordinador = IIF(@ejecutorActivo = 1 AND EXISTS (
                -- CULM-001 B2NM (DEC-020): coordinador de algun programa del grupo, o decano de su facultad.
                SELECT 1 FROM dbo.Grupo g
                INNER JOIN dbo.uv_grupo_programa gpa ON gpa.idGrupo = g.id
                INNER JOIN dbo.Programa p ON p.id = gpa.idPrograma
                LEFT JOIN dbo.Coordinador c ON c.id = p.coordinador AND c.usuario = @idUsuarioEjecutor AND c.estado = 1
                LEFT JOIN dbo.Facultad fa ON fa.id = p.facultad
                LEFT JOIN dbo.Decano dc ON dc.id = fa.decano AND dc.usuario = @idUsuarioEjecutor
                WHERE g.id = @idGrupo AND (c.id IS NOT NULL OR dc.id IS NOT NULL)), 1, 0);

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

    -- PASO 4: estudiantes del grupo en todos los estados (el coordinador, solo los de sus programas)
    SELECT
        id             = eg.id,
        idEstudiante   = eg.idEstudiante,
        documento      = CAST(ei.numeroIdentificacion AS NVARCHAR(20)),
        nombreCompleto = CAST(ei.nombreCompleto AS NVARCHAR(400)),
        correo         = u.correo,
        codigoEstado   = eg.codigoEstadoEstudiante,
        nombreEstado   = eg.nombreEstadoEstudiante,
        totalRegistros = COUNT(*) OVER()
    FROM dbo.uv_estudiante_grupo eg
    INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
    INNER JOIN dbo.uv_usuario u ON u.id = ei.idUsuario
    WHERE eg.idGrupo = @idGrupo
      AND (@busquedaFiltro IS NULL
           OR CHARINDEX(@busquedaFiltro, ei.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
           OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), ei.numeroIdentificacion)) > 0)
      AND (@verTodos = 1
           OR eg.id IN (SELECT v.idEstudianteGrupo FROM dbo.ufn_estudiantes_grupo_visibles(@idGrupo, @idUsuarioEjecutor) v))   -- CULM-001 B2NM R6
    ORDER BY ei.nombreCompleto ASC, eg.id ASC
    OFFSET @offset ROWS
    FETCH NEXT @tamano ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_grupos_facultad_paginado.sql

-- =============================================================================
-- CULM-001 B2NM (DEC-019, F-DEC-002): grupos de la facultad del decano (reemplaza GrupoJpaRepository.HQL_GRUPOS_POR_FACULTAD).
-- Ambito por EXISTS sobre uv_grupo_programa: 1 fila por grupo con programas = nombres de los programas del grupo en su facultad.
-- @idPrograma fuera de su facultad -> KPI_003 (403). Solo DECANO con facultad; si no, KPI_003.
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_grupos_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @idPrograma         UNIQUEIDENTIFIER = NULL,
    @busqueda           NVARCHAR(100) = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 20, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @codigoRechazo NVARCHAR(10);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        SET @codigoRechazo = 'VAL_001';

    DECLARE @idFacultad UNIQUEIDENTIFIER;
    IF @codigoRechazo IS NULL AND @estadoResultado = 1
    BEGIN
        SELECT TOP 1 @idFacultad = f.id FROM dbo.Facultad f INNER JOIN dbo.Decano d ON d.id = f.decano WHERE d.usuario = @idUsuarioEjecutor ORDER BY f.id;
        IF @idFacultad IS NULL
            SET @codigoRechazo = 'KPI_003';
        ELSE IF @idPrograma IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.Programa p WHERE p.id = @idPrograma AND p.facultad = @idFacultad)
            SET @codigoRechazo = 'KPI_003';
    END

    IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
    BEGIN
        IF @codigoRechazo IS NOT NULL
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo, @p_param1 = N'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        THROW 51000, @mensajeTecnicoResultado, 1;
    END

    DECLARE @patron NVARCHAR(220) = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
        CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

    SELECT
        idGrupo                  = g.id,
        codigo                   = g.codigo,
        nombre                   = g.nombre,
        idPeriodoAcademico       = g.idPeriodoAcademico,
        idAsignatura             = g.idAsignatura,
        nombreAsignatura         = g.nombreAsignatura,
        idDocente                = g.idDocente,
        capacidadMaximaPermitida = g.capacidadMaximaPermitida,
        estudiantesActivos       = g.estudiantesActivos,
        cuposDisponibles         = g.cuposDisponibles,
        grupoEstaHablitado       = g.grupoEstaHablitado,
        programas                = CAST((SELECT STRING_AGG(p.nombrePrograma, N', ') WITHIN GROUP (ORDER BY p.nombrePrograma)
                                         FROM dbo.uv_grupo_programa gp
                                         INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                                         WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad) AS NVARCHAR(1000)),
        totalRegistros           = COUNT(*) OVER()
    FROM dbo.uv_grupo g
    WHERE EXISTS (SELECT 1 FROM dbo.uv_grupo_programa gp INNER JOIN dbo.uv_programa p ON p.id = gp.idPrograma
                  WHERE gp.idGrupo = g.id AND p.idFacultad = @idFacultad AND (@idPrograma IS NULL OR p.id = @idPrograma))
      AND (@idPeriodoAcademico IS NULL OR g.idPeriodoAcademico = @idPeriodoAcademico)
      AND (@patron IS NULL OR UPPER(g.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\' OR UPPER(g.nombreAsignatura) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\' OR UPPER(CAST(g.codigo AS NVARCHAR(20))) LIKE @patron ESCAPE N'\')
    ORDER BY g.nombreAsignatura ASC, g.codigo ASC, g.id ASC
    OFFSET @offset ROWS FETCH NEXT @tamano ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_grupos_paginado.sql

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
-- SESSION_CONTEXT es estado de la conexion fisica: este SP captura el contexto
-- previo, aplica el del usuario ejecutor solo durante la consulta y SIEMPRE
-- restaura el previo (en exito y ante excepcion).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_grupos_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idPeriodoAcademico UNIQUEIDENTIFIER = NULL,
    @idAsignatura       UNIQUEIDENTIFIER = NULL,
    @filtroTexto        NVARCHAR(100)    = NULL,
    @numeroPagina       INT              = 1,
    @tamanoPagina       INT              = 10
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- 1. Normalizacion de parametros con funciones de catalogo (sin valores quemados ni ISNULL)
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    -- Normalizacion de paginacion protegida (minimo 1, maximo 100)
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 10, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;

    -- Normalizacion de filtro de texto
    DECLARE @filtroNormalizado NVARCHAR(102) = IIF(TRIM(@filtroTexto) IS NULL OR TRIM(@filtroTexto) = '', NULL, CONCAT('%', TRIM(@filtroTexto), '%'));

    -- 2. Variables de diagnostico y validacion
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    -- Contexto de sesion previo de la conexion (valor original, sin conversion), para restaurarlo.
    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');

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
            CAST(IIF(pr.idPrograma IS NOT NULL
                     AND EXISTS (SELECT 1 FROM dbo.ufn_programas_coordinador(@idUsuarioDefecto) cp WHERE cp.idPrograma = pr.idPrograma),
                     1, 0) AS BIT) AS esResponsable,
            di.nombreCompleto AS nombreDocente
        FROM dbo.uv_auth_grupo g
        LEFT JOIN dbo.uv_docente_identidad di ON di.id = g.idDocente
        OUTER APPLY (SELECT TOP (1) r.idPrograma, p.nombre
                     FROM dbo.ufn_programas_grupo_responsable(g.id) r
                     INNER JOIN dbo.Programa p ON p.id = r.idPrograma) pr
        WHERE
            (@idPeriodoAcademico IS NULL OR g.idPeriodoAcademico = @idPeriodoAcademico)
            AND (@idAsignatura IS NULL OR g.idAsignatura = @idAsignatura)
            AND (
                @filtroNormalizado IS NULL
                OR g.nombre COLLATE Latin1_General_100_CI_AI LIKE @filtroNormalizado
                OR g.codigo LIKE @filtroNormalizado
                OR g.nombreAsignatura COLLATE Latin1_General_100_CI_AI LIKE @filtroNormalizado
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
        -- Restaurar el contexto previo ante cualquier excepcion, antes de propagar el error
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_matriz_asistencia_grupo_docente_paginado.sql

-- ============================================================================
-- usp_consultar_matriz_asistencia_grupo_docente_paginado (CIERRE-W3M, punto 1; DEC-066)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001, GRU_*, SEC_002). RBAC DOCENTE titular del grupo (el ambito se valida antes de leer filas).
-- Matriz estudiantes x sesiones del grupo ya cruzada en la base: una pagina de matriculas (orden nombreCompletoEstudiante,
-- idEstudiante, el mismo de usp_consultar_resumen_asistencia_grupo_docente_paginado) y, por cada una, una fila por sesion del
-- grupo (orden numero) con el estado que define uv_asistencia_sesion_horas (tramos entre tomas, DEC-066). @busqueda (opcional,
-- subcadena del nombre o del documento) y la paginacion se aplican a ESTUDIANTES; totalRegistros es el total filtrado de
-- estudiantes (no de celdas). Sin sesiones: una fila por estudiante con idSesion NULL.
-- Celda: codigoEstado = NO_DISPONIBLE (sesion cancelada), SIN_REGISTRO (sin cabecera de asistencia) o el
-- codigoEstadoSesionEstudiante de la vista (PRESENTE, AUSENTE, JUSTIFICADA, PARCIAL, NO_DISPONIBLE); minutosAsistidos y
-- minutosSesion salen de la misma vista.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_matriz_asistencia_grupo_docente_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50,
    @busqueda          NVARCHAR(100) = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @busquedaFiltro       NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;

    EXEC dbo.usp_validar_consulta_grupo_docente_titular_interno
        @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto, @idGrupo = @idGrupo,
        @validarPaginacion = 1, @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 0
        THROW 51000, @mensajeTecnicoResultado, 1;

    SET @offset = (@numeroPagina - 1) * @tamanoPagina;
    WITH alumnos AS (
        SELECT
            idEstudianteGrupo        = eg.id,
            idEstudiante             = eg.idEstudiante,
            nombreCompletoEstudiante = eg.nombreCompletoEstudiante,
            documento                = CAST(ei.numeroIdentificacion AS NVARCHAR(20)),
            codigoEstadoEstudiante   = eg.codigoEstadoEstudiante,
            totalRegistros           = COUNT(1) OVER()
        FROM dbo.uv_estudiante_grupo eg
        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
        WHERE eg.idGrupo = @idGrupoDefecto
          AND (@busquedaFiltro IS NULL
               OR CHARINDEX(@busquedaFiltro, ei.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
               OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), ei.numeroIdentificacion)) > 0)
        ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
    )
    SELECT
        idEstudianteGrupo        = a.idEstudianteGrupo,
        idEstudiante             = a.idEstudiante,
        nombreCompletoEstudiante = a.nombreCompletoEstudiante,
        documento                = a.documento,
        codigoEstadoEstudiante   = a.codigoEstadoEstudiante,
        totalRegistros           = a.totalRegistros,
        idSesion                 = s.idSesion,
        codigoEstado             = CAST(CASE WHEN s.idSesion IS NULL THEN NULL
                                             WHEN s.estaCancelada = 1 THEN N'NO_DISPONIBLE'
                                             WHEN h.idAsistencia IS NULL THEN N'SIN_REGISTRO'
                                             ELSE h.codigoEstadoSesionEstudiante END AS NVARCHAR(20)),
        minutosAsistidos         = CASE WHEN s.idSesion IS NULL THEN NULL ELSE ISNULL(h.minutosAsistidos, 0) END,
        minutosSesion            = CASE WHEN s.idSesion IS NULL THEN NULL
                                        ELSE IIF(s.fechaHoraFin > s.fechaHoraInicio, DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin), 0) END
    FROM alumnos a
    LEFT JOIN dbo.uv_sesion_estado s ON s.idGrupo = @idGrupoDefecto
    LEFT JOIN dbo.uv_asistencia_sesion_horas h
           ON h.idEstudianteGrupo = a.idEstudianteGrupo AND h.idSesion = s.idSesion AND h.idGrupo = @idGrupoDefecto
    ORDER BY a.nombreCompletoEstudiante ASC, a.idEstudiante ASC, s.numero ASC, s.idSesion ASC;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_parametros_paginado.sql

-- ============================================================================
-- usp_consultar_parametros_paginado (CULM-001 D.3, HU168, F-ADM-012; CONTRACT v2 §4.2)
--
-- Parametros activos legibles y agrupados para el administrador: etiqueta, descripcion, valor, unidad, rango, valores
-- permitidos, ultimo cambio y si son editables. @soloEditables = 1 (defecto) excluye los tecnicos y los de grupos protegidos;
-- 0 los incluye de solo lectura. Filtros: @grupo exacto y @texto (contiene, sobre grupo, clave, etiqueta y descripcion).
-- Orden: categoriaVisual, orden, clave. Pagina y tamano validados con PAGINACION/TAMANO_MAXIMO (PAG_001).
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas. Las fallas de validacion
-- se propagan con THROW (VAL_001 / SEC_001 / PAG_001 / PRM_012). Solo perfil ADMINISTRADOR. [SUPUESTO-D-16]: con mas de una
-- Institucion activa falla con PRM_012 y sin filas (los parametros no tienen institucion).
-- SESSION_CONTEXT: lo fija el interno de validacion; se captura el previo y SIEMPRE se restaura.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_parametros_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @grupo              VARCHAR(100)  = NULL,
    @texto              NVARCHAR(200) = NULL,
    @soloEditables      BIT           = 1
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @grupoFiltro             VARCHAR(100) = NULLIF(TRIM(@grupo), '');
    DECLARE @textoFiltro             NVARCHAR(200) = NULLIF(TRIM(@texto), '');
    DECLARE @soloEditablesFiltro     BIT = ISNULL(@soloEditables, 1);
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil ADMINISTRADOR y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'ADMINISTRADOR',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: [SUPUESTO-D-16] una sola Institucion activa (PRM_012)
        IF @estadoResultado = 1 AND (SELECT COUNT(1) FROM dbo.uv_institucion WHERE estaActivaInstitucion = 1) <> 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PRM_012',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 3: Consulta y retorno de resultados
        SELECT
            v.id,
            v.grupo,
            v.clave,
            valor = CONVERT(NVARCHAR(4000), v.valor),
            valorDefecto = CONVERT(NVARCHAR(4000), v.valorDefecto),
            v.tipoDato,
            v.esEditable,
            v.valorMinimo,
            v.valorMaximo,
            v.valoresPermitidos,
            v.etiqueta,
            v.descripcion,
            v.unidad,
            v.categoriaVisual,
            v.orden,
            v.fechaModificacion,
            v.fechaUltimoCambioUtc,
            v.nombreUltimoActor,
            v.esGrupoProtegido,
            totalRegistros = COUNT(*) OVER()
        FROM dbo.uv_parametro_edicion v
        WHERE
            (@soloEditablesFiltro = 0 OR v.esEditable = 1)
            AND (@grupoFiltro IS NULL OR v.grupo = @grupoFiltro)
            AND (@textoFiltro IS NULL
                 OR CHARINDEX(@textoFiltro, v.grupo COLLATE Latin1_General_100_CI_AI) > 0
                 OR CHARINDEX(@textoFiltro, v.clave COLLATE Latin1_General_100_CI_AI) > 0
                 OR CHARINDEX(@textoFiltro, v.etiqueta COLLATE Latin1_General_100_CI_AI) > 0
                 OR CHARINDEX(@textoFiltro, v.descripcion COLLATE Latin1_General_100_CI_AI) > 0)
        ORDER BY v.categoriaVisual ASC, v.orden ASC, v.clave ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_programas_academicos.sql

-- ============================================================================
-- usp_consultar_programas_academicos (HU108, solo listado de programas)
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de paginacion se propagan con THROW (DBCODE=PAG_001).
-- Ambito: las filas salen de uv_auth_programa (fail-closed sin contexto de ejecutor).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_programas_academicos]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @nombre             NVARCHAR(100)    = NULL,
    @estaActivo         BIT              = NULL,
    @idTipoPrograma     UNIQUEIDENTIFIER = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);
    DECLARE @nombreFiltro         NVARCHAR(100) = NULLIF(TRIM(@nombre), '');
    DECLARE @offset               INT;

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    DECLARE @contextoPrevio SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');

    BEGIN TRY
        -- PASO 1: Validar el identificador de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validacion de negocio (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioDefecto IS NULL OR @idUsuarioDefecto = @guidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 3: Validacion de negocio (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PAG_001',
                @p_param1 = @numeroPagina,
                @p_param2 = @tamanoPagina,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @estadoResultado = 0;
        END

        -- PASO 4: Validacion de entrada
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        -- PASO 5: Fijar el contexto del ejecutor para las vistas uv_auth_*
        EXEC dbo.usp_establecer_contexto_usuario_ejecutor
            @p_idUsuario = @idUsuarioDefecto;

        -- PASO 6: Consulta y retorno de resultados
        SELECT
            p.id,
            p.nombrePrograma,
            p.idFacultad,
            p.nombreFacultad,
            p.idCoordinador,
            p.nombreCoordinador,
            p.estaActivoPrograma,
            p.idTipoPrograma,
            p.nombreTipoPrograma,
            p.idModalidad,
            p.nombreModalidad,
            p.idJornada,
            p.nombreJornada,
            COUNT(*) OVER() AS totalRegistros
        FROM dbo.uv_auth_programa p
        WHERE
            (@nombreFiltro IS NULL OR CHARINDEX(@nombreFiltro, p.nombrePrograma COLLATE Latin1_General_100_CI_AI) > 0)
            AND (@estaActivo IS NULL OR p.estaActivoPrograma = @estaActivo)
            AND (@idTipoPrograma IS NULL OR p.idTipoPrograma = @idTipoPrograma)
        ORDER BY p.nombrePrograma ASC, p.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 7: Restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context
            @key = N'idUsuarioEjecutor',
            @value = @contextoPrevio,
            @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_programas_creditos_facultad_paginado.sql

-- ============================================================================
-- usp_consultar_programas_creditos_facultad_paginado (HU112 tabla unificada de programas y creditos)
--
-- Una fila por programa y plan de estudio de la facultad del decano ejecutor, con el numero de semestres,
-- asignaturas y la suma de creditos (Asignatura.credito) del plan. Los programas sin plan salen con una fila
-- de plan vacio (totales en 0). @busqueda compara contra el nombre del programa y el INP del plan.
-- Los totales cuentan todas las asignaturas del plan (activas o no), igual que la malla de /decano/planes-estudio.
-- totalSemestres: mayor numero de semestre del plan (regla HU082/HU083 del coordinador); antes contaba los semestres
-- creados (certificacion F3, 2026-11-06, decision de John).
--
-- Resultset: READ_QUERY_RESULTSET (filas + totalRegistros), NO el resultset canonico de 4 columnas
-- de los comandos. Las fallas de validacion se propagan con THROW (VAL_001 / SEC_001 / PAG_001).
-- Ambito: perfil DECANO; filas de uv_auth_programa (fail-closed) restringidas a la facultad a su cargo (uv_decano).
-- SESSION_CONTEXT: se captura el previo y SIEMPRE se restaura (exito y error).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_programas_creditos_facultad_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT,
    @busqueda           NVARCHAR(100)    = NULL,
    @estaActivo         BIT              = NULL
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @busquedaFiltro          NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    -- Consulta de solo lectura: sin XACT_ABORT para no invalidar la transaccion del llamador ante un THROW de validacion.
    BEGIN TRY
        -- PASO 1: Correlacion, ejecutor, perfil DECANO y paginacion; fija el contexto (usp_validar_consulta_paginada_interno)
        EXEC dbo.usp_validar_consulta_paginada_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor,
            @idCorrelacion = @idCorrelacion,
            @codigoPerfilRequerido = 'DECANO',
            @numeroPagina = @numeroPagina,
            @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuario OUTPUT,
            @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 2: Consulta y retorno de resultados
        WITH totalesPlan AS (
            SELECT  sp.idPlanEstudio,
                    totalSemestres = ISNULL(MAX(sp.numeroSemestre), 0),
                    totalAsignaturas = COUNT(a.id),
                    totalCreditos = SUM(a.credito)
            FROM    dbo.uv_semestre_plan_estudio sp
            LEFT JOIN dbo.AsignaturaPlanEstudio ape ON ape.semestrePlanEstudio = sp.id AND ape.estaActivo = 1   -- CULM-001 B2NM: vinculos activos de la tabla puente
            LEFT JOIN dbo.uv_asignatura a ON a.id = ape.asignatura
            GROUP BY sp.idPlanEstudio
        )
        SELECT
            idPrograma            = p.id,
            nombrePrograma        = p.nombrePrograma,
            nombreTipoPrograma    = p.nombreTipoPrograma,
            nombreModalidad       = p.nombreModalidad,
            nombreJornada         = p.nombreJornada,
            estaActivoPrograma    = p.estaActivoPrograma,
            idPlanEstudio         = pe.id,
            inpPlanEstudio        = pe.inp,
            estaActivoPlanEstudio = pe.estaActivoPlanEstudio,
            -- ISNULL permitido solo sobre agregaciones (REC4 #3): un plan o programa sin filas suma 0.
            totalSemestres        = ISNULL(tp.totalSemestres, 0),
            totalAsignaturas      = ISNULL(tp.totalAsignaturas, 0),
            totalCreditos         = ISNULL(tp.totalCreditos, 0),
            totalRegistros        = COUNT(*) OVER()
        FROM dbo.uv_auth_programa p
        LEFT JOIN dbo.uv_plan_estudio pe ON pe.idPrograma = p.id
        LEFT JOIN totalesPlan tp ON tp.idPlanEstudio = pe.id
        WHERE
            p.idFacultad IN (SELECT d.idFacultad FROM dbo.uv_decano d WHERE d.idUsuario = @idUsuario)
            AND (@estaActivo IS NULL OR p.estaActivoPrograma = @estaActivo)
            AND (
                @busquedaFiltro IS NULL
                OR CHARINDEX(@busquedaFiltro, p.nombrePrograma COLLATE Latin1_General_100_CI_AI) > 0
                OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), pe.inp)) > 0
            )
        ORDER BY p.nombrePrograma ASC, p.id ASC, pe.inp DESC, pe.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_programas_institucion_paginado.sql

-- ============================================================================
-- usp_consultar_programas_institucion_paginado (CULM-001 D.4, HU156; CONTRACT §5.2)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001). Programas ACTIVOS de la institucion del ADMINISTRADOR (el ambito esta aqui: Administrador.institucion), para el
-- selector de programa de la admision. Filtros opcionales: @texto (contiene, en el nombre del programa) y @idFacultad.
-- Columnas: id, nombre, idFacultad, nombreFacultad, totalRegistros (COUNT(1) OVER()). Orden nombreFacultad, nombre.
-- Programa no tiene columna de codigo en el modelo vigente, por eso no se devuelve. @tamanoPagina entre 1 y
-- PAGINACION/TAMANO_MAXIMO. Solo lectura.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_programas_institucion_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50,
    @texto             NVARCHAR(100) = NULL,
    @idFacultad        UNIQUEIDENTIFIER = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @textoFiltro          NVARCHAR(100) = NULLIF(TRIM(@texto), N'');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idInstitucion UNIQUEIDENTIFIER;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
    BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END
    IF @estadoResultado = 1
        EXEC dbo.usp_validar_permiso_rbac_usuario_interno
            @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ADMINISTRADOR', @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 1
       AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
            OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
    BEGIN
        SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @estadoResultado = 0;
    END
    IF @estadoResultado = 0
        THROW 51000, @mensajeTecnicoResultado, 1;

    SELECT TOP 1 @idInstitucion = a.institucion FROM dbo.Administrador a WHERE a.usuario = @idUsuarioDefecto ORDER BY a.id;

    SET @offset = (@numeroPagina - 1) * @tamanoPagina;
    SELECT
        id             = p.id,
        nombre         = p.nombrePrograma,
        idFacultad     = p.idFacultad,
        nombreFacultad = p.nombreFacultad,
        totalRegistros = COUNT(1) OVER()
    FROM dbo.uv_programa p
    WHERE p.idInstitucion = @idInstitucion
      AND p.estaActivoPrograma = 1
      AND (@idFacultad IS NULL OR p.idFacultad = @idFacultad)
      AND (@textoFiltro IS NULL OR p.nombrePrograma COLLATE Latin1_General_100_CI_AI LIKE CONCAT(N'%', @textoFiltro, N'%'))
    ORDER BY p.nombreFacultad ASC, p.nombrePrograma ASC, p.id ASC
    OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_resumen_asistencia_grupo_docente_paginado.sql

-- ============================================================================
-- usp_consultar_resumen_asistencia_grupo_docente_paginado (CULM-001 B.2, HU040/HU041; CONTRACT §2.8.4, §3.2.8, F-DOC-004;
-- CULM-001 C.1, CONTRACT §2.6)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001, GRU_*, SEC_002). RBAC DOCENTE titular del grupo. Filas: columnas de uv_resumen_asistencia_estudiante_grupo
-- (indicadores por horas) + nombreCompletoEstudiante + totalRegistros, orden nombreCompletoEstudiante (sabana del docente:
-- el cliente no calcula porcentajes).
-- C.1: al final, la marca de inasistencia de la matricula (uv_marca_inasistencia_estudiante_grupo): alertas vigentes, estado de la
-- revision de cancelacion y las decisiones que el docente puede tomar (accionesPermitidasRevision; vacio si la matricula no esta activa).
-- CIERRE-W3M: @busqueda opcional AL FINAL (el resultset NO cambia): subcadena del nombre o del documento (CHARINDEX, como el padron);
-- NULL o vacio = sin filtro. totalRegistros cuenta con el filtro y el ambito se valida antes de leer filas.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_resumen_asistencia_grupo_docente_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idGrupo           UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50,
    @busqueda          NVARCHAR(100) = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @busquedaFiltro NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');

    EXEC dbo.usp_validar_consulta_grupo_docente_titular_interno
        @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacionDefecto, @idGrupo = @idGrupo,
        @validarPaginacion = 1, @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;
    IF @estadoResultado = 0
        THROW 51000, @mensajeTecnicoResultado, 1;

    SET @offset = (@numeroPagina - 1) * @tamanoPagina;
    SELECT
        idEstudianteGrupo              = r.idEstudianteGrupo,
        idEstudiante                   = r.idEstudiante,
        idGrupo                        = r.idGrupo,
        idAsignatura                   = r.idAsignatura,
        idPeriodoAcademico             = r.idPeriodoAcademico,
        codigoEstadoEstudiante         = r.codigoEstadoEstudiante,
        sesionesEjecutadas             = r.sesionesEjecutadas,
        asistencias                    = r.asistencias,
        faltasSinJustaCausa            = r.faltasSinJustaCausa,
        excusas                        = r.excusas,
        porcentajeInasistencia         = r.porcentajeInasistencia,
        codigoPermanencia              = r.codigoPermanencia,
        tomasDictadas                  = r.tomasDictadas,
        horasDictadas                  = r.horasDictadas,
        horasAsistidas                 = r.horasAsistidas,
        horasFalta                     = r.horasFalta,
        horasExcusa                    = r.horasExcusa,
        horasSinRegistro               = r.horasSinRegistro,
        porcentajeAsistenciaHoras      = r.porcentajeAsistenciaHoras,
        porcentajeExcusaHoras          = r.porcentajeExcusaHoras,
        porcentajeSinRegistroHoras     = r.porcentajeSinRegistroHoras,
        porcentajeInasistenciaSesiones = r.porcentajeInasistenciaSesiones,
        umbralAdvertencia              = r.umbralAdvertencia,
        umbralPerdida                  = r.umbralPerdida,
        sesionesAsistidas              = r.sesionesAsistidas,
        sesionesConFaltaSinJustaCausa  = r.sesionesConFaltaSinJustaCausa,
        sesionesConExcusa              = r.sesionesConExcusa,
        nombreCompletoEstudiante       = eg.nombreCompletoEstudiante,
        totalRegistros                 = COUNT(1) OVER(),
        tieneAdvertenciaVigente        = ISNULL(m.tieneAdvertenciaVigente, CAST(0 AS BIT)),
        fechaAdvertenciaUtc            = m.fechaAdvertenciaUtc,
        tienePerdidaVigente            = ISNULL(m.tienePerdidaVigente, CAST(0 AS BIT)),
        fechaPerdidaUtc                = m.fechaPerdidaUtc,
        idRevisionCancelacion          = m.idRevisionCancelacion,
        codigoEstadoRevision           = m.codigoEstadoRevision,
        nombreEstadoRevision           = m.nombreEstadoRevision,
        requiereAccionDocente          = ISNULL(m.requiereAccionDocente, CAST(0 AS BIT)),
        codigoPerfilResolutorActual    = m.codigoPerfilResolutorActual,
        accionesPermitidasRevision     = CASE WHEN m.idRevisionCancelacion IS NOT NULL AND r.codigoEstadoEstudiante = @codigoInscrita THEN ISNULL(acc.acciones, N'') ELSE N'' END
    FROM dbo.uv_resumen_asistencia_estudiante_grupo r
    INNER JOIN dbo.uv_estudiante_grupo eg ON eg.id = r.idEstudianteGrupo
    INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = r.idEstudiante
    LEFT JOIN dbo.uv_marca_inasistencia_estudiante_grupo m ON m.idEstudianteGrupo = r.idEstudianteGrupo
    OUTER APPLY (
        SELECT acciones = STRING_AGG(t.codigoDecision, N',') WITHIN GROUP (ORDER BY t.codigoDecision ASC)
        FROM dbo.TransicionRevisionCancelacion t
        INNER JOIN dbo.RevisionCancelacion rc ON rc.id = m.idRevisionCancelacion AND rc.estado = t.estadoOrigen
        WHERE t.esDecisionResolutor = 0
    ) acc
    WHERE r.idGrupo = @idGrupoDefecto
      AND (@busquedaFiltro IS NULL
           OR CHARINDEX(@busquedaFiltro, ei.nombreCompleto COLLATE Latin1_General_100_CI_AI) > 0
           OR CHARINDEX(@busquedaFiltro, CONVERT(NVARCHAR(20), ei.numeroIdentificacion)) > 0)
    ORDER BY eg.nombreCompletoEstudiante ASC, r.idEstudiante ASC
    OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
END;
GO

-- ---- schema/stored-procedures/usp_consultar_solicitudes_revision_docente.sql

-- ============================================================================
-- usp_consultar_solicitudes_revision_docente  (LB-004D, R2)
--
-- Clasificacion (DB-GP-001C):
--   NON_GOLDEN_PATH_EXTENSION   no forma parte de docs/contracts/DB_BASELINE_CONTRACT.md
--
-- Resultset: READ_QUERY_RESULTSET (filas de datos + totalRegistros), paginado en servidor.
-- Los parametros invalidos se propagan con THROW (como usp_consultar_grupos_paginado).
--
-- Alcance: SOLO solicitudes de grupos cuyo Grupo.docente pertenece a Docente.usuario = ejecutor
-- (titularidad institucional, no solo el rol). Otro docente => 0 filas. Une tablas base; no usa
-- SESSION_CONTEXT ni uv_auth_*.
--
-- Semantica temporal: fechaSolicitud es DATE de calendario (semantica v1, no es un instante).
-- fechaHoraInicioSesion es el DATETIME2(7) de dbo.Sesion TAL CUAL y procedenciaTemporalSesion indica
-- si es UTC verificable (UTC_V2/UTC_GENERADOR/UTC_OWNER) o INDETERMINADA (NULL, historica): el
-- consumidor decide segun esa procedencia (contrato UTC v2); la DB no afirma UTC cuando no lo sabe.
-- fechaRegistroSoporteUtc es un instante UTC DATETIME2(7) generado con SYSUTCDATETIME().
-- Datos personales minimos: nombre del estudiante, sin correo.
--
-- CULM-001 D.2 (CONTRACT §3.2, HU015/TD-060/TD-061): un reclamo puede tener varios soportes. Las columnas de soporte siguen siendo las
-- del PRIMER soporte adjuntado (contrato posicional) y se agregan AL FINAL codigoCategoria, nombreCategoria (NULL si el reclamo es anterior a
-- la categoria persistida) y totalSoportes. El estado adjunto sale de ARCHIVO/ESTADO_ADJUNTO (sin literal 'quemado').
-- PC (puntos de control, mejora bandeja 2026-11-12, migracion 38): AL FINAL idToma, numeroToma y fechaPuntoControlUtc de la toma reclamada
-- (NULL en un reclamo de la sesion completa), con la misma resolucion que usp_consultar_detalle_solicitud_revision_docente.
-- CIERRE-W1A (docs/work-items/CIERRE-W1A-docente-reclamos-padron/CONTRACT.md): dos filtros opcionales AL FINAL de los parametros (el resultset NO cambia):
--   @busqueda  subcadena (CHARINDEX, collation de la BD) en el nombre del estudiante, nombre y codigo de la asignatura y la justificacion de la solicitud;
--   @idGrupo   solo las solicitudes de ese grupo. La titularidad (doc.usuario = ejecutor) se mantiene, asi que un grupo ajeno da 0 filas.
-- Con ambos NULL el comportamiento es el anterior. totalRegistros (COUNT OVER) ya cuenta con los filtros.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_solicitudes_revision_docente]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @codigoEstado       NVARCHAR(5) = NULL,
    @numeroPagina       INT         = 1,
    @tamanoPagina       INT         = 10,
    @busqueda           NVARCHAR(100)    = NULL,
    @idGrupo            UNIQUEIDENTIFIER = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @guidVacio            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    -- Paginacion protegida (minimo 1, maximo 100)
    DECLARE @pagina INT = IIF(@numeroPagina IS NULL OR @numeroPagina < 1, 1, @numeroPagina);
    DECLARE @tamano INT = IIF(@tamanoPagina IS NULL OR @tamanoPagina < 1, 10, IIF(@tamanoPagina > 100, 100, @tamanoPagina));
    DECLARE @offset INT = (@pagina - 1) * @tamano;
    DECLARE @estadoFiltro NVARCHAR(5) = NULLIF(TRIM(@codigoEstado), '');
    DECLARE @busquedaFiltro NVARCHAR(100) = NULLIF(TRIM(@busqueda), '');
    DECLARE @estadoAdjunto VARCHAR(10) = CAST(dbo.ufn_obtener_parametro('ARCHIVO', 'ESTADO_ADJUNTO') AS VARCHAR(10));

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;

    EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
        @idCorrelacion = @idCorrelacionDefecto,
        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
        @estadoResultado = @estadoResultado OUTPUT;

    IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idUsuarioDefecto = @guidVacio)
    BEGIN
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'VAL_001',
            @p_param1 = 'UsuarioEjecutor',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @estadoResultado = 0;
    END

    IF @estadoResultado = 0
    BEGIN
        THROW 51000, @mensajeTecnicoResultado, 1;
    END

    SELECT
        idSolicitudRevisionAsistencia = sra.id,
        nombreSolicitud               = sra.nombre,
        fechaSolicitud                = sra.fecha,
        codigoEstado                  = est.codigo,
        nombreEstado                  = est.nombre,
        justificacionSolicitud        = CAST(sra.justificacionSolicitud AS NVARCHAR(MAX)),
        justificacionRespuesta        = CAST(sra.justificacionRespuesta AS NVARCHAR(MAX)),
        idEstudiante                  = estu.id,
        nombreEstudiante              = CAST(CONCAT_WS(N' ',
                                            NULLIF(TRIM(usu.primerNombre), N''),
                                            NULLIF(TRIM(usu.segundoNombre), N''),
                                            NULLIF(TRIM(usu.primerApellido), N''),
                                            NULLIF(TRIM(usu.segundoApellido), N'')) AS NVARCHAR(400)),
        idSesion                      = ses.id,
        numeroSesion                  = ses.numero,
        fechaHoraInicioSesion         = ses.fechaHoraInicio,
        procedenciaTemporalSesion     = ses.procedenciaTemporal,
        idGrupo                       = gru.id,
        codigoGrupo                   = gru.codigo,
        nombreGrupo                   = gru.nombre,
        idAsignatura                  = asg.id,
        codigoAsignatura              = asg.codigo,
        nombreAsignatura              = asg.nombre,
        idArchivoSoporte              = arc.id,
        nombreSoporte                 = arc.nombreOriginal,
        tipoContenidoSoporte          = arc.tipoContenido,
        tamanioSoporteBytes           = arc.tamanioBytes,
        fechaRegistroSoporteUtc       = arc.fechaRegistroUtc,
        totalRegistros                = COUNT(*) OVER(),
        codigoCategoria               = cat.codigo,
        nombreCategoria               = cat.nombre,
        totalSoportes                 = (SELECT COUNT(*) FROM dbo.uv_soporte_reclamo s WHERE s.idSolicitud = sra.id),
        idToma                        = sra.toma,
        numeroToma                    = pct.numero,
        fechaPuntoControlUtc          = pct.fechaPuntoControlUtc
    FROM dbo.SolicitudRevisionAsistencia sra
    INNER JOIN dbo.Estado est             ON est.id = sra.estado
    INNER JOIN dbo.Asistencia asi         ON asi.id = sra.asistencia
    INNER JOIN dbo.EstudianteGrupo eg     ON eg.id = asi.estudianteGrupo
    INNER JOIN dbo.Estudiante estu        ON estu.id = eg.estudiante
    INNER JOIN dbo.Usuario usu            ON usu.id = estu.usuario
    INNER JOIN dbo.Sesion ses             ON ses.id = asi.sesion
    INNER JOIN dbo.Grupo gru              ON gru.id = ses.grupo
    INNER JOIN dbo.Docente doc            ON doc.id = gru.docente
    INNER JOIN dbo.Asignatura asg         ON asg.id = gru.asignatura
    OUTER APPLY (SELECT TOP 1 a.id, a.nombreOriginal, a.tipoContenido, a.tamanioBytes, a.fechaRegistroUtc
                 FROM dbo.ArchivoSoporte a
                 WHERE a.solicitudRevisionAsistencia = sra.id AND a.estado = @estadoAdjunto
                 ORDER BY a.fechaAdjuncionUtc, a.id) arc
    LEFT  JOIN dbo.CategoriaJustificacion cat ON cat.id = sra.categoriaJustificacion
    -- PC (puntos de control): toma reclamada (LEFT JOIN: NULL en un reclamo de la sesion completa)
    LEFT  JOIN dbo.uv_toma_punto_control pct  ON pct.idToma = sra.toma AND pct.idSesion = asi.sesion
    WHERE doc.usuario = @idUsuarioDefecto
      AND (@estadoFiltro IS NULL OR est.codigo = @estadoFiltro)
      AND (@idGrupo IS NULL OR gru.id = @idGrupo)
      AND (@busquedaFiltro IS NULL
           OR CHARINDEX(@busquedaFiltro, CONCAT_WS(N' ',
                  NULLIF(TRIM(usu.primerNombre), N''), NULLIF(TRIM(usu.segundoNombre), N''),
                  NULLIF(TRIM(usu.primerApellido), N''), NULLIF(TRIM(usu.segundoApellido), N'')) COLLATE Latin1_General_100_CI_AI) > 0
           OR CHARINDEX(@busquedaFiltro, asg.nombre COLLATE Latin1_General_100_CI_AI) > 0
           OR CHARINDEX(@busquedaFiltro, asg.codigo COLLATE Latin1_General_100_CI_AI) > 0
           OR CHARINDEX(@busquedaFiltro, CAST(sra.justificacionSolicitud AS NVARCHAR(MAX)) COLLATE Latin1_General_100_CI_AI) > 0)
    ORDER BY sra.fecha DESC, sra.nombre ASC, sra.id ASC
    OFFSET @offset ROWS
    FETCH NEXT @tamano ROWS ONLY;
END;
GO

PRINT 'MIGRACION 80 UP: completada';
GO
