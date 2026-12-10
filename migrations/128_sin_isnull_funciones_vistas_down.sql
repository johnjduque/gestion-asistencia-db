-- ============================================================================
-- MIGRACION DOWN 128: decision 10B parte 1, funciones y vistas sin ISNULL, COALESCE ni IIF
--   Restaura la version anterior de los mismos objetos (con ISNULL, COALESCE e IIF).
--   Up: 128_sin_isnull_funciones_vistas_up.sql.
--   Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 128 DOWN: decision 10B parte 1, funciones y vistas sin ISNULL, COALESCE ni IIF';
GO
-- >>> schema/functions/ufn_calcular_fecha_limite_justificacion_conjunto.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- ufn_calcular_fecha_limite_justificacion_conjunto (PERF-EST-MM, docs/work-items/PERF-estudiante-mis-materias/PLAN.md)
--
-- Version en linea (funcion de tabla de una sola sentencia) de ufn_calcular_fecha_limite_justificacion: misma regla y mismo
-- resultado (CULM-001 D.1, HU026B; CONTRACT §0 [SUPUESTO-D-01], §2.2). Devuelve una fila con fechaLimiteUtc:
--   limite INCLUSIVO (UTC) = ultimo instante (23:59:59.9999999) del dia local (TIEMPO/ZONA_HORARIA_SQLSERVER)
--   fecha local de fin de la sesion + N,   N = ASISTENCIA/DIAS_LIMITE_JUSTIFICACION.
-- E2E H-47 (migracion 91): antes devolvia la medianoche local del dia N + 1 (limite exclusivo), que las pantallas y el aviso por
-- correo mostraban como un dia mas (6 con N = 5). Ahora devuelve el ultimo instante valido: se admite mientras SYSUTCDATETIME() <= limite.
-- Es el UNICO calculo del plazo: la funcion escalar delega aqui.
-- NULL si @fechaHoraFinSesionUtc es NULL, si N falta, es vacio, no es entero o es negativo, si la zona falta, es vacia o no
-- existe en sys.time_zone_info, o si el limite se sale del rango de DATE.
--
-- Por que existe: la funcion escalar tiene varias sentencias, lee dos parametros y sys.time_zone_info en cada llamada y no
-- se puede expandir en linea; usada por fila en vistas (uv_sesion_estudiante_reclamo, uv_asistencia_toma_estudiante)
-- obliga a planes en serie y a una evaluacion fila por fila. Esta version se expande dentro de la consulta: los dos
-- parametros y la zona se leen como un conjunto constante y solo la aritmetica de fechas se hace por fila.
-- Los parametros se leen con la misma semantica de ufn_obtener_parametro (valor, si no valorDefecto, si no '';
-- uv_parametro solo trae los activos) seguida del TRIM de ufn_obtener_parametro_texto.
-- La zona invalida se reemplaza por 'UTC' antes de AT TIME ZONE (que fallaria con un nombre inexistente); el resultado de
-- esa rama se descarta porque zonaValida = 0 devuelve NULL.
-- Sin escrituras. Uso: CROSS APPLY dbo.ufn_calcular_fecha_limite_justificacion_conjunto(s.fechaHoraFin) lim.
-- La funcion escalar se conserva para los llamadores de un solo valor y delega aqui; test_perf_estudiante_mis_materias.sql
-- comprueba que las dos den el mismo resultado.
-- ============================================================================

-- Una funcion en linea exige que uv_parametro exista al crearse; las funciones se despliegan antes que las vistas
-- (mismo resguardo que ufn_obtener_parametro). La vista real la reemplaza al desplegar schema/views.
IF OBJECT_ID('dbo.uv_parametro', 'V') IS NULL
BEGIN
    EXEC('CREATE VIEW dbo.uv_parametro AS SELECT CAST(NULL AS UNIQUEIDENTIFIER) AS id, CAST('' '' AS VARCHAR(100)) AS grupo, CAST('' '' AS VARCHAR(100)) AS clave, CAST('' '' AS NVARCHAR(MAX)) AS valor, CAST(''STRING'' AS VARCHAR(20)) AS tipoDato, CAST('' '' AS NVARCHAR(MAX)) AS valorDefecto, CAST(1 AS BIT) AS estaActivo, GETDATE() AS fechaCreacion, GETDATE() AS fechaModificacion');
END
GO

CREATE OR ALTER FUNCTION [dbo].[ufn_calcular_fecha_limite_justificacion_conjunto] (
    @fechaHoraFinSesionUtc DATETIME2(7)
)
RETURNS TABLE
AS
RETURN
SELECT  fechaLimiteUtc = CAST(CASE
                WHEN @fechaHoraFinSesionUtc IS NULL OR cfg.dias IS NULL OR cfg.zonaValida = 0 THEN NULL
                WHEN cfg.dias + 1 > DATEDIFF(DAY, loc.fechaLocalFin, CAST('9999-12-30' AS DATE)) THEN NULL
                ELSE (DATEADD(NANOSECOND, -100, CAST(DATEADD(DAY, cfg.dias + 1, loc.fechaLocalFin) AS DATETIME2(7))) AT TIME ZONE cfg.zona) AT TIME ZONE 'UTC'
            END AS DATETIME2(7))
FROM (
        SELECT  dias = CASE WHEN txt.textoDias = N'' OR TRY_CAST(txt.textoDias AS INT) < 0 THEN NULL
                            ELSE TRY_CAST(txt.textoDias AS INT) END,
                zonaValida = CAST(IIF(txt.textoZona <> N''
                                      AND EXISTS (SELECT 1 FROM sys.time_zone_info tz WHERE tz.name = txt.textoZona), 1, 0) AS BIT),
                zona = CAST(IIF(txt.textoZona <> N''
                                AND EXISTS (SELECT 1 FROM sys.time_zone_info tz WHERE tz.name = txt.textoZona),
                                txt.textoZona, N'UTC') AS NVARCHAR(128))
        FROM (
                SELECT  textoDias = TRIM(ISNULL((SELECT TOP (1) ISNULL(p.valor, ISNULL(p.valorDefecto, N''))
                                                FROM dbo.uv_parametro p
                                                WHERE p.grupo = 'ASISTENCIA' AND p.clave = 'DIAS_LIMITE_JUSTIFICACION'), N'')),
                        textoZona = TRIM(ISNULL((SELECT TOP (1) ISNULL(p.valor, ISNULL(p.valorDefecto, N''))
                                                FROM dbo.uv_parametro p
                                                WHERE p.grupo = 'TIEMPO' AND p.clave = 'ZONA_HORARIA_SQLSERVER'), N''))
             ) txt
     ) cfg
CROSS APPLY (SELECT fechaLocalFin = CAST((@fechaHoraFinSesionUtc AT TIME ZONE 'UTC') AT TIME ZONE cfg.zona AS DATE)) loc;
GO
GO
-- >>> schema/functions/ufn_es_cidr_valido.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- ufn_es_cidr_valido (INT-004, migracion 74)
--
-- 1 si @cidr es un rango CIDR IPv4 (a.b.c.d/n: cuatro octetos 0-255, n 0-32) o IPv6 (grupos hexadecimales de 1 a 4 digitos, un
-- unico "::" opcional, 8 grupos sin "::" o a lo sumo 7 con el, n 0-128). 0 en cualquier otro caso (incluye NULL y vacio).
-- Solo direcciones literales; no se aceptan nombres ni la forma IPv6 con IPv4 incrustada.
-- ============================================================================
CREATE OR ALTER FUNCTION [dbo].[ufn_es_cidr_valido]
(
    @cidr NVARCHAR(100)
)
RETURNS BIT
AS
BEGIN
    DECLARE @texto     NVARCHAR(100) = TRIM(@cidr);
    DECLARE @barra     INT;
    DECLARE @direccion NVARCHAR(100);
    DECLARE @prefijoTx NVARCHAR(100);
    DECLARE @prefijo   INT;
    DECLARE @i         INT;
    DECLARE @octeto    NVARCHAR(100);

    IF @texto IS NULL OR LEN(@texto) < 3
        RETURN 0;

    SET @barra = CHARINDEX('/', @texto);
    IF @barra < 2 OR @barra = LEN(@texto) OR LEN(@texto) - LEN(REPLACE(@texto, '/', '')) <> 1
        RETURN 0;

    SET @direccion = SUBSTRING(@texto, 1, @barra - 1);
    SET @prefijoTx = SUBSTRING(@texto, @barra + 1, LEN(@texto));
    IF @prefijoTx LIKE '%[^0-9]%' OR LEN(@prefijoTx) > 3
        RETURN 0;
    SET @prefijo = CONVERT(INT, @prefijoTx);

    -- IPv4: solo digitos y puntos, exactamente tres puntos y cuatro octetos de 1 a 3 digitos con valor <= 255
    IF @direccion NOT LIKE '%[^0-9.]%'
    BEGIN
        IF @prefijo > 32 OR LEN(@direccion) - LEN(REPLACE(@direccion, '.', '')) <> 3
            RETURN 0;
        SET @i = 1;
        WHILE @i <= 4
        BEGIN
            SET @octeto = PARSENAME(@direccion, @i);
            IF @octeto IS NULL OR LEN(@octeto) < 1 OR LEN(@octeto) > 3 OR CONVERT(INT, @octeto) > 255
                RETURN 0;
            SET @i += 1;
        END
        RETURN 1;
    END

    -- IPv6: solo hexadecimales y dos puntos, con al menos un ":"
    IF @prefijo > 128 OR @direccion LIKE '%[^0-9a-fA-F:]%' OR CHARINDEX(':', @direccion) = 0 OR @direccion LIKE '%:::%'
        RETURN 0;

    DECLARE @dobles INT = (LEN(@direccion) - LEN(REPLACE(@direccion, '::', ''))) / 2;
    IF @dobles > 1
        RETURN 0;
    -- Un ":" inicial o final solo es valido como parte de "::"
    IF (@direccion LIKE ':%' AND @direccion NOT LIKE '::%') OR (@direccion LIKE '%:' AND @direccion NOT LIKE '%::')
        RETURN 0;

    DECLARE @grupos INT = (SELECT COUNT(1) FROM STRING_SPLIT(@direccion, ':') g WHERE LEN(g.value) > 0);
    IF EXISTS (SELECT 1 FROM STRING_SPLIT(@direccion, ':') g WHERE LEN(g.value) > 4)
        RETURN 0;
    IF @dobles = 0
        RETURN IIF(@grupos = 8 AND NOT EXISTS (SELECT 1 FROM STRING_SPLIT(@direccion, ':') g WHERE LEN(g.value) = 0), 1, 0);
    RETURN IIF(@grupos <= 7, 1, 0);
END;
GO
GO
-- >>> schema/functions/ufn_estudiantes_grupo_visibles.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B2NM (CONTRACT §2.6, R6/R10): matriculas de un grupo visibles para un ejecutor.
--   * Docente titular del grupo y administrador de la institucion del grupo: todas las matriculas (R10).
--   * Coordinador y decano: matriculas cuyo estudiante tiene EstudiantePrograma en (programas del grupo ∩ ambito del ejecutor) (R6).
-- Lee solo tablas base y no llama a otras ufn_* (el orden de despliegue es alfabetico).
CREATE OR ALTER FUNCTION [dbo].[ufn_estudiantes_grupo_visibles] (@idGrupo UNIQUEIDENTIFIER, @idUsuarioEjecutor UNIQUEIDENTIFIER)
RETURNS TABLE
AS
RETURN
(
    SELECT  idEstudianteGrupo = eg.id, idEstudiante = eg.estudiante
    FROM    dbo.EstudianteGrupo eg
    WHERE   eg.grupo = @idGrupo
      AND (
            EXISTS (SELECT 1 FROM dbo.Grupo g INNER JOIN dbo.Docente doc ON doc.id = g.docente
                    WHERE g.id = @idGrupo AND doc.usuario = @idUsuarioEjecutor)
         OR EXISTS (SELECT 1
                    FROM dbo.Grupo g
                    INNER JOIN dbo.PeriodoAcademico pa ON pa.id = g.periodoAcademico
                    INNER JOIN dbo.Administrador adm ON adm.institucion = pa.institucion
                    WHERE g.id = @idGrupo AND adm.usuario = @idUsuarioEjecutor)
         OR EXISTS (SELECT 1
                    FROM dbo.EstudiantePrograma ep
                    INNER JOIN dbo.Grupo g ON g.id = @idGrupo
                    INNER JOIN dbo.PeriodoAcademico pa ON pa.id = g.periodoAcademico
                    INNER JOIN dbo.AsignaturaPlanEstudio ape ON ape.asignatura = g.asignatura
                    INNER JOIN dbo.SemestrePlanEstudio spe ON spe.id = ape.semestrePlanEstudio
                    INNER JOIN dbo.PlanEstudio pe ON pe.id = spe.planEstudio AND pe.programa = ep.programa
                    CROSS APPLY (SELECT zona = COALESCE((SELECT TOP 1 valor FROM dbo.CatalogoParametro
                                                         WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1),
                                                        'SA Pacific Standard Time')) z
                    WHERE ep.estudiante = eg.estudiante
                      AND CAST(ape.fechaVinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) <= pa.fechaFin
                      AND (ape.fechaDesvinculacionUtc IS NULL
                           OR CAST(ape.fechaDesvinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) >= pa.fechaInicio)
                      AND (EXISTS (SELECT 1 FROM dbo.Programa p INNER JOIN dbo.Coordinador c ON c.id = p.coordinador
                                   WHERE p.id = ep.programa AND c.usuario = @idUsuarioEjecutor)
                           OR EXISTS (SELECT 1 FROM dbo.Programa p INNER JOIN dbo.Facultad f ON f.id = p.facultad
                                      INNER JOIN dbo.Decano d ON d.id = f.decano
                                      WHERE p.id = ep.programa AND d.usuario = @idUsuarioEjecutor)))
      )
);
GO
GO
-- >>> schema/functions/ufn_obtener_mensaje_desde_plantilla.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER FUNCTION [dbo].[ufn_obtener_mensaje_desde_plantilla]
	(
		@idCorrelacion  NVARCHAR(50),
		@tipo NVARCHAR(50),
		@numero NVARCHAR(50),
		@severidad NVARCHAR(50),
		@estado NVARCHAR(50),
		@procedimiento NVARCHAR(200),
		@linea NVARCHAR(50),
		@mensaje NVARCHAR(4000)
	) RETURNS NVARCHAR(MAX) AS
BEGIN   

		DECLARE @idCorrelacionDefecto AS NVARCHAR(50) = UPPER(LTRIM(RTRIM(ISNULL(@idCorrelacion, CAST(dbo.ufn_obtener_parametro('GENERAL', 'GUID_DEFECTO_CORRELACION') AS NVARCHAR(50))))))
		DECLARE @tipoDefecto AS NVARCHAR(50) = TRIM(ISNULL(@tipo, ''))
		DECLARE @numeroDefecto AS NVARCHAR(50) = TRIM(ISNULL(@numero, ''))
		DECLARE @severidadDefecto AS NVARCHAR(50) =TRIM( ISNULL(@severidad, ''))
		DECLARE @estadoDefecto AS NVARCHAR(50) = TRIM(ISNULL(@estado, ''))
		DECLARE @procedimientoDefecto AS NVARCHAR(200) = TRIM(ISNULL(@procedimiento, ''))
		DECLARE @lineaDefecto NVARCHAR(50) = TRIM(ISNULL(@linea, ''))
		DECLARE @mensajeDefecto NVARCHAR(4000) = TRIM(ISNULL(@mensaje, ''))
		DECLARE @valor AS NVARCHAR(MAX) = ''
		DECLARE @plantilla AS NVARCHAR(MAX) = '[CORRELATION_ID=${1}][ORIGEN=BASE_DATOS][TYPE=${2}][NUMBER=${3}][SEVERITY=${4}][STATE=${5}][PROCEDURE=${6}][LINE=${7}][MESSAGE=${8}]'
	
		SET	@valor = REPLACE(@plantilla, '${1}', @idCorrelacionDefecto)
		SET	@valor = REPLACE(@valor, '${2}', @tipoDefecto)
		SET	@valor = REPLACE(@valor, '${3}', @numeroDefecto)
		SET	@valor = REPLACE(@valor, '${4}', @severidadDefecto)
		SET	@valor = REPLACE(@valor, '${5}', @estadoDefecto)
		SET	@valor = REPLACE(@valor, '${6}', @procedimientoDefecto)
		SET	@valor = REPLACE(@valor, '${7}', @lineaDefecto)
		SET	@valor = REPLACE(@valor, '${8}', @mensajeDefecto)
		
	RETURN @valor
