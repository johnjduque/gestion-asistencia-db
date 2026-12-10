USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E P2 V2B-135 (2026-12-10; migracion 116): 1 si la sesion esta en curso (inicio <= ahora < fin), 0 si aun no empieza o ya termino, NULL si no se
-- puede decidir. Misma convencion de procedencia que ufn_sesion_inicio_ya_paso: con procedencia confirmada los DATETIME2 son instantes UTC y se
-- comparan con SYSUTCDATETIME(); con procedencia NULL (v1) son hora local de TIEMPO/ZONA_HORARIA_SQLSERVER. Fail-closed: zona ausente o
-- desconocida (solo necesaria para v1), inicio o fin NULL devuelven NULL. Sin acceso a tablas de negocio.
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_esta_en_curso]
(
    @fechaHoraInicio     DATETIME2,
    @fechaHoraFin        DATETIME2,
    @procedenciaTemporal NVARCHAR(24)
)
RETURNS BIT
AS
BEGIN
    DECLARE @zonaHoraria SYSNAME = CONVERT(SYSNAME, dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_SQLSERVER'));
    DECLARE @ahora       DATETIME2 = SYSUTCDATETIME();

    IF @fechaHoraInicio IS NULL OR @fechaHoraFin IS NULL
        RETURN NULL;

    IF @procedenciaTemporal IS NOT NULL
        RETURN CASE WHEN @fechaHoraInicio <= @ahora AND @ahora < @fechaHoraFin THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END;

    IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        RETURN NULL;

    SET @ahora = CAST(@ahora AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2);
    RETURN CASE WHEN @fechaHoraInicio <= @ahora AND @ahora < @fechaHoraFin THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END;
END;
GO
