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
                OR @tamanoMaximo IS NULL OR @tamanoPagina > @tamanoMaximo
                OR (CAST(@numeroPagina AS BIGINT) - 1) * @tamanoPagina > 2147483647)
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