END
GO
GO
-- >>> schema/functions/ufn_obtener_parametro.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- Asegurar existencia de vista previa para evitar errores de compilación por orden de despliegue
IF OBJECT_ID('dbo.uv_parametro', 'V') IS NULL
BEGIN
    EXEC('CREATE VIEW dbo.uv_parametro AS SELECT CAST(NULL AS UNIQUEIDENTIFIER) AS id, CAST('' '' AS VARCHAR(100)) AS grupo, CAST('' '' AS VARCHAR(100)) AS clave, CAST('' '' AS NVARCHAR(MAX)) AS valor, CAST(''STRING'' AS VARCHAR(20)) AS tipoDato, CAST('' '' AS NVARCHAR(MAX)) AS valorDefecto, CAST(1 AS BIT) AS estaActivo, GETDATE() AS fechaCreacion, GETDATE() AS fechaModificacion');
END
GO

CREATE OR ALTER FUNCTION [dbo].[ufn_obtener_parametro] (
    @p_grupo VARCHAR(100),
    @p_clave VARCHAR(100)
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @valor NVARCHAR(MAX);
    DECLARE @valorDefecto NVARCHAR(MAX);

    SELECT 
        @valor = valor,
        @valorDefecto = valorDefecto
    FROM dbo.uv_parametro
    WHERE grupo = TRIM(@p_grupo) 
      AND clave = TRIM(@p_clave);

    RETURN ISNULL(@valor, ISNULL(@valorDefecto, ''));
END;
GO
GO
-- >>> schema/functions/ufn_programas_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B2NM (CONTRACT §2.6): programas vigentes de un grupo segun la tabla puente (regla S1 de vigencia del vinculo).
-- Solo lee tablas base (las funciones se despliegan antes que las vistas). Por programa elige un unico plan:
-- activo primero, mayor inp, menor id.
CREATE OR ALTER FUNCTION [dbo].[ufn_programas_grupo] (@idGrupo UNIQUEIDENTIFIER)
RETURNS TABLE
AS
RETURN
(
    SELECT  x.idPrograma, x.idPlanEstudio, x.inpPlanEstudio
    FROM (
        SELECT  idPrograma = pe.programa,
                idPlanEstudio = pe.id,
                inpPlanEstudio = pe.inp,
                rn = ROW_NUMBER() OVER (PARTITION BY pe.programa ORDER BY pe.estado DESC, pe.inp DESC, pe.id ASC)
        FROM    dbo.Grupo g
        INNER JOIN dbo.PeriodoAcademico pa ON pa.id = g.periodoAcademico
        INNER JOIN dbo.AsignaturaPlanEstudio ape ON ape.asignatura = g.asignatura
        INNER JOIN dbo.SemestrePlanEstudio spe ON spe.id = ape.semestrePlanEstudio
        INNER JOIN dbo.PlanEstudio pe ON pe.id = spe.planEstudio
        CROSS APPLY (SELECT zona = COALESCE((SELECT TOP 1 valor FROM dbo.CatalogoParametro
                                             WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1),
                                            'SA Pacific Standard Time')) z
        WHERE   g.id = @idGrupo
          AND   CAST(ape.fechaVinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) <= pa.fechaFin
          AND   (ape.fechaDesvinculacionUtc IS NULL
                 OR CAST(ape.fechaDesvinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) >= pa.fechaInicio)
    ) x
    WHERE x.rn = 1
);
GO
GO
-- >>> schema/functions/ufn_programas_grupo_responsable.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEC-077 (2026-11-20): programa responsable de un grupo (una fila, o ninguna si el grupo no tiene programas vigentes).
-- Un grupo de una asignatura compartida por varios programas tiene UN solo responsable: el coordinador de ese programa gestiona el
-- grupo (horario, sesiones, cancelaciones), aprueba sus solicitudes de sesion y recibe los avisos del grupo. Los asuntos de cada
-- estudiante (retiros, revision de cancelaciones, alertas) siguen yendo al coordinador del programa del estudiante.
-- Regla, entre los programas vigentes del grupo (ufn_programas_grupo):
--   1. Grupo.programaResponsable (lo fija usp_crear_grupo con el programa del coordinador que crea el grupo), si sigue vigente;
--   2. si es NULL (grupos anteriores a DEC-077) o el vinculo ya no esta vigente: el programa con mas estudiantes del grupo y,
--      a igualdad, el de menor nombre. Asi la regla siempre devuelve un unico programa, sin depender del orden de lectura.
-- Se despliega despues de ufn_programas_grupo (orden alfabetico de deploy_schema.ps1).
CREATE OR ALTER FUNCTION [dbo].[ufn_programas_grupo_responsable] (@idGrupo UNIQUEIDENTIFIER)
RETURNS TABLE
AS
RETURN
(
    SELECT  TOP (1) pg.idPrograma, pg.idPlanEstudio, pg.inpPlanEstudio
    FROM    dbo.ufn_programas_grupo(@idGrupo) pg
    INNER JOIN dbo.Programa p ON p.id = pg.idPrograma
    OUTER APPLY (SELECT g.programaResponsable FROM dbo.Grupo g WHERE g.id = @idGrupo) r
    OUTER APPLY (SELECT inscritos = COUNT(*)
                 FROM dbo.EstudianteGrupo eg
                 INNER JOIN dbo.EstudiantePrograma ep ON ep.estudiante = eg.estudiante AND ep.programa = pg.idPrograma
                 WHERE eg.grupo = @idGrupo) c
    ORDER BY IIF(pg.idPrograma = r.programaResponsable, 0, 1), c.inscritos DESC, p.nombre, p.id
);
GO
GO
-- >>> schema/functions/ufn_revision_cancelacion_resolutores.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 C.1 (CONTRACT §2.3, O-1, O-2) + DEC-065 (1): usuarios que pueden resolver una revision de cancelacion. La decision final es del
-- coordinador del programa: no hay escalamiento al decano. Programas competentes = EstudiantePrograma del estudiante que ademas son
-- programas vigentes del grupo (regla S1 de B2, replicada de ufn_programas_grupo para no depender del orden de despliegue; la paridad la
-- prueba C-DB-63). Resolutores = coordinadores titulares activos (Programa.coordinador) de esos programas, sin @idUsuarioExcluido (quien
-- propuso). esEscalamiento se conserva por compatibilidad de los consumidores y es siempre 0. Solo tablas base.
CREATE OR ALTER FUNCTION [dbo].[ufn_revision_cancelacion_resolutores] (@idEstudianteGrupo UNIQUEIDENTIFIER, @idUsuarioExcluido UNIQUEIDENTIFIER)
RETURNS TABLE
AS
RETURN
(
    WITH vigentes AS (
        SELECT DISTINCT idPrograma = pe.programa, eg.estudiante
        FROM dbo.EstudianteGrupo eg
        INNER JOIN dbo.Grupo g ON g.id = eg.grupo
        INNER JOIN dbo.PeriodoAcademico pa ON pa.id = g.periodoAcademico
        INNER JOIN dbo.AsignaturaPlanEstudio ape ON ape.asignatura = g.asignatura
        INNER JOIN dbo.SemestrePlanEstudio spe ON spe.id = ape.semestrePlanEstudio
        INNER JOIN dbo.PlanEstudio pe ON pe.id = spe.planEstudio
        CROSS APPLY (SELECT zona = COALESCE((SELECT TOP 1 valor FROM dbo.CatalogoParametro
                                             WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1),
                                            'SA Pacific Standard Time')) z
        WHERE eg.id = @idEstudianteGrupo
          AND CAST(ape.fechaVinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) <= pa.fechaFin
          AND (ape.fechaDesvinculacionUtc IS NULL
               OR CAST(ape.fechaDesvinculacionUtc AT TIME ZONE 'UTC' AT TIME ZONE z.zona AS DATE) >= pa.fechaInicio)
    ),
    competentes AS (
        SELECT idPrograma = p.id, idFacultad = p.facultad, idCoordinador = p.coordinador
        FROM vigentes v
        INNER JOIN dbo.EstudiantePrograma ep ON ep.estudiante = v.estudiante AND ep.programa = v.idPrograma
        INNER JOIN dbo.Programa p ON p.id = v.idPrograma AND p.estado = 1
    ),
    coordinadores AS (
        SELECT DISTINCT idUsuario = u.id, codigoPerfil = CAST(N'COORDINADOR' AS NVARCHAR(20)), c.idPrograma, c.idFacultad, esEscalamiento = CAST(0 AS BIT)
        FROM competentes c
        INNER JOIN dbo.Coordinador co ON co.id = c.idCoordinador AND co.estado = 1
        INNER JOIN dbo.Usuario u ON u.id = co.usuario AND u.estado = 1
        WHERE (@idUsuarioExcluido IS NULL OR u.id <> @idUsuarioExcluido)
    )
    SELECT idUsuario, codigoPerfil, idPrograma, idFacultad, esEscalamiento FROM coordinadores
);
GO
GO
-- >>> schema/functions/ufn_sesion_inicio_ya_paso.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E H-02 (paquete B): 1 si el inicio de una sesion ya paso (inicio <= ahora), 0 si aun no empieza, NULL si no se puede decidir.
-- Una sesion con procedencia UTC_V2 guarda instantes UTC y se compara con SYSUTCDATETIME(). Una sesion v1 (procedencia NULL) guarda
-- la hora local de la institucion sin zona y se compara con la hora actual en TIEMPO/ZONA_HORARIA_SQLSERVER. Fail-closed: una zona
-- ausente o desconocida (solo necesaria para v1) o un inicio NULL devuelven NULL. Sin acceso a tablas de negocio.
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_inicio_ya_paso]
(
    @fechaHoraInicio     DATETIME2,
    @procedenciaTemporal NVARCHAR(24)
)
RETURNS BIT
AS
BEGIN
    DECLARE @zonaHoraria SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @ahora       DATETIME2 = SYSUTCDATETIME();

    IF @fechaHoraInicio IS NULL
        RETURN NULL;

    IF @procedenciaTemporal IS NOT NULL
        RETURN IIF(@fechaHoraInicio <= @ahora, 1, 0);

    IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        RETURN NULL;

    RETURN IIF(@fechaHoraInicio <= CAST(@ahora AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2), 1, 0);
END;
GO
GO
-- >>> schema/functions/ufn_sesion_tiene_asistencia.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E H-46 (paquete G): 1 si la sesion ya tiene asistencia registrada o una toma (aunque no tenga lecturas), 0 si no, 0 para una sesion
-- inexistente o NULL. Es LA regla que impide cancelar una sesion (usp_cancelar_sesion, usp_cancelar_sesion_coordinador: SES_012 o SES_016
-- segun la ventana de registro) y la bandera uv_sesion_estado.tieneAsistencia que consume el Frontend para no ofrecer "Cancelar sesion".
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_tiene_asistencia]
(
    @idSesion UNIQUEIDENTIFIER
)
RETURNS BIT
AS
BEGIN
    RETURN CAST(IIF(EXISTS (SELECT 1 FROM dbo.Asistencia a WHERE a.sesion = @idSesion)
                    OR EXISTS (SELECT 1 FROM dbo.TomaAsistencia t WHERE t.sesion = @idSesion), 1, 0) AS BIT);
END;
GO
GO
-- >>> schema/functions/ufn_umbral_alerta_inasistencia.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 C.1 (CONTRACT §2.3, O-1): umbral vigente de un tipo de alerta de inasistencia. Solo lee tablas base (las funciones se
-- despliegan antes que las vistas). Misma regla que ufn_obtener_parametro (valor, si no valorDefecto); NULL si falta o no es numerico.
CREATE OR ALTER FUNCTION [dbo].[ufn_umbral_alerta_inasistencia] (@idTipoAlerta UNIQUEIDENTIFIER)
RETURNS DECIMAL(5,2)
AS
BEGIN
    RETURN (
        SELECT TOP 1 TRY_CAST(NULLIF(TRIM(CAST(ISNULL(p.valor, p.valorDefecto) AS NVARCHAR(50))), N'') AS DECIMAL(5,2))
        FROM dbo.TipoAlertaInasistencia t
        INNER JOIN dbo.CatalogoParametro p ON p.grupo = t.grupoParametroUmbral AND p.clave = t.claveParametroUmbral AND p.estaActivo = 1
        WHERE t.id = @idTipoAlerta
    );
END;
GO
GO
-- >>> schema/functions/ufn_usuario_tiene_roles_activos.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- Devuelve 1 si el usuario conserva al menos un rol activo (uv_usuario_perfil.estado = 1), 0 en caso contrario.
-- Un rol con estado propio inactivo (HU121/HU122: Coordinador.estado = 0) no figura en uv_usuario_perfil.
-- Determinista sobre vistas. La extension por estado de otros roles (p. ej. Docente) se hace en la vista.
CREATE OR ALTER FUNCTION [dbo].[ufn_usuario_tiene_roles_activos]
(
    @idUsuario UNIQUEIDENTIFIER
)
RETURNS BIT
AS
BEGIN
    RETURN IIF(
        @idUsuario IS NOT NULL
        AND EXISTS (SELECT 1 FROM dbo.uv_usuario_perfil WHERE idUsuario = @idUsuario AND estado = 1),
        1, 0);
END;
GO
GO
-- >>> schema/functions/ufn_validar_valor_parametro.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- ufn_validar_valor_parametro (CULM-001 D.3, CONTRACT v2 §4.2, OBS-3)
--
-- Valida el valor propuesto de un parametro editable. Devuelve NULL si cumple o el codigo del mensaje de rechazo:
--   PRM_006  hay lista de valores permitidos y el valor no pertenece a ella (pertenencia exacta, sensible a mayusculas);
--   PRM_004  el tipo del parametro esta en PARAMETROS/TIPOS_NUMERICOS y el valor no es numerico, o esta ademas en
--            PARAMETROS/TIPOS_ENTEROS y tiene parte decimal; o el valor esta vacio o supera 4000 caracteres;
--   PRM_005  numerico fuera del rango [@min, @max] (limites inclusivos; un limite NULL no restringe).
-- Sin ramas por literales de tipo: los tipos numericos y enteros se leen del catalogo de parametros.
-- ============================================================================
CREATE OR ALTER FUNCTION [dbo].[ufn_validar_valor_parametro]
(
    @tipoDato    VARCHAR(20),
    @valor       NVARCHAR(4000),
    @min         DECIMAL(19,4),
    @max         DECIMAL(19,4),
    @permitidos  NVARCHAR(500)
)
RETURNS VARCHAR(20)
AS
BEGIN
    DECLARE @valorLimpio NVARCHAR(4000) = TRIM(@valor);
    DECLARE @numero      DECIMAL(19,4);
    DECLARE @esNumerico  BIT = IIF(EXISTS (SELECT 1 FROM STRING_SPLIT(dbo.ufn_obtener_parametro('PARAMETROS', 'TIPOS_NUMERICOS'), ',') t
                                           WHERE TRIM(t.value) = @tipoDato), 1, 0);
    DECLARE @esEntero    BIT = IIF(EXISTS (SELECT 1 FROM STRING_SPLIT(dbo.ufn_obtener_parametro('PARAMETROS', 'TIPOS_ENTEROS'), ',') t
                                           WHERE TRIM(t.value) = @tipoDato), 1, 0);

    -- (3) Longitud 1-4000 para cualquier tipo
    IF @valorLimpio IS NULL OR LEN(@valorLimpio) < 1 OR LEN(@valorLimpio) > 4000
        RETURN 'PRM_004';

    -- (1) Lista de valores permitidos: pertenencia exacta
    IF @permitidos IS NOT NULL AND LEN(TRIM(@permitidos)) > 0
    BEGIN
        IF EXISTS (SELECT 1 FROM STRING_SPLIT(@permitidos, ',') p WHERE TRIM(p.value) COLLATE Latin1_General_BIN2 = @valorLimpio COLLATE Latin1_General_BIN2)
            RETURN NULL;
        RETURN 'PRM_006';
    END

    -- (2) Tipos numericos: numero valido, entero si corresponde y dentro del rango
    IF @esNumerico = 1
    BEGIN
        IF @valorLimpio LIKE N'%[^0-9.+-]%'
            RETURN 'PRM_004';
        SET @numero = TRY_CONVERT(DECIMAL(19,4), @valorLimpio);
        IF @numero IS NULL
            RETURN 'PRM_004';
        IF @esEntero = 1 AND @numero <> FLOOR(@numero)
            RETURN 'PRM_004';
        IF (@min IS NOT NULL AND @numero < @min) OR (@max IS NOT NULL AND @numero > @max)
            RETURN 'PRM_005';
    END

    RETURN NULL;
