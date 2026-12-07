-- ============================================================================
-- MIGRACION UP 109: paginacion en servidor, lote 3 (facultades, decanos y areas)
--   PAG-SERVIDOR (decision de John 2026-12-06: todas las tablas paginan y filtran en la BD).
--   Crea usp_consultar_facultades_resumen_paginado, usp_consultar_decanos_paginado y usp_consultar_areas_paginado y concede EXECUTE al
--   rol runtime. Reaplica uv_decano_identidad y uv_decano con su definicion vigente de schema/ (las columnas de nombres separados,
--   correo y TipoIdentificacion se agregaron en schema sin migracion; una BD creada solo con migraciones no las tenia y el SP de
--   decanos las lee). No cambia SP
--   existentes. Contrato: docs/work-items/PAG-SERVIDOR/CONTRACT.md.
--   Down: 109_pag_servidor_lote3_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 109 UP: paginacion en servidor, lote 3 (facultades, decanos y areas)';
GO
-- >>> schema/stored-procedures/usp_consultar_facultades_resumen_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_facultades_resumen_paginado (PAG-SERVIDOR lote 3, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Admin -> Facultades con la busqueda, el estado y la paginacion resueltos en la BD (antes /admin/facultades devolvia todas y el
-- navegador filtraba). Mismas columnas y orden que la lista completa (uv_facultad_resumen: institucion, facultad, id).
-- @busqueda: sin tildes ni mayusculas sobre el nombre de la facultad o del decano.
-- @estaActiva: 1 activas, 0 inactivas, NULL todas.
-- Validacion compartida (correlacion, ejecutor, RBAC AD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_facultades_resumen_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estaActiva     BIT              = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: patron de busqueda (comodines escapados)
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

        -- PASO 4: filas filtradas y paginadas
        SELECT  id                      = f.id,
                nombreFacultad          = f.nombreFacultad,
                idInstitucion           = f.idInstitucion,
                nombreInstitucion       = f.nombreInstitucion,
                idDecano                = f.idDecano,
                nombreCompletoDecano    = f.nombreCompletoDecano,
                estaActivaFacultad      = CAST(f.estaActivaFacultad AS BIT),
                estaActivaTextoFacultad = f.estaActivaTextoFacultad,
                totalProgramas          = f.totalProgramas,
                totalEstudiantes        = f.totalEstudiantes,
                totalRegistros          = COUNT(*) OVER()
        FROM    dbo.uv_facultad_resumen f
        WHERE   (@patron IS NULL
                 OR UPPER(f.nombreFacultad) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(f.nombreCompletoDecano) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estaActiva IS NULL OR CAST(f.estaActivaFacultad AS BIT) = @estaActiva)
        ORDER BY f.nombreInstitucion, f.nombreFacultad, f.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/views/uv_decano_identidad.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW [dbo].[uv_decano_identidad]
AS
SELECT		d.id,
			idUsuario = u.id,
			u.numeroIdentificacion,
			u.nombreCompleto,
			u.estaActivoUsuario,
			-- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
			u.primerNombre,
			u.segundoNombre,
			u.primerApellido,
			u.segundoApellido,
			-- Correo y tipo de documento (codigo corto: CC, TI...), al final para no mover las columnas previas
			u.correo,
			u.TipoIdentificacion

FROM		Decano d
INNER JOIN	uv_usuario u 
ON			d.usuario = u.id
GO
-- >>> schema/views/uv_decano.sql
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
-- >>> schema/stored-procedures/usp_consultar_decanos_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_decanos_paginado (PAG-SERVIDOR lote 3, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Admin -> Decanos e inicio del administrador con la busqueda, el estado y la paginacion resueltos en la BD (antes /admin/decanos
-- devolvia todos). Mismas columnas y orden que la lista completa (uv_decano: nombre completo, id), con UNA fila por decano (como lo
-- muestra el portal): si el decano lo es de varias facultades se toma la de nombre alfabeticamente primero.
-- @busqueda: sin tildes ni mayusculas sobre nombres, apellidos, nombre completo, facultad o numero de documento.
-- @estaActivo: 1 activos, 0 inactivos, NULL todos (estado efectivo del rol: estaActivoDecano).
-- Validacion compartida (correlacion, ejecutor, RBAC AD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_decanos_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @estaActivo     BIT              = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: patron de busqueda (comodines escapados)
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

        -- PASO 4: filas filtradas y paginadas
        SELECT  id                   = d.id,
                idUsuario            = d.idUsuario,
                numeroIdentificacion = d.numeroIdentificacion,
                nombreCompleto       = d.nombreCompleto,
                idFacultad           = d.idFacultad,
                nombreFacultad       = d.nombreFacultad,
                estaActivoDecano     = CAST(d.estaActivoDecano AS BIT),
                primerNombre         = d.primerNombre,
                segundoNombre        = d.segundoNombre,
                primerApellido       = d.primerApellido,
                segundoApellido      = d.segundoApellido,
                correo               = d.correo,
                tipoIdentificacion   = d.TipoIdentificacion,
                totalRegistros       = COUNT(*) OVER()
        FROM    (SELECT u.id, u.idUsuario, u.numeroIdentificacion, u.nombreCompleto, u.idFacultad, u.nombreFacultad,
                        u.estaActivoDecano, u.primerNombre, u.segundoNombre, u.primerApellido, u.segundoApellido, u.correo,
                        u.TipoIdentificacion,
                        orden = ROW_NUMBER() OVER (PARTITION BY u.id ORDER BY u.nombreFacultad, u.idFacultad)
                 FROM dbo.uv_decano u) d
        WHERE   d.orden = 1
          AND   (@patron IS NULL
                 OR UPPER(d.nombreCompleto) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(d.nombreFacultad) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(CAST(d.numeroIdentificacion AS NVARCHAR(50))) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
          AND   (@estaActivo IS NULL OR CAST(d.estaActivoDecano AS BIT) = @estaActivo)
        ORDER BY d.nombreCompleto, d.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_consultar_areas_paginado.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_consultar_areas_paginado (PAG-SERVIDOR lote 3, 2026-12-07)
--
-- Clasificacion: NON_GOLDEN_PATH_EXTENSION, READ_QUERY_RESULTSET paginado (PAG_001 + totalRegistros).
-- Areas de conocimiento (catalogo de solo consulta) con la busqueda y la paginacion resueltas en la BD (antes /admin/areas devolvia
-- todas y la pestana Areas del decano filtraba en el navegador). Mismas columnas y orden que la lista completa (uv_area: nombre, id).
-- @busqueda: sin tildes ni mayusculas sobre el codigo o el nombre del area.
-- Validacion compartida (correlacion, ejecutor, RBAC AD,DE,CD, PAG_001) en usp_validar_consulta_paginada_sin_contexto_interno (no lee
-- vistas uv_auth_*, por eso no fija ni restaura el contexto de sesion); THROW 51000 si falla.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_areas_paginado]
(
    @idUsuario      UNIQUEIDENTIFIER,
    @busqueda       NVARCHAR(100)    = NULL,
    @numeroPagina   INT              = 1,
    @tamanoPagina   INT              = 20,
    @idCorrelacion  UNIQUEIDENTIFIER
)
AS
    DECLARE @idUsuarioValidado       UNIQUEIDENTIFIER;
    DECLARE @offset                  INT;
    DECLARE @patron                  NVARCHAR(220);
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: ejecutor con perfil AD,DE,CD y paginacion
        EXEC dbo.usp_validar_consulta_paginada_sin_contexto_interno
            @idUsuarioEjecutor = @idUsuario, @idCorrelacion = @idCorrelacion, @codigoPerfilRequerido = 'AD,DE,CD',
            @numeroPagina = @numeroPagina, @tamanoPagina = @tamanoPagina,
            @idUsuarioValidado = @idUsuarioValidado OUTPUT, @offset = @offset OUTPUT,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        -- PASO 2: rechazo de validacion: se propaga al llamador
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 3: patron de busqueda (comodines escapados)
        SET @patron = IIF(NULLIF(TRIM(@busqueda), N'') IS NULL, NULL,
            CONCAT(N'%', REPLACE(REPLACE(REPLACE(UPPER(TRIM(@busqueda)), N'\', N'\\'), N'%', N'\%'), N'_', N'\_'), N'%'));

        -- PASO 4: filas filtradas y paginadas
        SELECT  id             = a.id,
                codigo         = a.codigo,
                nombre         = a.nombre,
                estaActivaArea = CAST(a.estaActivaArea AS BIT),
                totalRegistros = COUNT(*) OVER()
        FROM    dbo.uv_area a
        WHERE   (@patron IS NULL
                 OR UPPER(a.codigo) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\'
                 OR UPPER(a.nombre) COLLATE Latin1_General_100_CI_AI LIKE @patron ESCAPE N'\')
        ORDER BY a.nombre, a.id
        OFFSET @offset ROWS FETCH NEXT @tamanoPagina ROWS ONLY;
    END TRY
    BEGIN CATCH
        -- PASO 5: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO
-- >>> schema/security/rol_asistencias_runtime_pag_servidor_lote3.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 3 (2026-12-07): facultades, decanos y areas paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_facultades_resumen_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_facultades_resumen_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_decanos_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_decanos_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_areas_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_areas_paginado] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 109 UP: completada';
GO
