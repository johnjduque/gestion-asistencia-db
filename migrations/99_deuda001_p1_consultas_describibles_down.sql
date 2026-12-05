-- ============================================================================
-- MIGRACION DOWN 99: consultas de parametros describibles (DEUDA-001 P1: TD-080)
--   Restaura las tres definiciones anteriores y elimina usp_validar_consulta_paginada_sin_contexto_interno. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 99 DOWN: consultas de parametros describibles (DEUDA-001 P1: TD-080)';
GO
-- >>> schema/stored-procedures/usp_validar_consulta_paginada_interno.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_validar_consulta_paginada_interno (HU112/HU128/HU143/HU157, 2026-11-02)
--
-- Validacion compartida de las consultas paginadas de solo lectura (skill procedimientos-internos-condiciones,
-- REC4 #2: la secuencia repetida ejecutor, RBAC y parametros se extrae a un usp_validar_*_interno con el triplete):
--   * idCorrelacion presente (usp_validar_id_correlacion_esta_presente_interno);
--   * ejecutor obligatorio (VAL_001);
--   * perfil del ejecutor dentro de @codigoPerfilRequerido (SEC_001, usp_validar_permiso_rbac_usuario_interno);
--   * pagina >= 1 y tamano entre 1 y PAGINACION.TAMANO_MAXIMO (PAG_001).
-- Si todo es valido fija el SESSION_CONTEXT del ejecutor para las vistas uv_auth_* (el caller captura el previo y lo
-- restaura) y devuelve el ejecutor normalizado y el desplazamiento de la pagina. El caller hace THROW con el mensaje
-- tecnico cuando @estadoResultado = 0. Solo lectura: no abre transaccion ni usa XACT_ABORT.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_validar_consulta_paginada_interno]
(
    @idUsuarioEjecutor       UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @codigoPerfilRequerido   NVARCHAR(50),
    @numeroPagina            INT,
    @tamanoPagina            INT,
    @idUsuarioValidado       UNIQUEIDENTIFIER OUTPUT,
    @offset                  INT OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGuidVacio          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(NULL, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @tamanoMaximo         INT = TRY_CAST(dbo.ufn_obtener_parametro('PAGINACION', 'TAMANO_MAXIMO') AS INT);

    SELECT
        @idUsuarioValidado = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION'),
        @offset = NULL,
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: idCorrelacion presente
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio (VAL_001)
        IF @estadoResultado = 1 AND (@idUsuarioValidado IS NULL OR @idUsuarioValidado = @idGuidVacio)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'VAL_001',
                @p_param1 = 'UsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 3: Perfil del ejecutor (SEC_001)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioValidado,
                @codigoPerfilRequerido = @codigoPerfilRequerido,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Pagina y tamano validos (PAG_001)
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
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 5: Desplazamiento y contexto del ejecutor para las vistas uv_auth_*
        IF @estadoResultado = 1
        BEGIN
            SET @offset = (@numeroPagina - 1) * @tamanoPagina;
            EXEC dbo.usp_establecer_contexto_usuario_ejecutor
                @p_idUsuario = @idUsuarioValidado;
        END
    END TRY
    BEGIN CATCH
        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_cambios_parametro_paginado.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_cambios_parametro_paginado (CULM-001 D.3, HU168; CONTRACT v2 §4.2, parte diferible)
--
-- Historial de cambios de un parametro (CambioParametro) del mas reciente al mas antiguo: valor anterior y nuevo, motivo,
-- ejecutor, correlacion y fecha UTC. El parametro debe existir (PRM_002). Solo perfil ADMINISTRADOR; [SUPUESTO-D-16]: con
-- mas de una Institucion activa falla con PRM_012. Resultset READ_QUERY_RESULTSET (filas + totalRegistros); las fallas de
-- validacion se propagan con THROW. Sin XACT_ABORT; restaura el SESSION_CONTEXT.
-- ============================================================================
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO n y PASO en el CATCH.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_cambios_parametro_paginado]
(
    @idUsuarioEjecutor  UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idParametro        UNIQUEIDENTIFIER,
    @numeroPagina       INT,
    @tamanoPagina       INT
)
AS
    DECLARE @idUsuario               UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @idCorrelacionDefecto    UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @contextoPrevio          SQL_VARIANT = SESSION_CONTEXT(N'idUsuarioEjecutor');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: correlacion, ejecutor, perfil ADMINISTRADOR y paginacion; fija el contexto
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

        -- PASO 2: una sola institucion activa (PRM_012)
        IF @estadoResultado = 1 AND (SELECT COUNT(1) FROM dbo.uv_institucion WHERE estaActivaInstitucion = 1) <> 1
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PRM_012',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 3: parametro existente (PRM_002)
        IF @estadoResultado = 1 AND (@idParametro IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.uv_parametro WHERE id = @idParametro))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PRM_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SET @estadoResultado = 0;
        END

        -- PASO 4: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END;

        -- PASO 5: cambios del parametro, paginados
        SELECT
            c.id,
            c.idParametro,
            c.grupo,
            c.clave,
            c.valorAnterior,
            c.valorNuevo,
            c.motivo,
            c.idUsuarioEjecutor,
            c.nombreEjecutor,
            c.idCorrelacion,
            c.fechaCambioUtc,
            totalRegistros = COUNT(*) OVER()
        FROM dbo.uv_cambio_parametro c
        WHERE c.idParametro = @idParametro
        ORDER BY c.fechaCambioUtc DESC, c.id ASC
        OFFSET @offset ROWS
        FETCH NEXT @tamanoPagina ROWS ONLY;

        -- PASO 6: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): restaurar el contexto previo y propagar el error al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
-- >>> schema/stored-procedures/usp_consultar_parametros_paginado.sql (version anterior)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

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
-- SKILLS-BD lote 14 (2026-11-26, objeto congelado, decision D5): PASO en el CATCH e IIF en lugar de ISNULL sobre el parametro.
-- Misma firma, mismo resultset y mismos codigos; el hash del manifiesto se actualiza en el mismo commit.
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
    DECLARE @soloEditablesFiltro     BIT = IIF(@soloEditables IS NULL, 1, @soloEditables);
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

        -- PASO 4: restaurar el contexto de sesion previo
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): restaurar el contexto previo y propagar el error al llamador,
        -- que lo traduce a SYS_001 (sin triplete propio).
        EXEC sys.sp_set_session_context @key = N'idUsuarioEjecutor', @value = @contextoPrevio, @read_only = 0;
        THROW;
    END CATCH;
END;
GO
DROP PROCEDURE IF EXISTS dbo.usp_validar_consulta_paginada_sin_contexto_interno;
GO
PRINT 'MIGRACION 99 DOWN: completada';
GO