END;
GO
GO
-- >>> schema/views/uv_administrador.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_administrador]
AS
SELECT		a.id,
			idUsuario = u.id,
			idTipoIdentificacionUsuario = u.idTipoIdentificacion,
			TipoIdentificacionUsuario = u.TipoIdentificacion,
			nombreTipoIdentificacionUsuario = u.nombreTipoIdentificacion,
			numeroIdentificacionUsuario = u.numeroIdentificacion,
			primerApellidoUsuario = u.primerApellido,
			segundoApellidoUsuario = u.segundoApellido,
			primerNombreUsuario = u.primerNombre,
			segundoNombreUsuario = u.segundoNombre,
			nombreCompletoUsuario = u.nombreCompleto,
			correoUsuario = u.correo,
			correoConfirmadoUsuario = u.correoConfirmado,
			correoConfirmadoTextoUsuario = u.correoConfirmadoTexto,
			estaActivoUsuario = u.estaActivoUsuario,
			estaActivoTextoUsuario = u.estaActivoTextoUsuario,

			idInstitucion = i.id,
			nombreInstitucion = i.nombre,
			estaActivaInstitucion = i.estaActivaInstitucion,
			estaActivoTextoInstitucion = i.estaActivaTextoInstitucion,

			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			nivelAccesoPerfil = p.nivel_acceso,
			estaActivoAdministrador = IIF(u.estaActivoUsuario = 0 OR i.estaActivaInstitucion = 0, 0, 1),
			estaActivoTextoAdministrador = IIF(u.estaActivoUsuario = 0 OR i.estaActivaInstitucion = 0, 'NO', 'SI'),
			justificacionEstado =	CASE
										WHEN u.estaActivoUsuario = 0 THEN CONCAT('Perfil ', p.nombre, ' inactivo porque usuario est? inactivo.')
										WHEN i.estaActivaInstitucion = 0 THEN CONCAT('Perfil ', p.nombre, ' inactivo porque instituci?n est? inactivd.')
										ELSE CONCAT('Perfil ', p.nombre, ' activo.')
									END
FROM		Administrador a
INNER JOIN	uv_usuario u
ON			a.usuario = u.id
INNER JOIN	uv_institucion i
ON			a.institucion = i.id,
			(SELECT TOP 1 id, codigo, nombre, nivel_acceso FROM uv_perfil WHERE codigo = 'AD') p
GO
GO
-- >>> schema/views/uv_alerta_inasistencia.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 C.1 (CONTRACT §2.4): una fila por alerta de inasistencia, con el contexto de la matricula y del grupo.
-- Los ids de usuario sirven al ambito dentro de los SP; los SP de consulta del estudiante no los devuelven.
CREATE OR ALTER VIEW [dbo].[uv_alerta_inasistencia]
AS
SELECT  id = a.id,
        idEstudianteGrupo = a.estudianteGrupo,
        idEstudiante = eg.estudiante,
        idUsuarioEstudiante = ue.id,
        nombreCompletoEstudiante = CONCAT(LTRIM(RTRIM(CONCAT(ue.primerNombre, N' ', ue.segundoNombre))), N' ', LTRIM(RTRIM(CONCAT(ue.primerApellido, N' ', ue.segundoApellido)))),
        idGrupo = g.id,
        codigoGrupo = g.codigo,
        nombreGrupo = g.nombre,
        idAsignatura = asig.id,
        nombreAsignatura = asig.nombre,
        idPeriodoAcademico = g.periodoAcademico,
        idDocenteTitular = g.docente,
        idUsuarioDocenteTitular = d.usuario,
        codigoEstadoMatricula = ee.codigo,
        idTipo = t.id,
        codigoTipo = t.codigo,
        nombreTipo = t.nombre,
        nivel = t.nivel,
        codigoMensajeUsuario = t.codigoMensajeUsuario,
        idEstado = es.id,
        codigoEstado = es.codigo,
        estaVigente = es.estaVigente,
        porcentajeCruce = a.porcentajeCruce,
        umbralCruce = a.umbralCruce,
        horasFaltaCruce = a.horasFaltaCruce,
        horasDictadasCruce = a.horasDictadasCruce,
        fechaCruceUtc = a.fechaCruceUtc,
        porcentajeUltimaEvaluacion = a.porcentajeUltimaEvaluacion,
        fechaUltimaEvaluacionUtc = a.fechaUltimaEvaluacionUtc,
        fechaLecturaUtc = a.fechaLecturaUtc,
        estaLeida = CAST(IIF(a.fechaLecturaUtc IS NULL, 0, 1) AS BIT)
FROM    dbo.AlertaInasistencia a
INNER JOIN dbo.EstudianteGrupo eg ON eg.id = a.estudianteGrupo
INNER JOIN dbo.EstadoEstudianteGrupo ee ON ee.id = eg.estado
INNER JOIN dbo.Estudiante e ON e.id = eg.estudiante
INNER JOIN dbo.Usuario ue ON ue.id = e.usuario
INNER JOIN dbo.Grupo g ON g.id = eg.grupo
INNER JOIN dbo.Asignatura asig ON asig.id = g.asignatura
INNER JOIN dbo.Docente d ON d.id = g.docente
INNER JOIN dbo.TipoAlertaInasistencia t ON t.id = a.tipo
INNER JOIN dbo.EstadoAlertaInasistencia es ON es.id = a.estado;
GO
GO
-- >>> schema/views/uv_area.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_area]
AS
SELECT  id,
		nombre,
		codigo,
		estaActivaArea = estado,
		estaActivaTextoArea = IIF(estado = 1, 'SI', 'NO')
FROM	Area
GO
GO
-- >>> schema/views/uv_asignatura.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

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
GO
-- >>> schema/views/uv_asistencia_sesion_horas.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5, DEC-024, NB-9) + PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md
-- §A.5-§A.6; reemplaza el reparto 1/n de DEC-012): una fila por cabecera Asistencia con los minutos y horas de la sesion por
-- tramos entre puntos de control (uv_asistencia_tramo) y el estado consolidado. Las 14 columnas anteriores conservan nombre,
-- orden y tipo; las nuevas van al final.
--   minutosSesion = DATEDIFF(MINUTE, inicio, fin) (0 si fin <= inicio), el mismo criterio de ufn_horas_sesion.
--   minutosAsistidos / minutosFalta / minutosExcusa = suma de los tramos PRESENTE / AUSENTE / EXCUSADO (0 si la sesion esta
--   cancelada o no tiene tomas); minutosSinRegistro = minutosSesion - las tres.
--   horasX = CAST(minutosX AS DECIMAL(12,6)) / 60 (redondeo a 6 decimales, como ufn_horas_sesion); horasSinRegistro =
--   horasSesion - las otras tres (0 si minutosSinRegistro = 0), para que las cuatro sumen exactamente horasSesion.
--   codigoRazonCausaConsolidado: por minutos (SJC si hay falta, si no EX si hay excusa, si no AN si hay asistencia) cuando la
--   sesion no esta cancelada y tiene minutos; si eso da NULL, por marcas como antes (SJC > EX > AN).
--   esParcial = asistencia y falta en minutos. tieneFaltaSinJustaCausa = minutosFalta > 0 (por marcas si la sesion esta cancelada
--   o no tiene minutos). tomasAusentes = marcas SJC; tomasSinRegistro = tomas sin marca AN, SJC ni EX.
--   codigoEstadoSesionEstudiante (enum EstadoAsistenciaSesion): NO_DISPONIBLE si esta cancelada; PRESENTE si asistio todos los
--   minutos; AUSENTE si no asistio y tiene falta; JUSTIFICADA si solo tiene excusa; PARCIAL si asistio una parte; si no
--   NO_DISPONIBLE. Literales de RazonCausa de catalogo cerrado ([SUPUESTO-B-03]).
CREATE OR ALTER VIEW [dbo].[uv_asistencia_sesion_horas]
AS
SELECT  idAsistencia = a.id,
        idEstudianteGrupo = a.estudianteGrupo,
        idSesion = a.sesion,
        idGrupo = s.grupo,
        totalTomasSesion = n.totalTomas,
        tomasConRegistro = ISNULL(d.conRegistro, 0),
        horasSesion = h.horasSesion,
        horasAsistidas = hm.horasAsistidas,
        horasFalta = hm.horasFalta,
        horasExcusa = hm.horasExcusa,
        horasSinRegistro = CAST(IIF(m.minSinRegistro = 0, 0, h.horasSesion - hm.horasAsistidas - hm.horasFalta - hm.horasExcusa) AS DECIMAL(12,6)),
        codigoRazonCausaConsolidado = CAST(COALESCE(
                                        CASE WHEN x.porMinutos = 1 AND m.minFalta > 0 THEN N'SJC'
                                             WHEN x.porMinutos = 1 AND m.minExcusa > 0 THEN N'EX'
                                             WHEN x.porMinutos = 1 AND m.minAsistidos > 0 THEN N'AN' END,
                                        CASE WHEN ISNULL(d.nSJC, 0) > 0 THEN N'SJC'
                                             WHEN ISNULL(d.nEX, 0) > 0 THEN N'EX'
                                             WHEN ISNULL(d.nAN, 0) > 0 THEN N'AN' END) AS NVARCHAR(10)),
        esParcial = CAST(IIF(m.minAsistidos > 0 AND m.minFalta > 0, 1, 0) AS BIT),
        tieneFaltaSinJustaCausa = CAST(IIF(IIF(x.porMinutos = 1, m.minFalta, ISNULL(d.nFalta, 0)) > 0, 1, 0) AS BIT),
        minutosSesion = ms.minSesion,
        minutosAsistidos = m.minAsistidos,
        minutosFalta = m.minFalta,
        minutosExcusa = m.minExcusa,
        minutosSinRegistro = m.minSinRegistro,
        tomasAusentes = ISNULL(d.nSJC, 0),
        tomasSinRegistro = n.totalTomas - ISNULL(d.nAN, 0) - ISNULL(d.nSJC, 0) - ISNULL(d.nEX, 0),
        codigoEstadoSesionEstudiante = CAST(CASE
                WHEN x.cancelada = 1 THEN N'NO_DISPONIBLE'
                WHEN ms.minSesion > 0 AND m.minAsistidos = ms.minSesion THEN N'PRESENTE'
                WHEN m.minAsistidos = 0 AND m.minFalta > 0 THEN N'AUSENTE'
                WHEN m.minAsistidos = 0 AND m.minExcusa > 0 THEN N'JUSTIFICADA'
                WHEN m.minAsistidos > 0 THEN N'PARCIAL'
                ELSE N'NO_DISPONIBLE' END AS NVARCHAR(20))
FROM    dbo.Asistencia a
INNER JOIN dbo.Sesion s
ON      s.id = a.sesion
CROSS APPLY (SELECT horasSesion = dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin)) h
CROSS APPLY (SELECT minSesion = IIF(s.fechaHoraFin > s.fechaHoraInicio, DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin), 0)) ms
CROSS APPLY (SELECT totalTomas = COUNT(1) FROM dbo.TomaAsistencia t WHERE t.sesion = a.sesion) n
CROSS APPLY (SELECT cancelada = CAST(IIF(EXISTS (SELECT 1 FROM dbo.SesionCancelacion sc WHERE sc.sesion = a.sesion), 1, 0) AS BIT)) c
CROSS APPLY (SELECT cancelada = c.cancelada,
                    reparte = CAST(IIF(n.totalTomas > 0 AND c.cancelada = 0, 1, 0) AS BIT),
                    porMinutos = CAST(IIF(c.cancelada = 0 AND ms.minSesion > 0, 1, 0) AS BIT)) x
-- Minutos por clasificacion: JOIN a un agregado por idAsistencia (no OUTER APPLY) para que el optimizador pueda resolver por
-- conjuntos las lecturas masivas (resumenes, KPIs); un filtro por idAsistencia, idEstudianteGrupo o idSesion se empuja por
-- las columnas de agrupacion (idEstudianteGrupo e idSesion son redundantes con idAsistencia: solo sirven para eso). PC BD-4: idGrupo
-- (grupo de la sesion) tambien es redundante; con el, un filtro por grupo (directo o el de uv_resumen_asistencia_estudiante_grupo)
-- llega a Sesion antes de calcular los tramos y solo se leen las cabeceras de ese grupo.
LEFT JOIN (
        SELECT  tr.idAsistencia, tr.idEstudianteGrupo, tr.idSesion, tr.idGrupo,
                minAsistidos = SUM(IIF(tr.codigoClasificacionTramo = N'PRESENTE', tr.minutosTramo, 0)),
                minFalta = SUM(IIF(tr.codigoClasificacionTramo = N'AUSENTE', tr.minutosTramo, 0)),
                minExcusa = SUM(IIF(tr.codigoClasificacionTramo = N'EXCUSADO', tr.minutosTramo, 0))
        FROM    dbo.uv_asistencia_tramo tr
        GROUP BY tr.idAsistencia, tr.idEstudianteGrupo, tr.idSesion, tr.idGrupo
) tr
ON      tr.idAsistencia = a.id AND tr.idEstudianteGrupo = a.estudianteGrupo AND tr.idSesion = a.sesion AND tr.idGrupo = s.grupo AND x.reparte = 1
OUTER APPLY (
        SELECT  conRegistro = COUNT(1),
                nAN = SUM(IIF(rc.codigo = N'AN', 1, 0)),
                nFalta = SUM(IIF(rc.codigo = N'SJC' AND da.asistio = 0, 1, 0)),
                nSJC = SUM(IIF(rc.codigo = N'SJC', 1, 0)),
                nEX = SUM(IIF(rc.codigo = N'EX', 1, 0))
        FROM    dbo.DetalleAsistencia da
        INNER JOIN dbo.RazonCausa rc ON rc.id = da.razonCausa
        WHERE   da.asistencia = a.id
) d
CROSS APPLY (SELECT minAsistidos = ISNULL(tr.minAsistidos, 0),
                    minFalta = ISNULL(tr.minFalta, 0),
                    minExcusa = ISNULL(tr.minExcusa, 0),
                    minSinRegistro = ms.minSesion - ISNULL(tr.minAsistidos, 0) - ISNULL(tr.minFalta, 0) - ISNULL(tr.minExcusa, 0)) m
CROSS APPLY (SELECT horasAsistidas = CAST(CAST(m.minAsistidos AS DECIMAL(12,6)) / 60 AS DECIMAL(12,6)),
                    horasFalta = CAST(CAST(m.minFalta AS DECIMAL(12,6)) / 60 AS DECIMAL(12,6)),
                    horasExcusa = CAST(CAST(m.minExcusa AS DECIMAL(12,6)) / 60 AS DECIMAL(12,6))) hm;
