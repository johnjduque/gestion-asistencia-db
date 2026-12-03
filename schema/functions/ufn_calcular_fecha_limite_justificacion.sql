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
