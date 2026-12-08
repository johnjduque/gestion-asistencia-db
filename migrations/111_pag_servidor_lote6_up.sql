-- ============================================================================
-- MIGRACION UP 111: paginacion en servidor, lote 6 (toma de asistencia, resumen y detalle de la sesion)
--   PAG-SERVIDOR (decision de John 2026-12-06: todas las tablas paginan y filtran en la BD; 2026-12-07: la toma pagina en el servidor
--   con filtros y acciones en el servidor).
--   Crea usp_validar_consulta_sesion_docente_paginada_interno (validacion compartida, sin EXECUTE del runtime),
--   usp_consultar_asistencias_toma_filtrada_paginado, usp_marcar_asistencias_toma_masivo,
--   usp_consultar_resumen_tomas_sesion_paginado y usp_consultar_registros_sesion_paginado y concede EXECUTE al rol runtime.
--   No cambia SP ni vistas existentes. Contrato: docs/work-items/PAG-SERVIDOR/CONTRACT.md.
--   Down: 111_pag_servidor_lote6_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 111 UP: paginacion en servidor, lote 6 (toma de asistencia, resumen y detalle de la sesion)';
GO
-- >>> schema/stored-procedures/usp_validar_consulta_sesion_docente_paginada_interno.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_consulta_sesion_docente_paginada_interno (PAG-SERVIDOR lote 6, 2026-12-07)
--
-- Validacion compartida de las consultas paginadas del docente sobre una sesion suya (skill procedimientos-internos-condiciones,
-- REC4 #2; SonarCloud: duplicacion en codigo nuevo <= 3 %). Consumidores: usp_consultar_registros_sesion_paginado y
-- usp_consultar_resumen_tomas_sesion_paginado. Secuencia (el primer fallo gana):
--   * correlacion, ejecutor y sesion obligatorios, RBAC DOCENTE y titularidad sobre la sesion
--     (usp_validar_docente_titular_sesion_interno: GEN_002, SEC_001, SEC_002);
--   * pagina >= 1 y tamano entre 1 y PAGINACION/TAMANO_MAXIMO (PAG_001).
-- Si todo es valido devuelve el desplazamiento de la pagina y el patron LIKE de @busqueda (mayusculas, comodines escapados y
-- envuelto en %): sin busqueda el patron es '%%', que acepta cualquier texto, asi que el caller no compara contra NULL.
-- El caller hace THROW 51000 con el mensaje tecnico cuando @estadoResultado = 0. Solo lectura: sin transaccion.
-- No recibe EXECUTE del rol runtime: se usa por encadenamiento de propiedad.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_consulta_sesion_docente_paginada_interno]
(
    @idSesion                UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @numeroPagina            INT,
    @tamanoPagina            INT,
    @busqueda                NVARCHAR(100),
    @patron                  NVARCHAR(220) OUTPUT,
    @offset                  INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @textoBusqueda        NVARCHAR(100) = UPPER(TRIM(@busqueda));
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    -- PASO 0: inicializacion de las salidas desde el catalogo
    SELECT
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado         = 1,
        @offset                  = 0,
        @patron                  = N'%%';
    BEGIN TRY
        -- PASO 1: correlacion, ejecutor y sesion obligatorios, RBAC DOCENTE y titularidad sobre la sesion
        EXEC dbo.usp_validar_docente_titular_sesion_interno
            @idSesion = @idSesion, @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: desplazamiento y patron de busqueda (CONCAT omite el texto ausente: sin busqueda queda '%%')
        IF @estadoResultado = 1
        BEGIN
            SET @offset = (@numeroPagina - 1) * @tamanoPagina;
            SET @patron = CONCAT(N'%', REPLACE(REPLACE(REPLACE(@textoBusqueda, N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%');
        END
    END TRY
    BEGIN CATCH
        -- PASO 4: Error: SYS_001 (solo lectura; el caller lanza con el mensaje tecnico)
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_asistencias_toma_filtrada_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_asistencias_toma_filtrada_paginado (PAG-SERVIDOR lote 6, 2026-12-07; GET /tomas/{id}/asistencias/filtradas)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (THROW 51000 si la validacion falla: GEN_002,
-- SEC_001, PAG_001, TOM_001, SEC_002). RBAC DOCENTE titular de la sesion de la toma (mismas validaciones que
-- usp_consultar_asistencias_toma_paginado). Toma de asistencia con la busqueda, el filtro por estado y los conteos resueltos en
-- la BD (antes el navegador pedia todas las paginas y filtraba, contaba y buscaba).
-- Filas: matriculas ACTIVAS (MATRICULA/ESTADO_INSCRITA) del grupo con su detalle en la toma (estado NULL sin registro), orden
-- nombreCompletoEstudiante, idEstudiante.
--   esFaltante = sin registro o SJC (misma regla que uv_faltantes_toma); fueMarcadoAlCerrar = SJC que inserto el cierre de la toma.
--   @filtroEstado: NULL o TODOS, AN, SJC, EX, SIN (sin registro) o POR_VALIDAR (esFaltante = 1); otro valor GEN_002.
--   @busqueda: sin tildes ni mayusculas sobre el nombre del estudiante.
--   totalRegistros: filas que cumplen el filtro. Conteos de TODA la toma (sin filtro) en cada fila: totalEstudiantes,
--   totalPresentes, totalAusentes, totalExcusas, totalSinRegistro y totalMarcadosAlCerrar.
--   Pagina vacia: una sola fila con idEstudiante NULL que trae los conteos (totalRegistros = 0).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_asistencias_toma_filtrada_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idToma            UNIQUEIDENTIFIER,
    @filtroEstado      VARCHAR(20)   = NULL,
    @busqueda          NVARCHAR(100) = NULL,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 50
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto        UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado BIT = 1;
    DECLARE @idSesion UNIQUEIDENTIFIER;
    DECLARE @idGrupoDescartado UNIQUEIDENTIFIER;
    DECLARE @codigoActiva NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @filtro VARCHAR(20) = NULLIF(UPPER(TRIM(@filtroEstado)), '');
    DECLARE @patron NVARCHAR(220);
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
    DECLARE @totalEstudiantes INT = 0, @totalPresentes INT = 0, @totalAusentes INT = 0, @totalExcusas INT = 0,
            @totalSinRegistro INT = 0, @totalMarcadosAlCerrar INT = 0;
    DECLARE @Base TABLE (idEstudiante UNIQUEIDENTIFIER NOT NULL PRIMARY KEY, nombreCompletoEstudiante NVARCHAR(400) NULL,
        codigoRazonCausa NVARCHAR(10) NULL, registradoPorEstudiante BIT NULL, fechaRegistroUtc DATETIME2(0) NULL,
        esFaltante BIT NOT NULL, fueMarcadoAlCerrar BIT NOT NULL);
    DECLARE @Pagina TABLE (orden INT IDENTITY(1,1), idEstudiante UNIQUEIDENTIFIER NULL, nombreCompletoEstudiante NVARCHAR(400) NULL,
        codigoRazonCausa NVARCHAR(10) NULL, registradoPorEstudiante BIT NULL, fechaRegistroUtc DATETIME2(0) NULL,
        esFaltante BIT NULL, fueMarcadoAlCerrar BIT NULL, totalRegistros INT NOT NULL);
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Ejecutor y perfil docente (GEN_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 0, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 3: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 4: Filtro de estado del catalogo cerrado (GEN_002)
        IF @estadoResultado = 1 AND @filtro IS NOT NULL AND @filtro NOT IN ('TODOS', 'AN', 'SJC', 'EX', 'SIN', 'POR_VALIDAR')
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'filtroEstado',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END
        -- PASO 5: Toma existente (TOM_001) y titularidad del docente sobre la sesion
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 0, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupoDescartado OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 6: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: Estudiantes activos con su registro en la toma
        INSERT INTO @Base (idEstudiante, nombreCompletoEstudiante, codigoRazonCausa, registradoPorEstudiante, fechaRegistroUtc,
                           esFaltante, fueMarcadoAlCerrar)
        SELECT
            eg.idEstudiante,
            eg.nombreCompletoEstudiante,
            rc.codigo,
            d.registradoPorEstudiante,
            d.fechaRegistroUtc,
            CAST(IIF(d.idDetalle IS NULL OR rc.codigo = N'SJC', 1, 0) AS BIT),
            CAST(IIF(d.idDetalle IS NOT NULL AND rc.codigo = N'SJC' AND d.registradoPorEstudiante = 0
                     AND t.fechaCierreUtc IS NOT NULL AND d.fechaRegistroUtc = t.fechaCierreUtc, 1, 0) AS BIT)
        FROM dbo.uv_toma_asistencia_registro t
        INNER JOIN dbo.uv_sesion_registro s ON s.id = t.idSesion
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = s.idGrupo AND eg.codigoEstadoEstudiante = @codigoActiva
        OUTER APPLY (
            SELECT TOP 1 idDetalle = da.id, razonCausa = da.idRazonCausa, da.registradoPorEstudiante, da.fechaRegistroUtc
            FROM dbo.uv_asistencia_registro a
            INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = t.id
            WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = t.idSesion
        ) d
        LEFT JOIN dbo.uv_razon_causa rc ON rc.id = d.razonCausa
        WHERE t.id = @idTomaDefecto;

        -- PASO 8: Conteos de toda la toma (sin filtro ni busqueda; COUNT da 0 sin estudiantes, nunca NULL)
        SELECT
            @totalEstudiantes      = COUNT(1),
            @totalPresentes        = COUNT(CASE WHEN b.codigoRazonCausa = N'AN' THEN 1 END),
            @totalAusentes         = COUNT(CASE WHEN b.codigoRazonCausa = N'SJC' THEN 1 END),
            @totalExcusas          = COUNT(CASE WHEN b.codigoRazonCausa = N'EX' THEN 1 END),
            @totalSinRegistro      = COUNT(CASE WHEN b.codigoRazonCausa IS NULL THEN 1 END),
            @totalMarcadosAlCerrar = COUNT(CASE WHEN b.fueMarcadoAlCerrar = 1 THEN 1 END)
        FROM @Base b;

        -- PASO 9: Pagina filtrada (patron con comodines escapados; sin busqueda CONCAT deja '%%', que acepta cualquier nombre)
        SET @patron = CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%');
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        INSERT INTO @Pagina (idEstudiante, nombreCompletoEstudiante, codigoRazonCausa, registradoPorEstudiante, fechaRegistroUtc,
                             esFaltante, fueMarcadoAlCerrar, totalRegistros)
        SELECT b.idEstudiante, b.nombreCompletoEstudiante, b.codigoRazonCausa, b.registradoPorEstudiante, b.fechaRegistroUtc,
               b.esFaltante, b.fueMarcadoAlCerrar, COUNT(1) OVER()
        FROM @Base b
        WHERE (@filtro IS NULL OR @filtro = 'TODOS'
               OR (@filtro = 'SIN' AND b.codigoRazonCausa IS NULL)
               OR (@filtro = 'POR_VALIDAR' AND b.esFaltante = 1)
               OR (@filtro IN ('AN', 'SJC', 'EX') AND b.codigoRazonCausa = @filtro))
          AND (UPPER(b.nombreCompletoEstudiante) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
        ORDER BY b.nombreCompletoEstudiante ASC, b.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 10: Sin filas en la pagina: una fila sin estudiante que lleva los conteos
        IF NOT EXISTS (SELECT 1 FROM @Pagina)
        BEGIN
            INSERT INTO @Pagina (totalRegistros) VALUES (0);
        END

        -- PASO 11: Resultado
        SELECT
            idEstudiante             = p.idEstudiante,
            nombreCompletoEstudiante = p.nombreCompletoEstudiante,
            codigoRazonCausa         = p.codigoRazonCausa,
            registradoPorEstudiante  = p.registradoPorEstudiante,
            fechaRegistroUtc         = p.fechaRegistroUtc,
            esFaltante               = p.esFaltante,
            fueMarcadoAlCerrar       = p.fueMarcadoAlCerrar,
            totalRegistros           = p.totalRegistros,
            totalEstudiantes         = @totalEstudiantes,
            totalPresentes           = @totalPresentes,
            totalAusentes            = @totalAusentes,
            totalExcusas             = @totalExcusas,
            totalSinRegistro         = @totalSinRegistro,
            totalMarcadosAlCerrar    = @totalMarcadosAlCerrar
        FROM @Pagina p
        ORDER BY p.orden;
    END TRY
    BEGIN CATCH
        -- PASO 12: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_marcar_asistencias_toma_masivo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_marcar_asistencias_toma_masivo (PAG-SERVIDOR lote 6, 2026-12-07; POST /tomas/{id}/asistencias/masivas)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, comando con tupla canonica + idToma, idSesion, idGrupo, totalRegistros
-- (NULL si estadoResultado = 0).
--
-- Acciones masivas de la toma resueltas en la BD (antes el navegador marcaba fila por fila con la lista completa y luego
-- enviaba el lote). Mismas reglas que usp_registrar_asistencias_toma: docente titular (GEN_002, SEC_001, TOM_001, SEC_002),
-- ventana [inicio - TOLERANCIA, fin + MARGEN) al escribir y al confirmar (SES_007..010), registro manual del docente
-- (registradoPorEstudiante = 0) y exito TOM_010 con la cantidad de estudiantes cambiados.
--   @accion = PRESENTES: cada matricula ACTIVA cuyo estado en la toma no es AN ni EX (sin registro o SJC) pasa a AN; las excusas
--             se respetan.
--   @accion = FALTANTES: cada matricula ACTIVA sin registro en la toma pasa a SJC.
--   Otro valor: GEN_002. Sin estudiantes por cambiar: exito con totalRegistros = 0 (no escribe).
-- Los estudiantes se eligen con la toma bloqueada, para que un registro concurrente no quede fuera ni se pise dos veces.
-- Bloqueos: Sesion (ventana) -> TomaAsistencia -> EstudianteGrupo -> Asistencia -> DetalleAsistencia.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_marcar_asistencias_toma_masivo]
(
    @idToma            UNIQUEIDENTIFIER,
    @accion            VARCHAR(20),
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idTomaDefecto            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idToma, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @transaccionPropia      BIT = 0;
    DECLARE @savepointCreado        BIT = 0;
    DECLARE @huboEscritura          BIT = 0;
    DECLARE @estadoTransaccionCatch INT;

    DECLARE @toleranciaMinutos INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS');
    DECLARE @margenMinutos     INT = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS');
    DECLARE @codigoActiva      NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @accionNormalizada VARCHAR(20) = UPPER(TRIM(@accion));
    DECLARE @codigoDestino     NVARCHAR(5);
    DECLARE @idSesion          UNIQUEIDENTIFIER;
    DECLARE @idGrupo           UNIQUEIDENTIFIER;
    DECLARE @totalEstudiantes  INT = 0;
    DECLARE @iterador          INT = 1;
    DECLARE @idEstudianteActual UNIQUEIDENTIFIER;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);

    DECLARE @EstudiantesATrabajar TABLE (secuencia INT IDENTITY(1,1), idEstudiante UNIQUEIDENTIFIER NOT NULL);
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- PASO 1: Validar correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor, perfil docente, toma existente y titularidad (GEN_002, SEC_001, TOM_001, SEC_002)
        EXEC dbo.usp_validar_docente_titular_toma_interno
            @idUsuarioEjecutor = @idUsuarioEjecutor, @idToma = @idToma, @idCorrelacion = @idCorrelacionDefecto,
            @validarPerfil = 1, @validarToma = 1, @idSesion = @idSesion OUTPUT, @idGrupo = @idGrupo OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 3: Accion del catalogo cerrado (GEN_002)
        IF @estadoResultado = 1
        BEGIN
            SET @codigoDestino = CASE @accionNormalizada WHEN 'PRESENTES' THEN N'AN' WHEN 'FALTANTES' THEN N'SJC' ELSE NULL END;
            IF @codigoDestino IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'GEN_002', @p_param1 = 'accion',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4: Escritura atomica: ventana, bloqueo de la toma, eleccion de estudiantes, sincronizacion y ventana al confirmar
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_asistencias_toma_masivo;
                SET @savepointCreado = 1;
            END

            EXEC dbo.usp_validar_sesion_ventana_registro_interno
                @idSesion = @idSesion, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos;

            -- PASO 5: Con la toma bloqueada, estudiantes activos que la accion cambia
            IF @estadoResultado = 1
            BEGIN
                SELECT @idSesion = t.sesion FROM dbo.TomaAsistencia t WITH (UPDLOCK, HOLDLOCK) WHERE t.id = @idTomaDefecto;

                INSERT INTO @EstudiantesATrabajar (idEstudiante)
                SELECT eg.idEstudiante
                FROM dbo.uv_estudiante_grupo eg
                OUTER APPLY (
                    SELECT TOP 1 codigo = rc.codigo
                    FROM dbo.uv_asistencia_registro a
                    INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id AND da.idToma = @idTomaDefecto
                    LEFT JOIN dbo.uv_razon_causa rc ON rc.id = da.idRazonCausa
                    WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = @idSesion
                ) d
                WHERE eg.idGrupo = @idGrupo
                  AND eg.codigoEstadoEstudiante = @codigoActiva
                  AND ((@codigoDestino = N'AN' AND (d.codigo IS NULL OR d.codigo NOT IN (N'AN', N'EX')))
                       OR (@codigoDestino = N'SJC' AND d.codigo IS NULL))
                ORDER BY eg.nombreCompletoEstudiante ASC, eg.idEstudiante ASC;
                SELECT @totalEstudiantes = COUNT(1) FROM @EstudiantesATrabajar;
            END

            -- PASO 6: Sincronizacion por estudiante (registro manual del docente)
            WHILE @iterador <= @totalEstudiantes AND @estadoResultado = 1
            BEGIN
                SELECT @idEstudianteActual = idEstudiante FROM @EstudiantesATrabajar WHERE secuencia = @iterador;
                SET @huboEscritura = 1;
                EXEC dbo.usp_sincronizar_asistencia_estudiante_interno
                    @idEstudiante = @idEstudianteActual, @idSesion = @idSesion, @codigoEstado = @codigoDestino,
                    @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @idToma = @idTomaDefecto, @registradoPorEstudiante = 0, @soloSiNoExiste = 0, @idUsuarioEjecutor = @idUsuarioEjecutorDefecto;
                SET @iterador += 1;
            END

            -- PASO 7: La ventana debe seguir abierta en el punto de confirmacion
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_validar_sesion_ventana_registro_interno
                    @idSesion = @idSesion, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT,
                    @toleranciaMinutos = @toleranciaMinutos, @margenMinutos = @margenMinutos;
            END

            -- PASO 8: Mensaje de exito (TOM_010)
            IF @estadoResultado = 1
            BEGIN
                SET @p1 = CONVERT(NVARCHAR(36), @idTomaDefecto);
                SET @p2 = CONVERT(NVARCHAR(20), @totalEstudiantes);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'TOM_010', @p_param1 = @p1, @p_param2 = @p2,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END

            -- PASO 9: Confirmar o revertir la transaccion propia o el punto de guardado
            IF @transaccionPropia = 1
            BEGIN
                IF XACT_STATE() = 1 AND (@estadoResultado = 1 OR @huboEscritura = 0)
                BEGIN
                    COMMIT TRANSACTION;
                END
                ELSE IF XACT_STATE() <> 0
                BEGIN
                    ROLLBACK TRANSACTION;
                END
                SET @transaccionPropia = 0;
            END
            ELSE IF @savepointCreado = 1 AND XACT_STATE() = 1 AND @estadoResultado = 0 AND @huboEscritura = 1
            BEGIN
                ROLLBACK TRANSACTION sp_asistencias_toma_masivo;
            END
        END
    END TRY
    BEGIN CATCH
        -- PASO 10: Error: revertir lo propio, relanzar si la transaccion externa quedo condenada; si no, SYS_001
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
            ROLLBACK TRANSACTION sp_asistencias_toma_masivo;
        END

        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    -- PASO 11: Resultado
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado,
        idToma                  = IIF(@estadoResultado = 1, @idTomaDefecto, NULL),
        idSesion                = IIF(@estadoResultado = 1, @idSesion, NULL),
        idGrupo                 = IIF(@estadoResultado = 1, @idGrupo, NULL),
        totalRegistros          = IIF(@estadoResultado = 1, @totalEstudiantes, NULL);
END;
GO
-- >>> schema/stored-procedures/usp_consultar_resumen_tomas_sesion_paginado.sql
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
        CROSS APPLY (SELECT minutosSesion = IIF(s.fechaHoraFin > s.fechaHoraInicio, DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin), 0)) ms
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
-- >>> schema/stored-procedures/usp_consultar_registros_sesion_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_registros_sesion_paginado (PAG-SERVIDOR lote 6, 2026-12-07; GET /sesiones/{sesionId}/registros/paginados)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (THROW 51000 con el mensaje tecnico si la validacion
-- falla: GEN_002, SEC_001, SEC_002, PAG_001). RBAC DOCENTE titular de la sesion y paginacion validados en
-- usp_validar_consulta_sesion_docente_paginada_interno.
-- Detalle de la sesion del docente: matriculas ACTIVAS (MATRICULA/ESTADO_INSCRITA) del grupo con su documento y su ultimo
-- registro de asistencia en la sesion (antes el navegador unia el padron completo con todas las asistencias del grupo y paginaba).
--   codigoRazonCausa: AN, SJC o EX del ultimo detalle de la sesion (fechaRegistroUtc DESC); NULL sin registro.
--   @busqueda: sin tildes ni mayusculas sobre el nombre o el documento. Orden nombreCompleto, idEstudiante.
--   totalRegistros: estudiantes que cumplen la busqueda. @numeroPagina >= 1 y @tamanoPagina entre 1 y PAGINACION/TAMANO_MAXIMO.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_registros_sesion_paginado]
(
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER,
    @idSesion          UNIQUEIDENTIFIER,
    @busqueda          NVARCHAR(100) = NULL,
    @numeroPagina      INT = 1,
    @tamanoPagina      INT = 15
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

        -- PASO 3: Pagina de estudiantes activos con su ultimo registro en la sesion
        SELECT
            idEstudiante     = eg.idEstudiante,
            documento        = CAST(ei.numeroIdentificacion AS NVARCHAR(20)),
            nombreCompleto   = CAST(ei.nombreCompleto AS NVARCHAR(400)),
            codigoRazonCausa = d.codigo,
            totalRegistros   = COUNT(1) OVER()
        FROM dbo.uv_sesion s
        INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idGrupo = s.idGrupo AND eg.codigoEstadoEstudiante = @codigoActiva
        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = eg.idEstudiante
        OUTER APPLY (
            SELECT TOP 1 codigo = rc.codigo
            FROM dbo.uv_asistencia_registro a
            INNER JOIN dbo.uv_detalle_asistencia_registro da ON da.idAsistencia = a.id
            INNER JOIN dbo.uv_razon_causa rc ON rc.id = da.idRazonCausa
            WHERE a.idEstudianteGrupo = eg.id AND a.idSesion = s.id
            ORDER BY da.fechaRegistroUtc DESC, da.id DESC
        ) d
        WHERE s.id = @idSesionDefecto
          AND (UPPER(ei.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
               OR UPPER(CAST(ei.numeroIdentificacion AS NVARCHAR(20))) LIKE @patron ESCAPE N'\')
        ORDER BY ei.nombreCompleto ASC, eg.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 4: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/security/rol_asistencias_runtime_pag_servidor_lote6.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 6 (2026-12-07): toma filtrada con conteos, acciones masivas, resumen y detalle de la sesion paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_asistencias_toma_filtrada_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_asistencias_toma_filtrada_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_marcar_asistencias_toma_masivo', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_marcar_asistencias_toma_masivo] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_resumen_tomas_sesion_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_resumen_tomas_sesion_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_registros_sesion_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_registros_sesion_paginado] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 111 UP: completada';
GO
