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
--   Pagina vacia: una sola fila con idEstudiante NULL que trae los conteos y totalRegistros = total filtrado (0 si nada coincide;
--   mayor que 0 si la pagina pedida queda fuera de rango).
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
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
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
            CAST(CASE WHEN d.idDetalle IS NULL OR rc.codigo = N'SJC' THEN 1 ELSE 0 END AS BIT),
            CAST(CASE WHEN d.idDetalle IS NOT NULL AND rc.codigo = N'SJC' AND d.registradoPorEstudiante = 0
                     AND t.fechaCierreUtc IS NOT NULL AND d.fechaRegistroUtc = t.fechaCierreUtc THEN 1 ELSE 0 END AS BIT)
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

        -- PASO 9: Filtro y busqueda (patron con comodines escapados; sin busqueda CONCAT deja '%%', que acepta cualquier nombre). Los conteos del
        --         PASO 8 ya quedaron calculados sobre toda la toma; aqui @Base se reduce a las filas que cumplen el filtro (el total filtrado
        --         se lee de @Base aunque la pagina pedida quede vacia: PAG-E2E F2).
        SET @patron = CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%');
        DELETE b
        FROM @Base b
        WHERE NOT EXISTS (
            SELECT 1 FROM @Base c
            WHERE c.idEstudiante = b.idEstudiante
              AND (@filtro IS NULL OR @filtro = 'TODOS'
                   OR (@filtro = 'SIN' AND c.codigoRazonCausa IS NULL)
                   OR (@filtro = 'POR_VALIDAR' AND c.esFaltante = 1)
                   OR (@filtro IN ('AN', 'SJC', 'EX') AND c.codigoRazonCausa = @filtro))
              AND (UPPER(c.nombreCompletoEstudiante) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'));

        SET @offset = (@numeroPagina - 1) * @tamanoPagina;
        INSERT INTO @Pagina (idEstudiante, nombreCompletoEstudiante, codigoRazonCausa, registradoPorEstudiante, fechaRegistroUtc,
                             esFaltante, fueMarcadoAlCerrar, totalRegistros)
        SELECT b.idEstudiante, b.nombreCompletoEstudiante, b.codigoRazonCausa, b.registradoPorEstudiante, b.fechaRegistroUtc,
               b.esFaltante, b.fueMarcadoAlCerrar, COUNT(1) OVER()
        FROM @Base b
        ORDER BY b.nombreCompletoEstudiante ASC, b.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 10: Sin filas en la pagina: una fila sin estudiante que lleva los conteos y el total filtrado (con la pagina fuera de rango
        --          el total no es 0: PAG-E2E F2)
        IF NOT EXISTS (SELECT 1 FROM @Pagina)
        BEGIN
            INSERT INTO @Pagina (totalRegistros) SELECT COUNT(1) FROM @Base;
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
