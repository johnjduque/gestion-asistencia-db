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
        RETURN CASE WHEN @fechaHoraInicio <= @ahora THEN 1 ELSE 0 END;

    IF @zonaHoraria IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaHoraria)
        RETURN NULL;

    RETURN CASE WHEN @fechaHoraInicio <= CAST(@ahora AT TIME ZONE 'UTC' AT TIME ZONE @zonaHoraria AS DATETIME2) THEN 1 ELSE 0 END;
END;
GO