GO
GO
-- >>> schema/views/uv_asistencia_toma_estudiante.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md §B, reclamo por toma): una fila por (cabecera
-- Asistencia, toma de su sesion), incluidas las tomas sin detalle del estudiante. La consume el backend (sesiones de la materia
-- del estudiante): el estado del estudiante en cada toma, los minutos de los tramos vecinos y si la toma se puede reclamar.
--   codigoRazonCausa             marca del estudiante en la toma (NULL = sin registro).
--   codigoEstadoTomaEstudiante   PRESENTE (AN), AUSENTE (SJC), JUSTIFICADA (EX) o SIN_REGISTRO (sin marca u otra razon).
--   idSolicitudRevision / codigoEstadoSolicitud / codigoResultadoAprobacion: la solicitud NO retirada (RECLAMO/ESTADO_RETIRADO)
--   mas reciente de esa toma (NULL si no hay); el resultado de la aprobacion es AN o EX.
--   esReclamable = marca SJC, sin solicitud no retirada de la toma, sesion no cancelada y plazo HU026B vigente
--   (ufn_calcular_fecha_limite_justificacion sobre el fin de la sesion, el mismo criterio de uv_sesion_estudiante_reclamo).
-- Literales de RazonCausa de catalogo cerrado ([SUPUESTO-B-03]).
CREATE OR ALTER VIEW [dbo].[uv_asistencia_toma_estudiante]
AS
SELECT  idAsistencia = a.id,
        idEstudianteGrupo = a.estudianteGrupo,
        idSesion = a.sesion,
        idToma = pc.idToma,
        numeroToma = pc.numero,
        ordenPuntoControl = pc.ordenPuntoControl,
        fechaPuntoControlUtc = pc.fechaPuntoControlUtc,
        codigoRazonCausa = rc.codigo,
        minutosTramoAnterior = pc.minutosTramoAnterior,
        minutosTramoSiguiente = pc.minutosTramoSiguiente,
        idSolicitudRevision = sol.idSolicitud,
        codigoEstadoSolicitud = sol.codigoEstado,
        codigoResultadoAprobacion = sol.codigoResultado,
        esReclamable = CAST(IIF(rc.codigo = N'SJC'
                                AND sol.idSolicitud IS NULL
                                AND pc.estaSesionCancelada = 0
                                AND SYSUTCDATETIME() <= lim.fechaLimiteUtc, 1, 0) AS BIT),
        idEstudiante = eg.estudiante,
        codigoEstadoTomaEstudiante = CAST(CASE rc.codigo WHEN N'AN' THEN N'PRESENTE'
                                                         WHEN N'SJC' THEN N'AUSENTE'
                                                         WHEN N'EX' THEN N'JUSTIFICADA'
                                                         ELSE N'SIN_REGISTRO' END AS NVARCHAR(20))
FROM    dbo.Asistencia a
INNER JOIN dbo.EstudianteGrupo eg
ON      eg.id = a.estudianteGrupo
INNER JOIN dbo.uv_toma_punto_control pc
ON      pc.idSesion = a.sesion
LEFT JOIN dbo.DetalleAsistencia d
ON      d.asistencia = a.id AND d.toma = pc.idToma
LEFT JOIN dbo.RazonCausa rc
ON      rc.id = d.razonCausa
-- PERF-EST-MM: el limite (ufn_calcular_fecha_limite_justificacion_conjunto, misma regla que la escalar) y el codigo RECLAMO/ESTADO_RETIRADO
-- (misma lectura que ufn_obtener_parametro: valor, si no valorDefecto, si no '') se resuelven como conjunto, no por fila.
CROSS APPLY dbo.ufn_calcular_fecha_limite_justificacion_conjunto(pc.fechaHoraFinSesion) lim
CROSS JOIN (
        SELECT  codigoRetirado = CAST(ISNULL((SELECT TOP (1) ISNULL(p.valor, ISNULL(p.valorDefecto, N''))
                                              FROM dbo.uv_parametro p
                                              WHERE p.grupo = 'RECLAMO' AND p.clave = 'ESTADO_RETIRADO'), N'') AS NVARCHAR(5))
) ret
OUTER APPLY (
        SELECT  TOP 1 idSolicitud = sra.id, codigoEstado = e.codigo, codigoResultado = rcr.codigo
        FROM    dbo.SolicitudRevisionAsistencia sra
        INNER JOIN dbo.Estado e ON e.id = sra.estado
        LEFT JOIN dbo.RazonCausa rcr ON rcr.id = sra.razonCausaResolucion
        WHERE   sra.asistencia = a.id AND sra.toma = pc.idToma
          AND   e.codigo <> ret.codigoRetirado
        ORDER BY sra.fecha DESC, sra.id DESC
) sol;
GO
GO
-- >>> schema/views/uv_asistencia_tramo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md §A.2-§A.4): una fila por (cabecera Asistencia,
-- tramo). Una sesion con n tomas tiene n + 1 tramos: [inicio, p1] (borde, lo gobierna la toma 1), [p_k, p_k+1] (internos, los
-- gobiernan sus dos tomas) y [p_n, fin] (borde, lo gobierna la ultima). Vista interna (sin GRANT).
--   codigoRazonCausaInicio / codigoRazonCausaFin: marca del estudiante en la toma de cada extremo (en un borde, las dos son la
--   marca de la toma del borde); NULL = sin detalle.
--   codigoClasificacionTramo (conjunto cerrado), la primera que se cumpla:
--     SIN_REGISTRO si la sesion esta cancelada; AUSENTE si algun extremo es SJC; SIN_REGISTRO si algun extremo no es AN ni EX
--     (sin detalle u otra razon); EXCUSADO si algun extremo es EX; PRESENTE si los dos son AN.
--   idGrupo (BD-4, al final): grupo de la sesion, para que un filtro por grupo llegue a uv_toma_punto_control.
--   Literales de RazonCausa de catalogo cerrado ([SUPUESTO-B-03]). Busca la marca de la toma y la de la anterior en
--   UX_DetalleAsistencia_Asistencia_Toma, sin ventanas por estudiante.
CREATE OR ALTER VIEW [dbo].[uv_asistencia_tramo]
AS
SELECT  idAsistencia = a.id,
        idEstudianteGrupo = a.estudianteGrupo,
        idSesion = a.sesion,
        ordenTramo = x.ordenTramo,
        idTomaInicio = x.idTomaInicio,
        idTomaFin = x.idTomaFin,
        fechaInicioTramoUtc = x.fechaInicioTramoUtc,
        fechaFinTramoUtc = x.fechaFinTramoUtc,
        minutosTramo = x.minutosTramo,
        codigoRazonCausaInicio = x.codigoRazonCausaInicio,
        codigoRazonCausaFin = x.codigoRazonCausaFin,
        codigoClasificacionTramo = CAST(CASE
                WHEN pc.estaSesionCancelada = 1 THEN N'SIN_REGISTRO'
                WHEN N'SJC' IN (x.codigoRazonCausaInicio, x.codigoRazonCausaFin) THEN N'AUSENTE'
                WHEN x.codigoRazonCausaInicio IS NULL OR x.codigoRazonCausaFin IS NULL
                  OR x.codigoRazonCausaInicio NOT IN (N'AN', N'EX') OR x.codigoRazonCausaFin NOT IN (N'AN', N'EX') THEN N'SIN_REGISTRO'
                WHEN N'EX' IN (x.codigoRazonCausaInicio, x.codigoRazonCausaFin) THEN N'EXCUSADO'
                ELSE N'PRESENTE' END AS NVARCHAR(12)),
        idGrupo = pc.idGrupo
FROM    dbo.Asistencia a
INNER JOIN dbo.uv_toma_punto_control pc
ON      pc.idSesion = a.sesion
LEFT JOIN dbo.DetalleAsistencia d
ON      d.asistencia = a.id AND d.toma = pc.idToma
LEFT JOIN dbo.RazonCausa rc
ON      rc.id = d.razonCausa
LEFT JOIN dbo.DetalleAsistencia dp
ON      dp.asistencia = a.id AND dp.toma = pc.idTomaAnterior
LEFT JOIN dbo.RazonCausa rcp
ON      rcp.id = dp.razonCausa
CROSS APPLY (VALUES
        -- tramo que termina en esta toma (borde inicial [inicio, p1] si no hay toma anterior)
        (pc.ordenPuntoControl - 1, pc.idTomaAnterior, pc.idToma, pc.fechaPuntoAnteriorUtc, pc.fechaPuntoControlUtc,
         pc.minutosTramoAnterior, IIF(pc.idTomaAnterior IS NULL, rc.codigo, rcp.codigo), rc.codigo),
        -- borde final [p_n, fin]: solo se conserva en la ultima toma
        (pc.ordenPuntoControl, pc.idToma, NULL, pc.fechaPuntoControlUtc, pc.fechaHoraFinSesion,
         pc.minutosTramoSiguiente, rc.codigo, rc.codigo)
     ) x (ordenTramo, idTomaInicio, idTomaFin, fechaInicioTramoUtc, fechaFinTramoUtc, minutosTramo, codigoRazonCausaInicio, codigoRazonCausaFin)
WHERE   x.ordenTramo < pc.ordenPuntoControl OR pc.esUltimoPunto = 1;
GO
GO
-- >>> schema/views/uv_auditoria_evento.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- uv_auditoria_evento (HU172): vista base de solo lectura sobre dbo.AuditoriaEvento (tabla inmutable por contrato,
-- DB_BASELINE_CONTRACT). Agrega el nombre del usuario que actuo (actorId es el Usuario.id en texto cuando actorType =
-- USER) y marca las acciones relacionadas con la asistencia (registro, revisiones, sesiones, retiro y cierre masivo).
-- Sin filtro de autorizacion: solo la lee usp_consultar_auditoria_eventos_paginado, que exige perfil ADMINISTRADOR.
CREATE OR ALTER VIEW [dbo].[uv_auditoria_evento]
AS
SELECT  ae.id,
        ae.occurredAt,
        ae.actorId,
        ae.actorType,
        nombreActor = u.nombreCompleto,
        ae.action,
        ae.resourceType,
        ae.resourceId,
        ae.result,
        ae.correlationId,
        ae.httpMethod,
        ae.path,
        ae.httpStatus,
        ae.clientIp,
        ae.errorCode,
        ae.metadata,
        esAccionAsistencia = IIF(ae.action IN (
                                    'REGISTRAR_ASISTENCIA', 'REGISTRAR_ASISTENCIAS_SESION',
                                    'SOLICITAR_REVISION_ASISTENCIA', 'RESOLVER_SOLICITUD_REVISION_ASISTENCIA',
                                    'CREAR_SESION', 'GENERAR_SESIONES_GRUPO', 'CERRAR_SESION',
                                    'RETIRO_ESTUDIANTE_GRUPO', 'CIERRE_MASIVO_PERIODO'), 1, 0)
FROM    dbo.AuditoriaEvento ae
LEFT JOIN dbo.uv_usuario u
ON      u.id = TRY_CAST(ae.actorId AS UNIQUEIDENTIFIER);
GO
GO
-- >>> schema/views/uv_carga_dia_festivo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.1 (CONTRACT §2.5): bitacora de cargas de festivos; esUltimaCargaAnio = 1 en la carga mas reciente del anio.
CREATE OR ALTER VIEW [dbo].[uv_carga_dia_festivo]
AS
SELECT  id = c.id,
        anio = c.anio,
        fuente = c.fuente,
        totalFestivos = c.totalFestivos,
        festivosInsertados = c.festivosInsertados,
        festivosActualizados = c.festivosActualizados,
        festivosDesactivados = c.festivosDesactivados,
        diferenciasCalculoLocal = c.diferenciasCalculoLocal,
        idUsuarioEjecutor = c.usuarioEjecutor,
        fechaCargaUtc = c.fechaCargaUtc,
        idCorrelacion = c.idCorrelacion,
        esUltimaCargaAnio = CAST(IIF(ROW_NUMBER() OVER (PARTITION BY c.anio ORDER BY c.fechaCargaUtc DESC, c.id DESC) = 1, 1, 0) AS BIT)
FROM    dbo.CargaDiaFestivo c;
GO
GO
-- >>> schema/views/uv_coordinador.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW	[dbo].[uv_coordinador]
AS
SELECT		ci.id,
			ci.idUsuario,
			ci.numeroIdentificacion,
			ci.nombreCompleto,
			ci.estaActivoUsuario,

			idPrograma = pr.id,
			nombrePrograma = pr.nombrePrograma,

			-- HU121/HU122 (D2): un coordinador sin programa conserva su facultad (Coordinador.facultad)
			idFacultad = fa.id,
			nombreFacultad = fa.nombreFacultad,
			idInstitucion = fa.idInstitucion,
			nombreInstitucion = fa.nombreInstitucion,

			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,

			estaActivoCoordinador = IIF(ci.estaActivoUsuario = 1 AND ci.estaActivoRolCoordinador = 1 AND (pr.id IS NULL OR pr.estaActivoPrograma = 1), 1, 0),
			estaActivoTextoCoordinador = IIF(ci.estaActivoUsuario = 1 AND ci.estaActivoRolCoordinador = 1 AND (pr.id IS NULL OR pr.estaActivoPrograma = 1), 'SI', 'NO'),

			-- HU121/HU122: datos editables y estado del rol
			ci.primerNombre,
			ci.segundoNombre,
			ci.primerApellido,
			ci.segundoApellido,
			ci.correo,
			ci.estaActivoRolCoordinador

FROM		uv_coordinador_identidad ci
LEFT JOIN	uv_programa pr
ON			ci.id = pr.idCoordinador
LEFT JOIN	uv_facultad fa
ON			fa.id = COALESCE(pr.idFacultad, ci.idFacultadCoordinador)
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'CD') p
GO
GO
-- >>> schema/views/uv_cumplimiento_sesion_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU065: una fila por sesion con su estado de cumplimiento (D4, D7). Consume uv_sesion_v2 (procedencia temporal) y
-- uv_grupo_programa; no altera las vistas congeladas.
-- CULM-001 B.1 (CONTRACT §2.6): una sesion cancelada (dbo.SesionCancelacion, por el docente o por festivo) sale de la
-- vista y con ello de sesionesProgramadas, vencidas, ejecutadas, cumplimiento, progreso de calendario y tendencia.
-- Columnas sin cambio.
-- CULM-001 B.2 (CONTRACT §2.6, [SUPUESTO-B-06]): tieneRegistroAsistencia = existe Asistencia O existe TomaAsistencia (una toma
-- QR abierta y cerrada sin lecturas cuenta como sesion ejecutada); columnas nuevas totalTomas y horasSesion.
-- CULM-001 B2NM: sin idPrograma (1 fila por sesion); el programa se resuelve con EXISTS uv_grupo_programa.
-- ATA D2 (ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS B): columna nueva AL FINAL cuentaParaPeriodo = 1 si la sesion no es una solicitud de sesion
-- extraordinaria pendiente ni rechazada (EstadoSolicitudSesion.esAprobada = 0: sin literales de catalogo). Sin solicitud (generadas y
-- manuales anteriores a DEC-065) o aprobada cuenta. Las canceladas ya salen de la vista. Es el denominador de la pérdida (horas del periodo).
CREATE OR ALTER VIEW [dbo].[uv_cumplimiento_sesion_grupo]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        idPeriodoAcademico = g.idPeriodoAcademico,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        estaVencida = CAST(IIF(s.procedenciaTemporal IS NOT NULL AND s.fechaHoraFin <= SYSUTCDATETIME(), 1, 0) AS BIT),
        procedenciaIndeterminada = CAST(IIF(s.procedenciaTemporal IS NULL, 1, 0) AS BIT),
        tieneRegistroAsistencia = CAST(IIF(EXISTS (SELECT 1 FROM dbo.uv_asistencia a WHERE a.idSesion = s.id)
                                           OR EXISTS (SELECT 1 FROM dbo.TomaAsistencia t WHERE t.sesion = s.id), 1, 0) AS BIT),
        totalTomas = (SELECT COUNT(1) FROM dbo.TomaAsistencia t WHERE t.sesion = s.id),
        horasSesion = dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin),
        cuentaParaPeriodo = CAST(IIF(esol.id IS NULL OR esol.esAprobada = 1, 1, 0) AS BIT)
