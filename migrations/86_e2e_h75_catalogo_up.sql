-- ============================================================================
-- MIGRACION UP 86: H-75 de la campana E2E 2026-11-30 (nombres del catalogo sin pulir), prioridad baja.
--   1. dbo.Componente: basicas, especificas, institucionales, electivas -> Básicas, Específicas, Institucionales, Electivas (por id).
--      dbo.Area: Ingenieria de Software (ISW) -> Ingeniería de Software (por id). El Frontend muestra el nombre tal cual.
--   2. usp_resolver_area_componente_asignatura_interno compara codigo y nombre con COLLATE Latin1_General_CI_AI (sin distinguir
--      mayusculas ni tildes): los callers y pruebas que aun pasan el nombre viejo (especificas, Ingenieria de Software) siguen
--      resolviendo al mismo registro que el nombre nuevo. Un valor inexistente sigue rechazado con GEN_001.
--   La linea base historica (01_gestionasistenciadb.sql) no se toca: esta migracion la corrige. Seed: schema/seed/11_institucion_infraestructura.sql.
-- Idempotente (UPDATE por id y CREATE OR ALTER). Down: 86_e2e_h75_catalogo_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 86 UP: nombres del catalogo (H-75)';
GO
UPDATE c SET c.nombre = v.nombre
FROM dbo.Componente c
INNER JOIN (VALUES
    (CAST('63A26358-4651-4A3B-8B94-9481DDA60EC6' AS UNIQUEIDENTIFIER), N'Básicas'),
    (CAST('412B5540-4CA2-4746-9476-E1DEC7B42BDB' AS UNIQUEIDENTIFIER), N'Institucionales'),
    (CAST('04ED2BC1-2C56-4116-855F-E2789125FBD2' AS UNIQUEIDENTIFIER), N'Específicas'),
    (CAST('9A0EFAA3-9840-4FE3-BC04-048FD0E83C4E' AS UNIQUEIDENTIFIER), N'Electivas')
) AS v (id, nombre) ON v.id = c.id
WHERE c.nombre COLLATE Latin1_General_BIN2 <> v.nombre;
GO
UPDATE dbo.Area SET nombre = N'Ingeniería de Software'
WHERE id = 'C1D2E3F4-0000-0000-0000-000000000001' AND nombre COLLATE Latin1_General_BIN2 <> N'Ingeniería de Software';
GO
-- ============================================================================
-- usp_resolver_area_componente_asignatura_interno (P5, 2026-11-04)
--
-- Resuelve el area y el componente de una asignatura por coincidencia EXACTA (sin distinguir mayusculas, tildes ni espacios
-- extremos: Latin1_General_CI_AI, E2E H-75) con el codigo o el nombre registrados en uv_area y uv_componente. Decision de John (2026-11-04): nunca se
-- asigna un area o un componente "cualquiera"; si el valor no existe en la tabla se rechaza con GEN_001.
-- Lo comparten usp_crear_asignatura (ambos obligatorios) y usp_actualizar_asignatura (opcionales: si el valor llega
-- vacio, no se resuelve y el OUTPUT queda NULL para conservar el actual).
-- Solo lectura: no abre transaccion. Expone el triplete OUTPUT (skill procedimientos-internos-condiciones).
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_resolver_area_componente_asignatura_interno]
(
    @area                    NVARCHAR(100),
    @componente              NVARCHAR(100),
    @obligatorios            BIT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idArea                  UNIQUEIDENTIFIER OUTPUT,
    @idComponente            UNIQUEIDENTIFIER OUTPUT,
    @mensajeUsuarioResultado NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado NVARCHAR(4000) OUTPUT,
    @estadoResultado         BIT OUTPUT
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @areaDefecto          NVARCHAR(100) = UPPER(TRIM(@area));
    DECLARE @componenteDefecto    NVARCHAR(100) = UPPER(TRIM(@componente));
    DECLARE @entidadFaltante      NVARCHAR(50);

    SELECT
        @idArea = NULL,
        @idComponente = NULL,
        @mensajeUsuarioResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @mensajeTecnicoResultado = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA'),
        @estadoResultado = 1;

BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- PASO 1: Area por codigo o nombre exactos
        IF @areaDefecto IS NOT NULL AND @areaDefecto <> ''
        BEGIN
            SELECT @idArea = a.id FROM dbo.uv_area a
            WHERE UPPER(TRIM(a.codigo)) COLLATE Latin1_General_CI_AI = @areaDefecto COLLATE Latin1_General_CI_AI
               OR UPPER(TRIM(a.nombre)) COLLATE Latin1_General_CI_AI = @areaDefecto COLLATE Latin1_General_CI_AI;
        END
        IF @idArea IS NULL AND (@obligatorios = 1 OR (@areaDefecto IS NOT NULL AND @areaDefecto <> ''))
        BEGIN
            SET @entidadFaltante = N'área de conocimiento';
        END

        -- PASO 2: Componente por codigo o nombre exactos (BAS, INS, ESP)
        IF @entidadFaltante IS NULL AND @componenteDefecto IS NOT NULL AND @componenteDefecto <> ''
        BEGIN
            SELECT @idComponente = c.id FROM dbo.uv_componente c
            WHERE UPPER(TRIM(c.codigo)) COLLATE Latin1_General_CI_AI = @componenteDefecto COLLATE Latin1_General_CI_AI
               OR UPPER(TRIM(c.nombre)) COLLATE Latin1_General_CI_AI = @componenteDefecto COLLATE Latin1_General_CI_AI;
        END
        IF @entidadFaltante IS NULL AND @idComponente IS NULL
           AND (@obligatorios = 1 OR (@componenteDefecto IS NOT NULL AND @componenteDefecto <> ''))
        BEGIN
            SET @entidadFaltante = N'componente de formación';
        END

        -- PASO 3: Rechazo si alguno no existe (GEN_001)
        IF @entidadFaltante IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001',
                @p_param1 = @entidadFaltante,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', CAST(@idCorrelacionDefecto AS NVARCHAR(50)));
            SELECT @estadoResultado = 0, @idArea = NULL, @idComponente = NULL;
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
