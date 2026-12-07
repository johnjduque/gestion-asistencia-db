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
-- falla: GEN_002, SEC_001, SEC_002, PAG_001). RBAC DOCENTE titular de la sesion (usp_validar_docente_titular_sesion_interno).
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
    DECLARE @tamanoMaximo     INT = dbo.ufn_obtener_parametro_int(NULL, 'PAGINACION', 'TAMANO_MAXIMO');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000);
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000);
    DECLARE @estadoResultado BIT;
    DECLARE @patron NVARCHAR(220);
    DECLARE @offset INT;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500);
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Validar correlacion, ejecutor y docente titular de la sesion
        EXEC dbo.usp_validar_docente_titular_sesion_interno
            @idSesion = @idSesion, @idUsuarioEjecutor = @idUsuarioEjecutor, @idCorrelacion = @idCorrelacion,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: Validar paginacion (PAG_001)
        IF @estadoResultado = 1
           AND (@numeroPagina IS NULL OR @numeroPagina < 1 OR @tamanoPagina IS NULL OR @tamanoPagina < 1
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo)
        BEGIN
            SELECT @p1 = CONVERT(NVARCHAR(20), @numeroPagina), @p2 = CONVERT(NVARCHAR(20), @tamanoPagina);
            EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PAG_001', @p_param1 = @p1, @p_param2 = @p2,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @estadoResultado = 0;
        END
        -- PASO 3: Rechazo de validacion: se lanza con el detalle tecnico
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 4: Patron de busqueda (comodines escapados) y desplazamiento
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));
        SET @offset = (@numeroPagina - 1) * @tamanoPagina;

        -- PASO 5: Pagina de estudiantes activos con su ultimo registro en la sesion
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
          AND (@patron IS NULL
               OR UPPER(ei.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
               OR UPPER(CAST(ei.numeroIdentificacion AS NVARCHAR(20))) LIKE @patron ESCAPE N'\')
        ORDER BY ei.nombreCompleto ASC, eg.idEstudiante ASC
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