FROM    dbo.uv_sesion_v2 s
INNER JOIN dbo.uv_grupo g
ON      g.id = s.idGrupo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
WHERE   NOT EXISTS (SELECT 1 FROM dbo.SesionCancelacion sc WHERE sc.sesion = s.id)
GO
GO
-- >>> schema/views/uv_decano.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW [dbo].[uv_decano]
AS
SELECT		di.id,
			di.idUsuario,
			di.numeroIdentificacion,
			di.nombreCompleto,
			di.estaActivoUsuario,			
			idInstitucion = f.idInstitucion,
			nombreInstitucion = f.nombreInstitucion,
			idFacultad = f.id,
			nombreFacultad = f.nombreFacultad,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			-- CULM-001 A.2-8 (A2-C5): el estado propio del rol (Decano.estado) tambien cuenta.
			estaActivoDecano = IIF(di.estaActivoUsuario = 1 AND d.estado = 1 AND (f.id IS NULL OR f.estaActivaFacultad = 1), 1, 0),
			estaActivoTextoDecano = IIF(di.estaActivoUsuario = 1 AND d.estado = 1 AND (f.id IS NULL OR f.estaActivaFacultad = 1), 'SI', 'NO'),
			-- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
			di.primerNombre,
			di.segundoNombre,
			di.primerApellido,
			di.segundoApellido,
			-- Correo y tipo de documento (codigo corto), al final para no mover las columnas previas
			di.correo,
			di.TipoIdentificacion

FROM		uv_decano_identidad di
INNER JOIN	Decano d
ON			d.id = di.id
LEFT JOIN   uv_facultad f 
ON			di.id = f.idDecano
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'DE') p
GO
GO
-- >>> schema/views/uv_detalle_asistencia_v2.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5, DEC-011, DEC-012): detalle de asistencia por toma. Mismas columnas de uv_detalle_asistencia
-- (congelada, intacta) + la toma, la sesion, la matricula, el modo, las horas que vale la toma (0 si la sesion esta
-- cancelada), quien registro (registradoPorEstudiante) y cuando (fechaRegistroUtc).
-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md): horasToma (1/n) queda OBSOLETO (expand &
-- contract); se conserva por compatibilidad y ningun calculo de horas debe usarlo (ver uv_asistencia_sesion_horas).
CREATE OR ALTER VIEW [dbo].[uv_detalle_asistencia_v2]
AS
SELECT  id = da.id,
        codigo = da.codigo,
        idAsistencia = a.id,
        asistio = da.asistio,
        idRazonCausa = rc.id,
        nombreRazonCausa = rc.nombre,
        codigoRazonCausa = rc.codigo,
        fechaHoraInicio = da.fechaHoraInicio,
        fechaHoraFin = da.fechaHoraFin,
        idToma = t.id,
        numeroToma = t.numero,
        idSesion = a.sesion,
        idEstudianteGrupo = a.estudianteGrupo,
        idModoToma = m.id,
        codigoModoToma = m.codigo,
        horasToma = CAST(IIF(sc.sesion IS NULL AND n.totalTomas > 0, dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin) / n.totalTomas, 0) AS DECIMAL(12,6)),
        registradoPorEstudiante = da.registradoPorEstudiante,
        fechaRegistroUtc = da.fechaRegistroUtc,
        estaSesionCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT)
FROM    dbo.DetalleAsistencia da
INNER JOIN dbo.Asistencia a
ON      a.id = da.asistencia
INNER JOIN dbo.uv_razon_causa rc
ON      rc.id = da.razonCausa
INNER JOIN dbo.TomaAsistencia t
ON      t.id = da.toma
INNER JOIN dbo.ModoTomaAsistencia m
ON      m.id = t.modo
INNER JOIN dbo.Sesion s
ON      s.id = a.sesion
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = a.sesion
CROSS APPLY (SELECT totalTomas = COUNT(1) FROM dbo.TomaAsistencia t2 WHERE t2.sesion = t.sesion) n;
GO
GO
-- >>> schema/views/uv_docente.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B2NM: programa y plan desde uv_grupo_programa. Grano 1 por (docente, grupo, programa del grupo).
CREATE OR ALTER    VIEW	[dbo].[uv_docente]
AS
SELECT		di.id,
			di.idUsuario,
			di.numeroIdentificacion,
			di.nombreCompleto,
			di.estaActivoUsuario,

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

			estaActivoDocente = IIF(di.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 1, 0),
			estaActivoTextoDocente = IIF(di.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1, 'SI', 'NO')

FROM		uv_docente_identidad di
INNER JOIN	uv_grupo g
ON			di.id = g.idDocente
INNER JOIN	uv_asignatura a
ON			g.idAsignatura = a.id
INNER JOIN	uv_grupo_programa gp
ON			gp.idGrupo = g.id
INNER JOIN	uv_programa pr
ON			gp.idPrograma = pr.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'DO') p
GO
GO
-- >>> schema/views/uv_docente_programa.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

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
GO
-- >>> schema/views/uv_estadistica_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_estadistica_grupo]
AS
SELECT			g.id,
				cupoMaximoConfigurado = g.cantidadEstudiantes,
				totalMatriculadosGrupo = ISNULL(eg.totalMatriculados, 0),
				cantidadCanceladoPorVoluntadPropia = ISNULL(cvp.canceladaPorVoluntadPropia, 0),
				cantidadActivos = ISNULL(a.activo, 0),
				cantidadCanceladoPorInasistencia = ISNULL(ci.canceladoInasistenticia, 0),
				cantidadFinalizados = ISNULL(f.finalizado, 0)
FROM			Grupo g
LEFT OUTER JOIN	(
					SELECT		eg.grupo, totalMatriculados = COUNT(1)
					FROM		EstudianteGrupo eg
					GROUP BY	eg.grupo
				) eg
ON				g.id = eg.grupo
LEFT OUTER JOIN	(
					SELECT		eg.grupo, canceladaPorVoluntadPropia = COUNT(1)
					FROM		EstudianteGrupo eg
					INNER JOIN	EstadoEstudianteGrupo e
					ON			eg.estado = e.id
					WHERE		e.codigo = 'CVP'
					GROUP BY	eg.grupo
				) cvp
ON				g.id = cvp.grupo
LEFT OUTER JOIN	(
					SELECT		eg.grupo, activo = COUNT(1)
					FROM		EstudianteGrupo eg
					INNER JOIN	EstadoEstudianteGrupo e
					ON			eg.estado = e.id
					WHERE		e.codigo = 'A'
					GROUP BY	eg.grupo
				) a
ON				g.id = a.grupo
LEFT OUTER JOIN	(
					SELECT		eg.grupo, canceladoInasistenticia = COUNT(1)
					FROM		EstudianteGrupo eg
					INNER JOIN	EstadoEstudianteGrupo e
					ON			eg.estado = e.id
					WHERE		e.codigo = 'CI'
					GROUP BY	eg.grupo
				) ci
ON				g.id = ci.grupo
LEFT OUTER JOIN	(
					SELECT		eg.grupo, finalizado = COUNT(1)
					FROM		EstudianteGrupo eg
					INNER JOIN	EstadoEstudianteGrupo e
					ON			eg.estado = e.id
					WHERE		e.codigo = 'F'
					GROUP BY	eg.grupo
				) f
ON				g.id = f.grupo
GO
GO
-- >>> schema/views/uv_estudiante.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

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
GO
-- >>> schema/views/uv_facultad.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW [dbo].[uv_facultad]
AS
SELECT		f.id,
			nombreFacultad = f.nombre,	
			idInstitucion = i.id,
			nombreInstitucion = i.nombre,
			idDecano = di.id,
			nombreCompletoDecano = di.nombreCompleto,
			estaActivaFacultad = f.estado,
			estaActivaTextoFacultad = IIF(f.estado = 1, 'SI', 'NO')

FROM		Facultad f
INNER JOIN	uv_institucion i 
ON			f.institucion = i.id
LEFT JOIN	uv_decano_identidad di 
ON			f.decano = di.id
GO
GO
-- >>> schema/views/uv_faltantes_toma.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5, HU175, DEC-013): faltantes de una toma = matriculas ACTIVAS (codigoEstadoEstudiante = A) del
-- grupo sin presencia en la toma: sin detalle (tieneRegistro = 0) o con SJC. Excluye a quien tiene AN o EX en la toma.
--   fueMarcadoAlCerrar = 1 si el SJC lo inserto el cierre de la toma (usp_cerrar_toma_asistencia / usp_cerrar_tomas_vencidas
--   registran el SJC con fechaRegistroUtc = fechaCierreUtc de la toma y registradoPorEstudiante = 0); si el docente lo
--   corrige despues, deja de serlo.
CREATE OR ALTER VIEW [dbo].[uv_faltantes_toma]
AS
SELECT  idToma = t.id,
        idSesion = t.sesion,
        idGrupo = s.grupo,
        numeroToma = t.numero,
        idEstudianteGrupo = eg.id,
        idEstudiante = eg.idEstudiante,
        nombreCompletoEstudiante = eg.nombreCompletoEstudiante,
        tieneRegistro = CAST(IIF(d.id IS NULL, 0, 1) AS BIT),
        idDetalleAsistencia = d.id,
        codigoRazonCausa = rc.codigo,
        fueMarcadoAlCerrar = CAST(IIF(d.id IS NOT NULL AND rc.codigo = N'SJC' AND d.registradoPorEstudiante = 0
                                      AND t.fechaCierreUtc IS NOT NULL AND d.fechaRegistroUtc = t.fechaCierreUtc, 1, 0) AS BIT)
FROM    dbo.TomaAsistencia t
INNER JOIN dbo.Sesion s
ON      s.id = t.sesion
INNER JOIN dbo.uv_estudiante_grupo eg
ON      eg.idGrupo = s.grupo
AND     eg.codigoEstadoEstudiante = N'A'
OUTER APPLY (
        SELECT  TOP 1 da.id, da.razonCausa, da.registradoPorEstudiante, da.fechaRegistroUtc
        FROM    dbo.Asistencia a
        INNER JOIN dbo.DetalleAsistencia da ON da.asistencia = a.id AND da.toma = t.id
        WHERE   a.estudianteGrupo = eg.id AND a.sesion = t.sesion
) d
LEFT JOIN dbo.RazonCausa rc
ON      rc.id = d.razonCausa
WHERE   d.id IS NULL OR rc.codigo NOT IN (N'AN', N'EX');
GO
GO
-- >>> schema/views/uv_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW [dbo].[uv_grupo]
AS
SELECT		id = g.id,
			idPeriodoAcademico = pa.id,
			fechaInicioPeriodoAcademico = pa.fechaInicio,
			fechaFinPeriodoAcademico = pa.fechaFin,
			idAsignatura = a.id,
			nombreAsignatura = a.nombre,
			
			-- Referencia al Docente
			idDocente = g.docente, 
			
			codigo = g.codigo,
			nombre = g.nombre,
			
			-- CAPACIDAD Y ESTADÍSTICAS
			capacidadMaximaPermitida = g.cantidadEstudiantes, 
			estudiantesActivos = eg.cantidadActivos,
			estudiantesFinalizados = eg.cantidadFinalizados,
			estudiantesCanceladosVoluntad = eg.cantidadCanceladoPorVoluntadPropia,
			estudiantesCanceladosInasistencia = eg.cantidadCanceladoPorInasistencia,
			
			-- CÁLCULO DE DISPONIBILIDAD
			cuposDisponibles = (g.cantidadEstudiantes - eg.cantidadActivos),
			
			-- ESTADO DE HABILITACIÓN
			grupoEstaHablitado = IIF(t.fechaLocalInstitucional BETWEEN pa.fechaInicio AND pa.fechaFin, 1, 0),
			grupoEstaHablitadoTexto = IIF(t.fechaLocalInstitucional BETWEEN pa.fechaInicio AND pa.fechaFin, 'SI', 'NO')

FROM		Grupo g
INNER JOIN	uv_periodo_academico pa 
ON			g.periodoAcademico = pa.id
INNER JOIN	uv_asignatura a 
ON			g.asignatura = a.id
INNER JOIN	uv_estadistica_grupo eg 
ON			g.id = eg.id
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE COALESCE(
            (SELECT TOP 1 valor
             FROM dbo.CatalogoParametro
             WHERE grupo = 'TIEMPO'
               AND clave = 'ZONA_HORARIA_SQLSERVER'
               AND estaActivo = 1),
            'SA Pacific Standard Time'
        ) AS DATE
    )
) t
GO
GO
-- >>> schema/views/uv_horario_estudiante.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW [dbo].[uv_horario_estudiante] AS
SELECT 
    h.id                            AS id,
    eg.estudiante                   AS idEstudiante,
    g.id                            AS idGrupo,
    a.codigo                        AS codigoMateria,
    a.nombre                        AS nombreMateria,
    g.nombre                        AS grupo,
    CASE WHEN d.nombre LIKE 'Miercol%' THEN N'Miércoles' ELSE d.nombre END AS dia,
    CONVERT(VARCHAR(5), h.horaInicio, 108) AS horaInicio,
    CONVERT(VARCHAR(5), h.horaFin, 108)    AS horaFin,
    CONCAT(u.primerNombre, ' ', ISNULL(u.segundoNombre + ' ', ''), u.primerApellido, ' ', ISNULL(u.segundoApellido, '')) AS docente
FROM [dbo].[Horario] h
INNER JOIN [dbo].[Grupo] g ON h.grupo = g.id
INNER JOIN [dbo].[Asignatura] a ON g.asignatura = a.id
INNER JOIN [dbo].[Dia] d ON h.dia = d.id
INNER JOIN [dbo].[EstudianteGrupo] eg ON eg.grupo = g.id
LEFT JOIN [dbo].[Docente] doc ON g.docente = doc.id
LEFT JOIN [dbo].[Usuario] u ON doc.usuario = u.id;
GO
GO
-- >>> schema/views/uv_institucion.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_institucion]
AS
SELECT	id,
		nombre,
		estaActivaInstitucion =  estado,
		estaActivaTextoInstitucion = IIF(estado = 1, 'SI', 'NO')
FROM	Institucion
GO
GO
-- >>> schema/views/uv_jornada.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW [dbo].[uv_jornada]
AS
SELECT  id,
        codigo,
        nombre,
        estaActivoJornada = estado,
        estaActivoTextoJornada = IIF(estado = 1, 'SI', 'NO')
FROM    Jornada
GO
GO
-- >>> schema/views/uv_marca_inasistencia_estudiante_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 C.1 (CONTRACT §2.4): marca de inasistencia por matricula (alertas vigentes y estado de la revision) para la planilla
-- del docente. Una fila por matricula con alerta o revision; no lee uv_grupo_programa ni uv_resumen_*.
CREATE OR ALTER VIEW [dbo].[uv_marca_inasistencia_estudiante_grupo]
AS
SELECT  idEstudianteGrupo = k.estudianteGrupo,
        tieneAdvertenciaVigente = CAST(ISNULL(al.tieneAdvertencia, 0) AS BIT),
        fechaAdvertenciaUtc = al.fechaAdvertencia,
        tienePerdidaVigente = CAST(ISNULL(al.tienePerdida, 0) AS BIT),
        fechaPerdidaUtc = al.fechaPerdida,
        idRevisionCancelacion = r.id,
        codigoEstadoRevision = es.codigo,
        nombreEstadoRevision = es.nombre,
        requiereAccionDocente = es.requiereAccionDocente,
        requiereAccionResolutor = es.requiereAccionResolutor,
        conservaMatricula = es.conservaMatricula,
        esFinalRevision = es.esFinal,
        codigoPerfilResolutorActual = r.codigoPerfilResolutorActual
FROM    (SELECT estudianteGrupo FROM dbo.AlertaInasistencia UNION SELECT estudianteGrupo FROM dbo.RevisionCancelacion) k
LEFT JOIN dbo.RevisionCancelacion r ON r.estudianteGrupo = k.estudianteGrupo
LEFT JOIN dbo.EstadoRevisionCancelacion es ON es.id = r.estado
OUTER APPLY (
    SELECT  tieneAdvertencia = MAX(IIF(t.creaRevisionCancelacion = 0 AND s.estaVigente = 1, 1, 0)),
            fechaAdvertencia = MAX(IIF(t.creaRevisionCancelacion = 0 AND s.estaVigente = 1, a.fechaCruceUtc, NULL)),
            tienePerdida = MAX(IIF(t.creaRevisionCancelacion = 1 AND s.estaVigente = 1, 1, 0)),
            fechaPerdida = MAX(IIF(t.creaRevisionCancelacion = 1 AND s.estaVigente = 1, a.fechaCruceUtc, NULL))
    FROM    dbo.AlertaInasistencia a
    INNER JOIN dbo.TipoAlertaInasistencia t ON t.id = a.tipo
    INNER JOIN dbo.EstadoAlertaInasistencia s ON s.id = a.estado
    WHERE   a.estudianteGrupo = k.estudianteGrupo
) al;
GO
GO
-- >>> schema/views/uv_modalidad.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW [dbo].[uv_modalidad]
AS
SELECT  id,
        codigo,
        nombre,
        estaActivoModalidad = estado,
        estaActivoTextoModalidad = IIF(estado = 1, 'SI', 'NO')
