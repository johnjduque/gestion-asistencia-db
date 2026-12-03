-- ============================================================================
-- MIGRACION UP 91: H-47 de la campana E2E (plazo del reclamo de faltas: N = 5 dias naturales, hasta el final del quinto dia).
--   Antes el limite era la medianoche local del dia N + 1 (exclusivo): "Faltas por reclamar" del estudiante y el aviso de falta por
--   correo mostraban el dia N + 1 (6 dias con N = 5). Ahora el limite es el ULTIMO INSTANTE del dia local fecha-de-la-sesion + N
--   (23:59:59.9999999 en TIEMPO/ZONA_HORARIA_SQLSERVER; en UTC 2027-02-07 04:59:59.9999999 para una sesion del lunes 2027-02-01 con N = 5):
--     1. ufn_calcular_fecha_limite_justificacion_conjunto: devuelve ese instante (unico calculo del plazo).
--     2. ufn_calcular_fecha_limite_justificacion: ya no duplica la regla, delega en la anterior.
--     3. uv_asistencia_toma_estudiante, uv_sesion_estudiante_reclamo y usp_consultar_sesiones_materia_estudiante: el plazo esta vigente
--        mientras SYSUTCDATETIME() <= limite (antes <).
--     4. usp_validar_plazo_justificacion_interno: rechaza (REV_020) solo si SYSUTCDATETIME() > limite; el ultimo dia que informa es la fecha
--        local del limite (antes la del limite menos un dia).
--   uv_falta_reclamable_estudiante, usp_consultar_faltas_reclamables_estudiante y usp_consultar_faltas_sesion_aviso no cambian: leen el
--   limite de la funcion y heredan el valor. Sin cambios de tablas, parametros ni firmas; los campos fechaLimite*Utc conservan nombre y tipo.
--   Cada bloque es copia literal del archivo de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente. Requiere la 90 aplicada.
--   Down: 91_e2e_h47_plazo_reclamo_down.sql (cuerpos de la 90, limite exclusivo de la medianoche del dia N + 1).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 91 UP: plazo del reclamo hasta el final del dia N (H-47)';
GO
-- >>> schema/functions/ufn_calcular_fecha_limite_justificacion_conjunto.sql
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
-- >>> schema/functions/ufn_calcular_fecha_limite_justificacion.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- ufn_calcular_fecha_limite_justificacion (CULM-001 D.1, HU026B; CONTRACT §0 [SUPUESTO-D-01], §2.2; E2E H-47)
--
-- Limite INCLUSIVO (UTC) para radicar una excusa: el ultimo instante (23:59:59.9999999) del dia local
-- (TIEMPO/ZONA_HORARIA_SQLSERVER) fecha local de fin de la sesion + N,   N = ASISTENCIA/DIAS_LIMITE_JUSTIFICACION.
-- Una radicacion se admite mientras SYSUTCDATETIME() <= limite. Dias calendario locales completos: una sesion que termina
-- a las 23:30 no pierde un dia. Ejemplo (N = 5, Bogota): sesion el lunes 2027-02-01 => limite sabado 2027-02-06 23:59:59.9999999
-- local, es decir 2027-02-07 04:59:59.9999999 UTC. (Hasta la migracion 90 devolvia la medianoche siguiente, exclusiva, y se
-- mostraba como el dia N + 1: H-47.)
-- Devuelve NULL si @fechaHoraFinSesionUtc es NULL, si N falta, no es entero o es negativo, o si la zona falta o no existe
-- en sys.time_zone_info: el llamador decide (REV_025). Sin escrituras. El calculo vive en una sola funcion:
-- ufn_calcular_fecha_limite_justificacion_conjunto (version en linea); esta solo la envuelve para quien necesita un escalar.
-- ============================================================================
CREATE OR ALTER FUNCTION [dbo].[ufn_calcular_fecha_limite_justificacion] (
    @fechaHoraFinSesionUtc DATETIME2(7)
)
RETURNS DATETIME2(7)
AS
BEGIN
    RETURN (SELECT lim.fechaLimiteUtc FROM dbo.ufn_calcular_fecha_limite_justificacion_conjunto(@fechaHoraFinSesionUtc) lim);