FROM    Modalidad
GO
GO
-- >>> schema/views/uv_parametro_edicion.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 D.3 (CONTRACT v2 §4.2, HU168): parametros activos con su regla de edicion y su ultimo cambio. Una fila por
-- parametro activo. esEditable es efectivo: fila de edicion con esEditable = 1 Y grupo fuera de PARAMETROS/GRUPOS_NO_EDITABLES
-- (un grupo protegido nunca es editable aunque la fila lo diga). Sin fila de edicion: etiqueta = clave, descripcion vacia,
-- categoriaVisual = grupo y esEditable = 0. Solo la leen los SP usp_consultar_parametros_paginado y usp_actualizar_parametro.
CREATE OR ALTER VIEW [dbo].[uv_parametro_edicion]
AS
SELECT  p.id,
        p.grupo,
        p.clave,
        p.valor,
        p.valorDefecto,
        p.tipoDato,
        esEditable = CAST(IIF(ISNULL(e.esEditable, 0) = 1 AND g.esGrupoProtegido = 0, 1, 0) AS BIT),
        e.valorMinimo,
        e.valorMaximo,
        e.valoresPermitidos,
        etiqueta = ISNULL(e.etiqueta, CAST(p.clave AS NVARCHAR(120))),
        descripcion = ISNULL(e.descripcion, N''),
        e.unidad,
        categoriaVisual = ISNULL(e.categoriaVisual, CAST(p.grupo AS NVARCHAR(60))),
        orden = ISNULL(e.orden, CAST(0 AS SMALLINT)),
        p.fechaModificacion,
        fechaUltimoCambioUtc = c.fechaCambioUtc,
        nombreUltimoActor = c.nombreEjecutor,
        esGrupoProtegido = g.esGrupoProtegido,
        e.parametroDebeSerMenorQue
FROM    dbo.uv_parametro p
LEFT JOIN dbo.CatalogoParametroEdicion e
ON      e.parametro = p.id
CROSS APPLY (
        SELECT esGrupoProtegido = CAST(IIF(EXISTS (SELECT 1 FROM STRING_SPLIT(dbo.ufn_obtener_parametro('PARAMETROS', 'GRUPOS_NO_EDITABLES'), ',') n
                                                   WHERE TRIM(n.value) = p.grupo), 1, 0) AS BIT)
) g
OUTER APPLY (
        SELECT TOP 1 cp.fechaCambioUtc, nombreEjecutor = u.nombreCompleto
        FROM    dbo.CambioParametro cp
        LEFT JOIN dbo.uv_usuario u
        ON      u.id = cp.idUsuarioEjecutor
        WHERE   cp.parametro = p.id
        ORDER BY cp.fechaCambioUtc DESC, cp.id
) c;
GO
GO
-- >>> schema/views/uv_periodo_receso_academico.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEC-081: dias de receso academico ACTIVOS de cada periodo, con el numero de sesiones que cada uno ya cancelo
-- (dbo.SesionCancelacion.recesoAcademico). estaAplicado = 1 cuando cancelo al menos una sesion: un dia aplicado no se retira
-- (usp_retirar_receso_academico). La visibilidad por perfil la imponen usp_consultar_recesos_periodo y los SP de escritura;
-- la vista no filtra por usuario. Los dias retirados (estaActivo = 0) no aparecen.
CREATE OR ALTER VIEW [dbo].[uv_periodo_receso_academico]
AS
SELECT  id = r.id,
        idPeriodoAcademico = pa.id,
        nombrePeriodo = pa.nombre,
        idInstitucion = pa.institucion,
        fecha = r.fecha,
        motivo = r.motivo,
        fechaCreacionUtc = r.fechaCreacionUtc,
        idUsuarioCreador = r.usuarioCreador,
        sesionesCanceladas = c.total,
        estaAplicado = CAST(IIF(c.total > 0, 1, 0) AS BIT)
FROM    dbo.PeriodoRecesoAcademico r
INNER JOIN dbo.PeriodoAcademico pa
ON      pa.id = r.periodoAcademico
CROSS APPLY (
        SELECT total = COUNT(1)
        FROM   dbo.SesionCancelacion sc
        WHERE  sc.recesoAcademico = r.id
) c
WHERE   r.estaActivo = 1;
GO
GO
-- >>> schema/views/uv_plan_estudio.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_plan_estudio]
AS
SELECT		pe.id,
			idPrograma = pr.id,
			nombrePrograma = pr.nombrePrograma,
			inp = pe.inp,
			-- HU081: el plan es activo solo si su programa esta activo y el propio plan (PlanEstudio.estado) tambien.
			estaActivoPlanEstudio = IIF(pr.estaActivoPrograma = 0 OR pe.estado = 0, 0, 1),
			estaActivoTextoPlanEstudio = IIF(pr.estaActivoPrograma = 0 OR pe.estado = 0, 'NO', 'SI'),
			justificacionEstado =	CASE
										WHEN pr.estaActivoPrograma = 0 THEN 'Plan Estudio inactivo porque programa est? inactivo.'
										WHEN pe.estado = 0 THEN 'Plan Estudio inactivado por el coordinador del programa.'
										ELSE 'Plan Estudio activo.'
									END

FROM		PlanEstudio pe
INNER JOIN	uv_programa pr
ON			pe.programa = pr.id
GO
GO
-- >>> schema/views/uv_programa.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW	[dbo].[uv_programa]
AS
SELECT		pr.id,
			nombrePrograma = pr.nombre,
			pr.estado,
			
			idFacultad = f.id,
			nombreFacultad = f.nombreFacultad,
			idInstitucion = f.idInstitucion,
			nombreInstitucion = f.nombreInstitucion,
			
			idCoordinador = ci.id,
			nombreCoordinador = ci.nombreCompleto,
			
			estaActivoPrograma = pr.estado,
			estaActivoTextoPrograma = IIF(pr.estado = 1, 'SI', 'NO'),

			-- HU076/HU077 (aditivo): tipo, modalidad y jornada
			idTipoPrograma = tp.id,
			nombreTipoPrograma = tp.nombre,
			idModalidad = m.id,
			nombreModalidad = m.nombre,
			idJornada = j.id,
			nombreJornada = j.nombre

FROM		Programa pr
INNER JOIN	uv_facultad f 
ON			pr.facultad = f.id
LEFT JOIN	uv_coordinador_identidad ci 
ON			pr.coordinador = ci.id
LEFT JOIN	uv_tipo_programa tp
ON			pr.tipoDePrograma = tp.id
LEFT JOIN	uv_modalidad m
ON			pr.modalidad = m.id
LEFT JOIN	uv_jornada j
ON			pr.jornada = j.id
GO
GO
-- >>> schema/views/uv_resumen_asistencia_estudiante_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU066/HU067/HU069/HU070: una fila por matricula (EstudianteGrupo) con sus cifras de asistencia.
-- Denominador (D1): sesiones vencidas CON registro del grupo. Falta (D2): asistio = 0 con razon SJC; la excusa (EX) no cuenta.
-- CULM-001 B.2 (CONTRACT §2.6, §2.9, DEC-012, DEC-024, NB-2): inasistencia por HORAS conservando los nombres.
--   sesionesEjecutadas: sesiones vencidas, con registro (Asistencia o TomaAsistencia) y no canceladas (sin cambio de nombre).
--   asistencias / faltasSinJustaCausa / excusas: pasan a contar TOMAS (con una toma por sesion = sesiones, igual que antes).
--   tomasDictadas / horasDictadas: tomas y horas (ufn_horas_sesion) de esas mismas sesiones, sin mirar el estado de la toma.
--   horasAsistidas / horasFalta / horasExcusa: suma de uv_asistencia_sesion_horas en esas sesiones; horasSinRegistro =
--   horasDictadas - las tres (nunca negativo).
--   porcentajeInasistencia = ufn_calcular_porcentaje_inasistencia_horas(horasFalta, horasDictadas); codigoPermanencia sobre ese
--   porcentaje (ufn_clasificar_permanencia sin cambio). porcentajeInasistenciaSesiones = formula anterior por sesiones
--   (sesionesConFaltaSinJustaCausa / sesionesEjecutadas), solo trazabilidad. umbralAdvertencia / umbralPerdida: parametros.
--   sesionesAsistidas / sesionesConFaltaSinJustaCausa / sesionesConExcusa: sesiones por estado consolidado (consumidores
--   diferidos a D).
-- ATA D2 (ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS B): la perdida se mide contra el PERIODO. Columnas nuevas AL FINAL: sesionesPeriodo y
--   horasPeriodo (suma de horasSesion de las sesiones con cuentaParaPeriodo = 1 de cualquier fecha: programadas, vencidas o futuras,
--   extraordinarias aprobadas incluidas; canceladas y solicitudes pendientes o rechazadas excluidas). porcentajeInasistencia =
--   ufn_calcular_porcentaje_inasistencia_horas(horasFalta, horasPeriodo) y codigoPermanencia se clasifica sobre ese valor.
--   horasDictadas, sesionesEjecutadas, horasAsistidas / horasFalta / horasExcusa / horasSinRegistro y porcentajeInasistenciaSesiones
--   conservan su significado (lo dictado hasta hoy; trazabilidad). Las columnas porcentajeAsistenciaHoras, porcentajeExcusaHoras y
--   porcentajeSinRegistroHoras siguen sobre horasDictadas.
-- CULM-001 B2NM: sin idPrograma (1 fila por matricula); el resumen por programa es uv_resumen_asistencia_estudiante_programa_grupo.
-- PC BD-4 (rendimiento, sin cambio de resultado): las horas se agrupan tambien por idGrupo (grupo de la sesion = grupo de la
-- matricula) y se unen por (idEstudianteGrupo, idGrupo); asi un filtro por grupo llega a uv_asistencia_sesion_horas antes de
-- calcular los tramos de todas las cabeceras.
CREATE OR ALTER VIEW [dbo].[uv_resumen_asistencia_estudiante_grupo]
AS
SELECT  idEstudianteGrupo = eg.id,
        idEstudiante = eg.idEstudiante,
        idGrupo = eg.idGrupo,
        idAsignatura = g.idAsignatura,
        idPeriodoAcademico = g.idPeriodoAcademico,
        codigoEstadoEstudiante = eg.codigoEstadoEstudiante,
        sesionesEjecutadas = ISNULL(se.sesionesEjecutadas, 0),
        asistencias = ISNULL(de.asistencias, 0),
        faltasSinJustaCausa = ISNULL(de.faltas, 0),
        excusas = ISNULL(de.excusas, 0),
        porcentajeInasistencia = p.porcentaje,
        codigoPermanencia = dbo.ufn_clasificar_permanencia(p.porcentaje, eg.codigoEstadoEstudiante),
        tomasDictadas = ISNULL(se.tomasDictadas, 0),
        horasDictadas = hd.horasDictadas,
        horasAsistidas = hd.horasAsistidas,
        horasFalta = hd.horasFalta,
        horasExcusa = hd.horasExcusa,
        horasSinRegistro = hd.horasSinRegistro,
        porcentajeAsistenciaHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasAsistidas, hd.horasDictadas),
        porcentajeExcusaHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasExcusa, hd.horasDictadas),
        porcentajeSinRegistroHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasSinRegistro, hd.horasDictadas),
        porcentajeInasistenciaSesiones = CAST(IIF(ISNULL(se.sesionesEjecutadas, 0) = 0, 0,
                                                  100.0 * ISNULL(hs.sesionesConFalta, 0) / se.sesionesEjecutadas) AS DECIMAL(5,2)),
        umbralAdvertencia = u.umbralAdvertencia,
        umbralPerdida = u.umbralPerdida,
        sesionesAsistidas = ISNULL(hs.sesionesAsistidas, 0),
        sesionesConFaltaSinJustaCausa = ISNULL(hs.sesionesConFalta, 0),
        sesionesConExcusa = ISNULL(hs.sesionesConExcusa, 0),
        sesionesPeriodo = ISNULL(pe.sesionesPeriodo, 0),
        horasPeriodo = hd.horasPeriodo
FROM    dbo.uv_estudiante_grupo eg
INNER JOIN dbo.uv_grupo g
ON      g.id = eg.idGrupo
LEFT JOIN (
            SELECT  c.idGrupo,
                    sesionesEjecutadas = COUNT(*),
                    tomasDictadas = SUM(c.totalTomas),
                    horasDictadas = SUM(c.horasSesion)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1
            GROUP BY c.idGrupo
          ) se
ON      se.idGrupo = eg.idGrupo
LEFT JOIN (
            SELECT  c.idGrupo,
                    sesionesPeriodo = COUNT(*),
                    horasPeriodo = SUM(c.horasSesion)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   c.cuentaParaPeriodo = 1
            GROUP BY c.idGrupo
          ) pe
ON      pe.idGrupo = eg.idGrupo
LEFT JOIN (
            SELECT  v.idEstudianteGrupo,
                    asistencias = SUM(IIF(v.asistio = 1, 1, 0)),
                    faltas = SUM(IIF(v.asistio = 0 AND v.codigoRazonCausa = N'SJC', 1, 0)),
                    excusas = SUM(IIF(v.codigoRazonCausa = N'EX', 1, 0))
            FROM    dbo.uv_detalle_asistencia_v2 v
            INNER JOIN dbo.uv_cumplimiento_sesion_grupo c ON c.idSesion = v.idSesion AND c.estaVencida = 1
            GROUP BY v.idEstudianteGrupo
          ) de
ON      de.idEstudianteGrupo = eg.id
LEFT JOIN (
            SELECT  h.idEstudianteGrupo, h.idGrupo,
                    horasAsistidas = SUM(h.horasAsistidas),
                    horasFalta = SUM(h.horasFalta),
                    horasExcusa = SUM(h.horasExcusa),
                    sesionesAsistidas = SUM(IIF(h.codigoRazonCausaConsolidado = N'AN', 1, 0)),
                    sesionesConFalta = SUM(IIF(h.tieneFaltaSinJustaCausa = 1, 1, 0)),
                    sesionesConExcusa = SUM(IIF(h.codigoRazonCausaConsolidado = N'EX', 1, 0))
            FROM    dbo.uv_asistencia_sesion_horas h
            INNER JOIN dbo.uv_cumplimiento_sesion_grupo c ON c.idSesion = h.idSesion AND c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1
            GROUP BY h.idEstudianteGrupo, h.idGrupo
          ) hs
ON      hs.idEstudianteGrupo = eg.id AND hs.idGrupo = eg.idGrupo
CROSS APPLY (
            SELECT  horasDictadas = CAST(ISNULL(se.horasDictadas, 0) AS DECIMAL(12,6)),
                    horasPeriodo = CAST(ISNULL(pe.horasPeriodo, 0) AS DECIMAL(12,6)),
                    horasAsistidas = CAST(ISNULL(hs.horasAsistidas, 0) AS DECIMAL(12,6)),
                    horasFalta = CAST(ISNULL(hs.horasFalta, 0) AS DECIMAL(12,6)),
                    horasExcusa = CAST(ISNULL(hs.horasExcusa, 0) AS DECIMAL(12,6)),
                    horasSinRegistro = CAST(IIF(ISNULL(se.horasDictadas, 0) - ISNULL(hs.horasAsistidas, 0) - ISNULL(hs.horasFalta, 0) - ISNULL(hs.horasExcusa, 0) < 0, 0,
                                                ISNULL(se.horasDictadas, 0) - ISNULL(hs.horasAsistidas, 0) - ISNULL(hs.horasFalta, 0) - ISNULL(hs.horasExcusa, 0)) AS DECIMAL(12,6))
          ) hd
CROSS APPLY (SELECT porcentaje = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasFalta, hd.horasPeriodo)) p
CROSS APPLY (
            SELECT  umbralAdvertencia = TRY_CAST(NULLIF(TRIM(CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA') AS NVARCHAR(20))), '') AS DECIMAL(5,2)),
                    umbralPerdida = TRY_CAST(NULLIF(TRIM(CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA') AS NVARCHAR(20))), '') AS DECIMAL(5,2))
          ) u;
GO
GO
-- >>> schema/views/uv_sesion_calendario.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ATA D7: una fila por sesion visible del calendario (horario semanal con fechas), sobre uv_sesion_estado (cancelacion, festivo y
-- solicitud ya resueltos alli). Excluye las sesiones cuya solicitud de sesion extraordinaria sigue pendiente o fue rechazada (solo
-- entran las sin solicitud y las aprobadas). esExtraordinaria = sesion manual (uv_sesion_manual). Instantes en UTC; el filtro por
-- fecha local institucional lo aplican los SP usp_consultar_sesiones_calendario_*.
CREATE OR ALTER VIEW [dbo].[uv_sesion_calendario]
AS
SELECT  idSesion = e.idSesion,
        idGrupo = g.id,
        codigoGrupo = g.codigo,
        nombreGrupo = g.nombre,
        idAsignatura = g.idAsignatura,
        codigoAsignatura = a.codigo,
        nombreAsignatura = g.nombreAsignatura,
        idDocente = g.idDocente,
        nombreDocente = di.nombreCompleto,
        fechaHoraInicioUtc = e.fechaHoraInicio,
        fechaHoraFinUtc = e.fechaHoraFin,
        esExtraordinaria = CAST(IIF(m.idSesion IS NULL, 0, 1) AS BIT),
        estaCancelada = e.estaCancelada,
        motivoCancelacion = e.motivoCancelacion,
        esCancelacionAutomatica = e.esCancelacionAutomatica,
        nombreDiaFestivo = e.nombreDiaFestivo
FROM    dbo.uv_sesion_estado e
INNER JOIN dbo.uv_grupo g                    ON g.id = e.idGrupo
INNER JOIN dbo.uv_asignatura a               ON a.id = g.idAsignatura
INNER JOIN dbo.uv_docente_identidad di       ON di.id = g.idDocente
LEFT JOIN  dbo.uv_sesion_manual m            ON m.idSesion = e.idSesion
LEFT JOIN  dbo.uv_estado_solicitud_sesion es ON es.codigo = e.estadoSolicitud
WHERE   e.estadoSolicitud IS NULL OR es.esAprobada = 1;
GO
GO
-- >>> schema/views/uv_sesion_estado.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.1 (CONTRACT §2.5): una fila por sesion (sobre uv_sesion_v2, que no se modifica) con su estado de
-- cancelacion (dbo.SesionCancelacion, LEFT) y la ventana de registro con tolerancia:
--   ventanaAperturaUtc = inicio - ASISTENCIA/TOLERANCIA_MINUTOS (NULL si la procedencia temporal es INDETERMINADA)
--   ventanaCierreUtc   = fin + ASISTENCIA/MARGEN_RETARDO_MINUTOS
--   ventanaAbierta     = no cancelada, procedencia confirmada y apertura <= SYSUTCDATETIME() < cierre
-- Los dos parametros se leen una sola vez (CROSS APPLY); un parametro ausente o negativo vale 0 (regla estricta).
-- horasSesion = minutos de la sesion / 60 (0 si fin <= inicio).
-- CULM-001 / DEC-065 (2): estadoSolicitud (codigo de EstadoSolicitudSesion; NULL si la sesion no tiene solicitud: generadas y manuales
-- anteriores a DEC-065) y pendienteAprobacion (solicitud en espera): una sesion pendiente no tiene ventana abierta ni admite tomas.
-- BD-6 (columna AL FINAL): solicitudRechazada = la solicitud de sesion extraordinaria fue RECHAZADA (estado final no aprobado): la sesion nunca
-- existio como clase, por eso las consultas del cronograma la excluyen de listados y conteos (queda solo en las solicitudes de sesion).
-- CULM-001 B.2 (CONTRACT §2.5): totalTomas (tomas de la sesion), tieneTomaAbierta e idTomaAbierta (la toma sin fechaCierreUtc).
-- E2E H-46 (columna AL FINAL): tieneAsistencia = la sesion ya tiene asistencia o toma (dbo.ufn_sesion_tiene_asistencia, la regla de usp_cancelar_sesion):
-- con 1 no se puede cancelar (SES_012 / SES_016), por eso el Frontend no ofrece "Cancelar sesion".
CREATE OR ALTER VIEW [dbo].[uv_sesion_estado]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        numero = s.numero,
        nombre = s.nombre,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        procedenciaTemporal = s.procedenciaTemporal,
        estaCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT),
        idTipoCancelacion = tc.id,
        codigoTipoCancelacion = tc.codigo,
        nombreTipoCancelacion = tc.nombre,
        esCancelacionAutomatica = tc.esAutomatica,
        motivoCancelacion = sc.motivo,
        idDiaFestivo = sc.diaFestivo,
        nombreDiaFestivo = df.nombre,
        fechaCancelacionUtc = sc.fechaCancelacionUtc,
        idUsuarioCancelacion = sc.usuarioEjecutor,
        ventanaAperturaUtc = IIF(s.procedenciaTemporal IS NULL, NULL, DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio)),
        ventanaCierreUtc = DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin),
        ventanaAbierta = CAST(IIF(sc.sesion IS NULL
                                  AND s.procedenciaTemporal IS NOT NULL
                                  AND (esol.esFinal IS NULL OR esol.esFinal = 1)
                                  AND DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio) <= SYSUTCDATETIME()
                                  AND SYSUTCDATETIME() < DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin), 1, 0) AS BIT),
        horasSesion = CAST(IIF(s.fechaHoraFin > s.fechaHoraInicio,
                               CAST(DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin) AS DECIMAL(12,6)) / 60, 0) AS DECIMAL(12,6)),
        totalTomas = tm.totalTomas,
        tieneTomaAbierta = CAST(IIF(tm.idTomaAbierta IS NULL, 0, 1) AS BIT),
        idTomaAbierta = tm.idTomaAbierta,
        estadoSolicitud = esol.codigo,
        pendienteAprobacion = CAST(IIF(esol.esFinal = 0, 1, 0) AS BIT),
        solicitudRechazada = CAST(IIF(esol.esFinal = 1 AND esol.esAprobada = 0, 1, 0) AS BIT),
        tieneAsistencia = dbo.ufn_sesion_tiene_asistencia(s.id)
FROM    dbo.uv_sesion_v2 s
CROSS APPLY (
        SELECT  toleranciaMinutos = IIF(t.valor IS NULL OR t.valor < 0, 0, t.valor),
                margenMinutos = IIF(m.valor IS NULL OR m.valor < 0, 0, m.valor)
        FROM    (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS')) t
        CROSS JOIN (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS')) m
) p
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = s.id
LEFT JOIN dbo.uv_tipo_cancelacion_sesion tc
ON      tc.id = sc.tipoCancelacion
LEFT JOIN dbo.DiaFestivo df
ON      df.id = sc.diaFestivo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
OUTER APPLY (
        SELECT  totalTomas = COUNT(1),
                idTomaAbierta = MAX(IIF(t.fechaCierreUtc IS NULL, CAST(t.id AS NVARCHAR(36)), NULL))
        FROM    dbo.TomaAsistencia t
        WHERE   t.sesion = s.id
) tm0
CROSS APPLY (SELECT totalTomas = ISNULL(tm0.totalTomas, 0), idTomaAbierta = CAST(tm0.idTomaAbierta AS UNIQUEIDENTIFIER)) tm;
GO
GO
-- >>> schema/views/uv_sesion_estudiante_reclamo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 D.1 (CONTRACT §2.2, DEC-044 (2); HU026B): una fila por (sesion, matricula del estudiante) con la fecha limite
-- para justificar. Sobre uv_sesion_v2 + uv_sesion_estado (B.1) + uv_estudiante_grupo; uv_sesion (congelada) no se toca.
--   fechaLimiteJustificacionUtc = ufn_calcular_fecha_limite_justificacion_conjunto(fechaHoraFin)  (limite inclusivo: ultimo instante del dia N; NULL si falta
--                                 ASISTENCIA/DIAS_LIMITE_JUSTIFICACION o TIEMPO/ZONA_HORARIA_SQLSERVER)
--   plazoJustificacionVigente   = 1 solo si la sesion NO esta cancelada y SYSUTCDATETIME() <= limite
-- idAsignatura, codigo, numeroSemana, codigoGrupo, nombreGrupo y codigoEstadoEstudiante completan las columnas que hoy
-- entrega la consulta de sesiones de la materia y permiten al SP filtrar la matricula inscrita.
-- CULM-001 / DEC-065 (2): el estudiante solo ve las sesiones sin solicitud (generadas y manuales anteriores) y las extraordinarias
-- aprobadas por el coordinador; las pendientes y las rechazadas (nunca se le anunciaron) no se listan.
CREATE OR ALTER VIEW [dbo].[uv_sesion_estudiante_reclamo]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        idEstudianteGrupo = eg.id,
        idEstudiante = eg.idEstudiante,
        codigoEstadoEstudiante = eg.codigoEstadoEstudiante,
        idAsignatura = g.idAsignatura,
        numero = s.numero,
        nombre = s.nombre,
        codigo = s.codigo,
        numeroSemana = s.numeroSemana,
        codigoGrupo = s.codigoGrupo,
        nombreGrupo = s.nombreGrupo,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        estaCancelada = se.estaCancelada,
        fechaLimiteJustificacionUtc = lim.fechaLimiteUtc,
        plazoJustificacionVigente = CAST(IIF(se.estaCancelada = 0 AND lim.fechaLimiteUtc IS NOT NULL
                                             AND SYSUTCDATETIME() <= lim.fechaLimiteUtc, 1, 0) AS BIT)
FROM    dbo.uv_sesion_v2 s
INNER JOIN dbo.uv_sesion_estado se
ON      se.idSesion = s.id
INNER JOIN dbo.uv_estudiante_grupo eg
ON      eg.idGrupo = s.idGrupo
INNER JOIN dbo.uv_grupo g
ON      g.id = s.idGrupo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
-- PERF-EST-MM: version en linea de ufn_calcular_fecha_limite_justificacion (mismo resultado): los parametros y la zona se leen
-- una vez por consulta y no por fila; la escalar obligaba a un plan en serie evaluado fila por fila.
CROSS APPLY dbo.ufn_calcular_fecha_limite_justificacion_conjunto(s.fechaHoraFin) lim
WHERE   esol.id IS NULL OR esol.esAprobada = 1;
GO
GO
-- >>> schema/views/uv_sesion_manual.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 / DEC-064: sesiones creadas manualmente por el docente (fuera de la precarga por horario). Los dos endpoints de creacion
-- (usp_crear_sesion v1 -> procedenciaTemporal NULL; usp_crear_sesion_v2 -> UTC_V2) son manuales; la precarga y el generador marcan
-- UTC_GENERADOR y la clasificacion administrativa de historicos UTC_OWNER: esas NO son manuales. Limitaciones conocidas: NULL tambien
-- es una fila historica anterior a UTC-D06 (se trata como manual; una sesion con asistencia no se puede cancelar de todos modos) y una
-- sesion generada que el docente edita por la via v2 pasa a UTC_V2.
-- CULM-001 / DEC-065 (2): estadoSolicitud (NULL sin solicitud) y pendienteAprobacion (solicitud en espera de aval del coordinador).
CREATE OR ALTER VIEW [dbo].[uv_sesion_manual]
AS
SELECT  idSesion = s.id,
        idGrupo = s.grupo,
        numero = s.numero,
        nombre = s.nombre,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        estadoSolicitud = esol.codigo,
        pendienteAprobacion = CAST(IIF(esol.esFinal = 0, 1, 0) AS BIT)
FROM    dbo.Sesion s
LEFT JOIN dbo.SesionSolicitud ssol ON ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol ON esol.id = ssol.idEstado
WHERE   s.procedenciaTemporal IS NULL OR s.procedenciaTemporal = N'UTC_V2';
GO
GO
-- >>> schema/views/uv_solicitud_sesion.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 / DEC-065 (2): solicitudes de sesion extraordinaria. DEC-077: una fila por sesion, con el programa responsable del grupo
-- (ufn_programas_grupo_responsable): en un grupo compartido la solicitud solo aparece en la bandeja de ese coordinador.
--   pendienteAprobacion = estado en espera (esFinal = 0) y sesion no cancelada (una cancelacion del docente cierra el tramite)
--   estaCancelada       = la sesion tiene SesionCancelacion (rechazada por el coordinador o cancelada por el docente)
CREATE OR ALTER VIEW [dbo].[uv_solicitud_sesion]
AS
SELECT  idSesion = ss.sesion,
        nombreSesion = s.nombre,
        codigoSesion = s.codigo,
        idGrupo = s.grupo,
        nombreGrupo = g.nombre,
        nombreAsignatura = g.nombreAsignatura,
        idPrograma = p.id,
        nombrePrograma = p.nombre,
        idDocente = g.idDocente,
        nombreDocente = di.nombreCompleto,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        estadoSolicitud = e.codigo,
        nombreEstadoSolicitud = e.nombre,
        fechaSolicitudUtc = ss.fechaSolicitudUtc,
        fechaResolucionUtc = ss.fechaResolucionUtc,
        observacion = ss.observacion,
        usuarioSolicitante = ss.usuarioSolicitante,
        pendienteAprobacion = CAST(IIF(e.esFinal = 0 AND sc.sesion IS NULL, 1, 0) AS BIT),
        estaCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT)
FROM    dbo.SesionSolicitud ss
INNER JOIN dbo.Sesion s                  ON s.id = ss.sesion
INNER JOIN dbo.uv_grupo g                ON g.id = s.grupo
INNER JOIN dbo.uv_docente_identidad di   ON di.id = g.idDocente
INNER JOIN dbo.EstadoSolicitudSesion e   ON e.id = ss.idEstado
LEFT JOIN  dbo.SesionCancelacion sc      ON sc.sesion = ss.sesion
CROSS APPLY dbo.ufn_programas_grupo_responsable(s.grupo) pg
INNER JOIN dbo.Programa p                ON p.id = pg.idPrograma;
GO
GO
-- >>> schema/views/uv_tipo_programa.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_tipo_programa]
AS
SELECT  id,
		nombre,
		codigo,
		estaActivoTipoPrograma =  estado,
		estaActivoTextoTipoPrograma = IIF(estado = 1, 'SI', 'NO')