END;
GO
GO
-- >>> schema/views/uv_asistencia_toma_estudiante.sql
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
-- >>> schema/views/uv_sesion_estudiante_reclamo.sql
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
-- >>> schema/stored-procedures/usp_consultar_sesiones_materia_estudiante.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_sesiones_materia_estudiante (CULM-001 D.1, HU026B; CONTRACT §2.2, DEC-044 (2))
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET (THROW 51000 si la validacion falla: GEN_002, SEC_001,
-- PAG_001). Sesiones de GET /api/v1/estudiante/materias/{materiaId}/sesiones. RBAC ESTUDIANTE; el ambito esta dentro del SP:
-- solo las matriculas del ejecutor con el estado de MATRICULA/ESTADO_INSCRITA en los grupos de la asignatura @idMateria
-- (los grupos I, CI, CVP y F no devuelven filas: cambio intencional de DEC-022 §3; una materia ajena devuelve 0 filas).
-- Columnas: id, nombre, numero, codigo, numeroSemana, idGrupo, codigoGrupo, nombreGrupo, fechaHoraInicio, fechaHoraFin
-- (las de la consulta que sustituye), fechaLimiteJustificacionUtc, plazoJustificacionVigente y totalRegistros
-- (COUNT(1) OVER()). Paginacion: @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO. Solo lectura.
-- CIERRE-W2B: orden determinista y cronologico: fechaHoraInicio ASC, numero ASC, id ASC (el mismo criterio que antes aplicaba la
-- pantalla en el cliente, con el identificador como desempate estable: dos paginas nunca repiten ni saltan filas). Parametro
-- opcional @idGrupo (NULL = todos los grupos de la asignatura en los que el estudiante esta inscrito): un grupo en el que el
-- ejecutor no esta inscrito devuelve 0 filas, igual que una materia ajena.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n, IF con BEGIN/END, estudiante por
-- uv_estudiante_identidad (antes, la tabla) y TRY/CATCH de lectura que relanza (antes, sin TRY).
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_sesiones_materia_estudiante]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idMateria         UNIQUEIDENTIFIER,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 100,
    @idGrupo           UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @codigoInscrita       NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500);
    DECLARE @p2 NVARCHAR(500);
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
        -- PASO 2: ejecutor y materia obligatorios (GEN_002)
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        IF @estadoResultado = 1 AND @idMateria IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'idMateria',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 3: RBAC ESTUDIANTE
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioDefecto, @codigoPerfilRequerido = 'ESTUDIANTE', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END
        -- PASO 4: paginacion valida (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 5: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 6: sesiones de la materia del estudiante, paginadas, con su plazo de justificacion
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        -- PERF-EST-MM: primero se filtran las matriculas inscritas del ejecutor en la materia (y el grupo opcional), se cuentan y se
        -- toma la pagina con las columnas baratas; la fecha limite (ufn_calcular_fecha_limite_justificacion_conjunto, la misma regla
        -- de la vista) se calcula solo para las filas de la pagina. Mismas columnas, mismo orden, mismo total y mismo plazo que
        -- cuando se leian fechaLimiteJustificacionUtc / plazoJustificacionVigente de uv_sesion_estudiante_reclamo.
        SELECT
            id                          = pag.idSesion,
            nombre                      = pag.nombre,
            numero                      = pag.numero,
            codigo                      = pag.codigo,
            numeroSemana                = pag.numeroSemana,
            idGrupo                     = pag.idGrupo,
            codigoGrupo                 = pag.codigoGrupo,
            nombreGrupo                 = pag.nombreGrupo,
            fechaHoraInicio             = pag.fechaHoraInicio,
            fechaHoraFin                = pag.fechaHoraFin,
            fechaLimiteJustificacionUtc = lim.fechaLimiteUtc,
            plazoJustificacionVigente   = CAST(IIF(pag.estaCancelada = 0 AND lim.fechaLimiteUtc IS NOT NULL
                                                   AND SYSUTCDATETIME() <= lim.fechaLimiteUtc, 1, 0) AS BIT),
            totalRegistros              = pag.totalRegistros
        FROM (
            SELECT  r.idSesion, r.nombre, r.numero, r.codigo, r.numeroSemana, r.idGrupo, r.codigoGrupo, r.nombreGrupo,
                    r.fechaHoraInicio, r.fechaHoraFin, r.estaCancelada,
                    totalRegistros = COUNT(1) OVER()
            FROM dbo.uv_sesion_estudiante_reclamo r
            INNER JOIN dbo.uv_estudiante_identidad e ON e.id = r.idEstudiante
            WHERE e.idUsuario = @idUsuarioDefecto
              AND r.idAsignatura = @idMateria
              AND r.codigoEstadoEstudiante = @codigoInscrita
              AND (@idGrupo IS NULL OR r.idGrupo = @idGrupo)
            ORDER BY r.fechaHoraInicio ASC, r.numero ASC, r.idSesion ASC
            OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY
        ) pag
        CROSS APPLY dbo.ufn_calcular_fecha_limite_justificacion_conjunto(pag.fechaHoraFin) lim
        ORDER BY pag.fechaHoraInicio ASC, pag.numero ASC, pag.idSesion ASC;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
GO
-- >>> schema/stored-procedures/usp_validar_plazo_justificacion_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_plazo_justificacion_interno (CULM-001 D.1, HU026B; CONTRACT §2.2)
-- SKILLS-BD lote 2 (2026-11-25): antes usp_internal_validar_plazo_justificacion (renombrado, D3); el cuerpo se corrige en su lote de dominio.
--
-- Nucleo interno: NO se concede a ningun rol. Valida que la radicacion de una excusa este dentro del plazo de la sesion.
--   * limite NULL (falta ASISTENCIA/DIAS_LIMITE_JUSTIFICACION o TIEMPO/ZONA_HORARIA_SQLSERVER, o la sesion no existe) => REV_025
--   * SYSUTCDATETIME() > limite (limite inclusivo: ultimo instante del dia N; H-47)                                    => REV_020
-- Devuelve el limite en @fechaLimiteUtc (NULL si no se pudo calcular). Sin escrituras ni transacciones: lo invocan los
-- SP de radicacion v1 y v2, que deciden el commit o rollback. En exito deja intactos los mensajes y @estadoResultado.
-- REV_020 informa la ULTIMA fecha local admitida (yyyy-MM-dd, la fecha local del limite); su mensaje tecnico lleva instante, limite y N.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): DECLARE en la cabecera (uno por variable), PASO n, fin de la
-- sesion por uv_sesion_registro (antes, la tabla) y TRY/CATCH que solo relanza (antes, sin TRY; mismo flujo de error).
-- Misma firma, mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_plazo_justificacion_interno]
(
    @idSesion                UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @fechaLimiteUtc          DATETIME2(7)   OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT            OUTPUT
)
AS
    DECLARE @fin         DATETIME2(7);
    DECLARE @ahora       DATETIME2(7) = SYSUTCDATETIME();
    DECLARE @dias        NVARCHAR(20);
    DECLARE @ultimoDia   NVARCHAR(10);
    DECLARE @instante    NVARCHAR(40);
    DECLARE @limiteTexto NVARCHAR(40);
    DECLARE @descartado  NVARCHAR(4000);
    DECLARE @zona        NVARCHAR(128) = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: fin de la sesion y limite de radicacion
        SET @fin = (SELECT s.fechaHoraFin FROM dbo.uv_sesion_registro s WHERE s.id = @idSesion);
        SET @fechaLimiteUtc = dbo.ufn_calcular_fecha_limite_justificacion(@fin);

        -- PASO 2: sin limite calculable (REV_025)
        IF @fechaLimiteUtc IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_025',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacion);
            SET @estadoResultado = 0;
            RETURN;
        END

        -- PASO 3: plazo vencido (REV_020)
        IF @ahora > @fechaLimiteUtc
        BEGIN
            SET @dias = CONVERT(NVARCHAR(20), dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'DIAS_LIMITE_JUSTIFICACION'));
            SET @ultimoDia = CONVERT(NVARCHAR(10), CAST((@fechaLimiteUtc AT TIME ZONE 'UTC') AT TIME ZONE @zona AS DATE), 23);
            SET @instante = CONVERT(NVARCHAR(40), @ahora, 126);
            SET @limiteTexto = CONVERT(NVARCHAR(40), @fechaLimiteUtc, 126);
            -- El mensaje de usuario usa solo {1} (ultimo dia local); el tecnico usa {1}=instante, {2}=limite, {3}=N.
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_020', @p_param1 = @ultimoDia,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @descartado OUTPUT;
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'REV_020', @p_param1 = @instante, @p_param2 = @limiteTexto, @p_param3 = @dias,
                @mensajeUsuarioResultado = @descartado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacion);
            SET @estadoResultado = 0;
        END
    END TRY
    BEGIN CATCH
        -- PASO 4: sin transaccion propia; el llamador decide (mismo flujo que antes, el error sube)
        THROW;
    END CATCH
END;
GO
GO