FROM	TipoPrograma
GO
GO
-- >>> schema/views/uv_token_asistencia_toma.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5, DEC-015): estado del token/PIN de asistencia de cada toma. Nunca expone tokenHash.
--   estaActivo      = fechaCierreUtc IS NULL
--   estaVigente     = activo y SYSUTCDATETIME() < fechaExpiracionUtc
--   debeRotar       = vigente y SYSUTCDATETIME() >= fechaRotacionUtc + ASISTENCIA_QR/ROTACION_SEGUNDOS
--   anteriorVigente = vigente, pinAnterior NOT NULL y SYSUTCDATETIME() < fechaRotacionUtc + ASISTENCIA_QR/TOLERANCIA_SEGUNDOS
--   totalRegistrosQr = detalles de la toma registrados por el estudiante
CREATE OR ALTER VIEW [dbo].[uv_token_asistencia_toma]
AS
SELECT  id = tk.id,
        idToma = tk.toma,
        idSesion = t.sesion,
        idGrupo = s.grupo,
        idDocenteEmisor = tk.docenteEmisor,
        pin = tk.pin,
        pinAnterior = tk.pinAnterior,
        fechaEmisionUtc = tk.fechaEmisionUtc,
        fechaRotacionUtc = tk.fechaRotacionUtc,
        fechaExpiracionUtc = tk.fechaExpiracionUtc,
        fechaCierreUtc = tk.fechaCierreUtc,
        estaActivo = CAST(IIF(tk.fechaCierreUtc IS NULL, 1, 0) AS BIT),
        estaVigente = CAST(IIF(tk.fechaCierreUtc IS NULL AND SYSUTCDATETIME() < tk.fechaExpiracionUtc, 1, 0) AS BIT),
        debeRotar = CAST(IIF(tk.fechaCierreUtc IS NULL AND SYSUTCDATETIME() < tk.fechaExpiracionUtc
                             AND SYSUTCDATETIME() >= DATEADD(SECOND, p.rotacionSegundos, tk.fechaRotacionUtc), 1, 0) AS BIT),
        anteriorVigente = CAST(IIF(tk.fechaCierreUtc IS NULL AND SYSUTCDATETIME() < tk.fechaExpiracionUtc AND tk.pinAnterior IS NOT NULL
                                   AND SYSUTCDATETIME() < DATEADD(SECOND, p.toleranciaSegundos, tk.fechaRotacionUtc), 1, 0) AS BIT),
        totalRegistrosQr = (SELECT COUNT(1) FROM dbo.DetalleAsistencia da WHERE da.toma = tk.toma AND da.registradoPorEstudiante = 1),
        nombreAsignatura = g.nombreAsignatura,
        nombreGrupo = g.nombre,
        numeroSesion = s.numero,
        numeroToma = t.numero
FROM    dbo.TokenAsistenciaToma tk
INNER JOIN dbo.TomaAsistencia t
ON      t.id = tk.toma
INNER JOIN dbo.Sesion s
ON      s.id = t.sesion
INNER JOIN dbo.uv_grupo g
ON      g.id = s.grupo
CROSS APPLY (
        SELECT  rotacionSegundos = IIF(r.valor IS NULL OR r.valor < 1, 60, r.valor),
                toleranciaSegundos = IIF(o.valor IS NULL OR o.valor < 0, 0, o.valor)
        FROM    (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA_QR', 'ROTACION_SEGUNDOS')) r
        CROSS JOIN (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA_QR', 'TOLERANCIA_SEGUNDOS')) o
) p;
GO
GO
-- >>> schema/views/uv_token_matricula_grupo.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU176B: ventana de matricula con sus datos de presentacion. NO expone tokenHash ni tokenHashAnterior.
-- estaVigente: ventana ACTIVA que no ha llegado a su fin. debeRotar: vigente y ya transcurrio ROTACION_SEGUNDOS
-- desde la ultima rotacion (D2). Los valores de estado y los tiempos salen de los parametros MATRICULA_QR/*.
CREATE OR ALTER VIEW [dbo].[uv_token_matricula_grupo]
AS
SELECT  id                 = t.id,
        grupo              = t.grupo,
        docenteEmisor      = t.docenteEmisor,
        pin                = t.pin,
        pinAnterior        = t.pinAnterior,
        estado             = t.estado,
        fechaEmisionUtc    = t.fechaEmisionUtc,
        fechaRotacionUtc   = t.fechaRotacionUtc,
        fechaExpiracionUtc = t.fechaExpiracionUtc,
        fechaCierreUtc     = t.fechaCierreUtc,
        totalMatriculas    = t.totalMatriculas,
        estaVigente        = IIF(t.estado = p.estadoActiva AND SYSUTCDATETIME() < t.fechaExpiracionUtc, 1, 0),
        debeRotar          = IIF(t.estado = p.estadoActiva
                                 AND SYSUTCDATETIME() < t.fechaExpiracionUtc
                                 AND SYSUTCDATETIME() >= DATEADD(SECOND, p.rotacionSegundos, t.fechaRotacionUtc), 1, 0),
        nombreAsignatura   = vg.nombreAsignatura,
        nombreGrupo        = vg.nombre,
        nombreDocente      = CONCAT(u.primerNombre, N' ', u.primerApellido),
        cupoDisponible     = vg.cuposDisponibles
FROM    dbo.TokenMatriculaGrupo t
INNER JOIN dbo.uv_grupo vg ON vg.id = t.grupo
INNER JOIN dbo.Docente d   ON d.id = t.docenteEmisor
INNER JOIN dbo.Usuario u   ON u.id = d.usuario
CROSS APPLY (
    SELECT estadoActiva     = CAST(dbo.ufn_obtener_parametro('MATRICULA_QR', 'ESTADO_ACTIVA') AS NVARCHAR(10)),
           rotacionSegundos = dbo.ufn_obtener_parametro_int(NULL, 'MATRICULA_QR', 'ROTACION_SEGUNDOS')
) p;
GO
GO
-- >>> schema/views/uv_toma_asistencia.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5): una fila por toma de asistencia con su modo, estado, ventana de la sesion y conteos.
--   horasSesion = ufn_horas_sesion(inicio, fin); totalTomasSesion = tomas de la sesion; horasToma = horasSesion /
--   totalTomasSesion (0 si la sesion esta cancelada). Conteos de la toma por RazonCausa (literales de catalogo cerrado,
--   [SUPUESTO-B-03]): totalPresentes AN, totalAusentes SJC, totalExcusas EX. tieneQrActivo = token sin fechaCierreUtc.
-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md §A.2): agrega al final el punto de control de la
--   toma (uv_toma_punto_control): fechaPuntoControlUtc, ordenPuntoControl, minutosTramoAnterior, minutosTramoSiguiente y
--   fechaAperturaSiguienteUtc. horasToma (1/n) queda OBSOLETO (expand & contract): se conserva por compatibilidad y ningun
--   calculo de horas debe usarlo; las horas salen de uv_asistencia_sesion_horas.
CREATE OR ALTER VIEW [dbo].[uv_toma_asistencia]
AS
SELECT  idToma = t.id,
        idSesion = t.sesion,
        idGrupo = s.grupo,
        numero = t.numero,
        idModo = m.id,
        codigoModo = m.codigo,
        nombreModo = m.nombre,
        usaCodigoQr = m.usaCodigoQr,
        marcaAusentesAlCerrar = m.marcaAusentesAlCerrar,
        idEstado = e.id,
        codigoEstado = e.codigo,
        nombreEstado = e.nombre,
        estaAbierta = e.estaAbierta,
        esImplicita = t.esImplicita,
        idDocenteApertura = t.docenteApertura,
        fechaAperturaUtc = t.fechaAperturaUtc,
        fechaCierreUtc = t.fechaCierreUtc,
        totalAusentesMarcados = t.totalAusentesMarcados,
        fechaHoraInicioSesion = s.fechaHoraInicio,
        fechaHoraFinSesion = s.fechaHoraFin,
        estaSesionCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT),
        horasSesion = h.horasSesion,
        totalTomasSesion = n.totalTomas,
        horasToma = CAST(IIF(sc.sesion IS NULL AND n.totalTomas > 0, h.horasSesion / n.totalTomas, 0) AS DECIMAL(12,6)),
        totalRegistros = ISNULL(d.totalRegistros, 0),
        totalPresentes = ISNULL(d.totalPresentes, 0),
        totalAusentes = ISNULL(d.totalAusentes, 0),
        totalExcusas = ISNULL(d.totalExcusas, 0),
        tieneQrActivo = CAST(IIF(EXISTS (SELECT 1 FROM dbo.TokenAsistenciaToma tk WHERE tk.toma = t.id AND tk.fechaCierreUtc IS NULL), 1, 0) AS BIT),
        fechaPuntoControlUtc = pc.fechaPuntoControlUtc,
        ordenPuntoControl = pc.ordenPuntoControl,
        minutosTramoAnterior = pc.minutosTramoAnterior,
        minutosTramoSiguiente = pc.minutosTramoSiguiente,
        fechaAperturaSiguienteUtc = pc.fechaAperturaSiguienteUtc
FROM    dbo.TomaAsistencia t
INNER JOIN dbo.Sesion s
ON      s.id = t.sesion
INNER JOIN dbo.ModoTomaAsistencia m
ON      m.id = t.modo
INNER JOIN dbo.EstadoTomaAsistencia e
ON      e.id = t.estado
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = t.sesion
INNER JOIN dbo.uv_toma_punto_control pc
ON      pc.idToma = t.id AND pc.idSesion = t.sesion
CROSS APPLY (SELECT horasSesion = dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin)) h
CROSS APPLY (SELECT totalTomas = COUNT(1) FROM dbo.TomaAsistencia t2 WHERE t2.sesion = t.sesion) n
OUTER APPLY (
        SELECT  totalRegistros = COUNT(1),
                totalPresentes = SUM(IIF(rc.codigo = N'AN', 1, 0)),
                totalAusentes = SUM(IIF(rc.codigo = N'SJC', 1, 0)),
                totalExcusas = SUM(IIF(rc.codigo = N'EX', 1, 0))
        FROM    dbo.DetalleAsistencia da
        INNER JOIN dbo.RazonCausa rc ON rc.id = da.razonCausa
        WHERE   da.toma = t.id
) d;
GO
GO
-- >>> schema/views/uv_toma_punto_control.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md §A.2): una fila por toma de asistencia con su
-- punto de control y los tramos que la rodean. Vista interna (sin GRANT): la consumen uv_asistencia_tramo y uv_toma_asistencia.
--   fechaPuntoControlUtc = apertura recortada a [inicio, fin] de la sesion (inicio si fin <= inicio).
--   Orden de los puntos: (punto, numero); el desempate por numero hace el orden determinista.
--   fechaPuntoAnteriorUtc / fechaPuntoSiguienteUtc: punto vecino o, en los bordes, inicio / fin de la sesion.
--   minutosTramoAnterior / minutosTramoSiguiente = DATEDIFF(MINUTE) del tramo (0 si fin <= inicio): la suma de los tramos de
--   una sesion es exactamente DATEDIFF(MINUTE, inicio, fin).
--   fechaAperturaSiguienteUtc: apertura de la toma siguiente por numero (= orden de apertura); la usa la regla de edicion.
--   idGrupo (BD-4, al final): grupo de la sesion; permite que un filtro por grupo llegue a Sesion antes de las ventanas.
-- Rendimiento: las ventanas se calculan dentro de un CROSS APPLY por sesion (tomas de la sesion por
-- UQ_TomaAsistencia_Sesion_Numero), no particionadas sobre toda la tabla: un filtro o un JOIN por idSesion solo lee las tomas de
-- esa sesion. Con PARTITION BY sobre la tabla completa el optimizador no empuja un JOIN correlacionado por idSesion y recalcula
-- la ventana de todas las tomas por cada fila externa.
CREATE OR ALTER VIEW [dbo].[uv_toma_punto_control]
AS
SELECT  idToma = w.idToma,
        idSesion = s.id,
        numero = w.numero,
        fechaAperturaUtc = w.fechaAperturaUtc,
        fechaCierreUtc = w.fechaCierreUtc,
        fechaHoraInicioSesion = s.fechaHoraInicio,
        fechaHoraFinSesion = s.fechaHoraFin,
        estaSesionCancelada = CAST(IIF(sc.sesion IS NULL, 0, 1) AS BIT),
        fechaPuntoControlUtc = w.punto,
        ordenPuntoControl = w.ordenPuntoControl,
        totalTomasSesion = w.totalTomasSesion,
        idTomaAnterior = w.idTomaAnterior,
        idTomaSiguiente = w.idTomaSiguiente,
        fechaPuntoAnteriorUtc = w.fechaPuntoAnteriorUtc,
        fechaPuntoSiguienteUtc = w.fechaPuntoSiguienteUtc,
        fechaAperturaSiguienteUtc = w.fechaAperturaSiguienteUtc,
        minutosTramoAnterior = IIF(s.fechaHoraFin > s.fechaHoraInicio, DATEDIFF(MINUTE, w.fechaPuntoAnteriorUtc, w.punto), 0),
        minutosTramoSiguiente = IIF(s.fechaHoraFin > s.fechaHoraInicio, DATEDIFF(MINUTE, w.punto, w.fechaPuntoSiguienteUtc), 0),
        esUltimoPunto = CAST(IIF(w.idTomaSiguiente IS NULL, 1, 0) AS BIT),
        idGrupo = s.grupo
FROM    dbo.Sesion s
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = s.id
CROSS APPLY (
        SELECT  p.idToma, p.numero, p.fechaAperturaUtc, p.fechaCierreUtc, p.punto,
                ordenPuntoControl = CAST(ROW_NUMBER() OVER (ORDER BY p.punto, p.numero) AS INT),
                totalTomasSesion = COUNT(*) OVER (),
                idTomaAnterior = LAG(p.idToma) OVER (ORDER BY p.punto, p.numero),
                idTomaSiguiente = LEAD(p.idToma) OVER (ORDER BY p.punto, p.numero),
                fechaPuntoAnteriorUtc = LAG(p.punto, 1, s.fechaHoraInicio) OVER (ORDER BY p.punto, p.numero),
                fechaPuntoSiguienteUtc = LEAD(p.punto, 1, s.fechaHoraFin) OVER (ORDER BY p.punto, p.numero),
                fechaAperturaSiguienteUtc = LEAD(p.fechaAperturaUtc) OVER (ORDER BY p.numero)
        FROM (
                SELECT  idToma = t.id,
                        numero = t.numero,
                        fechaAperturaUtc = t.fechaAperturaUtc,
                        fechaCierreUtc = t.fechaCierreUtc,
                        punto = CASE WHEN s.fechaHoraFin <= s.fechaHoraInicio OR t.fechaAperturaUtc <= s.fechaHoraInicio THEN s.fechaHoraInicio
                                     WHEN t.fechaAperturaUtc >= s.fechaHoraFin THEN s.fechaHoraFin
                                     ELSE CAST(t.fechaAperturaUtc AS DATETIME2(7)) END
                FROM    dbo.TomaAsistencia t
                WHERE   t.sesion = s.id
             ) p
) w;
GO
GO
-- >>> schema/views/uv_usuario.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_usuario]
AS
SELECT		u.id,
			idTipoIdentificacion = ti.id,
			TipoIdentificacion = ti.tipoIdentificacion,
			nombreTipoIdentificacion = ti.nombre,
			numeroIdentificacion,
			primerApellido,
			segundoApellido,
			primerNombre,
			segundoNombre,
			nombreCompleto = CONCAT(LTRIM(RTRIM(CONCAT(primerNombre, ' ', segundoNombre))), ' ', LTRIM(RTRIM(CONCAT(primerApellido, ' ', segundoApellido)))),
			correo,
			correoConfirmado,
			correoConfirmadoTexto = IIF(correoConfirmado = 1, 'SI', 'NO'),
			estaActivoUsuario = estado,
			estaActivoTextoUsuario = IIF(estado = 1, 'SI', 'NO')

FROM		Usuario u
INNER JOIN	uv_tipo_identificacion ti
ON			u.tipoIdIdentificacion = ti.id
GO
GO
-- >>> schema/views/uv_usuario_perfil.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_usuario_perfil]
AS
SELECT		idUsuario = a.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = IIF(u.estado = 1, 1, 0)
FROM		Administrador a
INNER JOIN	Usuario u
ON			a.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'AD') p

UNION

SELECT		idUsuario = d.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = IIF(u.estado = 1, 1, 0)
FROM		Decano d
INNER JOIN	Usuario u
ON			d.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'DE') p
-- CULM-001 A.2 (D1, como HU121/HU122): un rol de decano inactivo deja de figurar como perfil (RBAC y roles activos)
WHERE		d.estado = 1

UNION

SELECT		idUsuario = c.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = IIF(u.estado = 1, 1, 0)
FROM		Coordinador c
INNER JOIN	Usuario u
ON			c.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'CD') p
-- HU121/HU122 (D1): un rol de coordinador inactivo deja de figurar como perfil (RBAC y roles activos)
WHERE		c.estado = 1

UNION

SELECT		idUsuario = d.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = IIF(u.estado = 1, 1, 0)
FROM		Docente d
INNER JOIN	Usuario u
ON			d.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'DO') p

UNION

SELECT		idUsuario = e.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = IIF(u.estado = 1, 1, 0)
FROM		Estudiante e
INNER JOIN	Usuario u
ON			e.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'ES') p
GO
GO
