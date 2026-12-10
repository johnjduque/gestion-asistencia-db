USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E H-46 (paquete G): 1 si la sesion ya tiene asistencia registrada o una toma (aunque no tenga lecturas), 0 si no, 0 para una sesion
-- inexistente o NULL. Es LA regla que impide cancelar una sesion (usp_cancelar_sesion, usp_cancelar_sesion_coordinador: SES_012 o SES_016
-- segun la ventana de registro) y la bandera uv_sesion_estado.tieneAsistencia que consume el Frontend para no ofrecer "Cancelar sesion".
CREATE OR ALTER FUNCTION [dbo].[ufn_sesion_tiene_asistencia]
(
    @idSesion UNIQUEIDENTIFIER
)
RETURNS BIT
AS
BEGIN
    RETURN CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.Asistencia a WHERE a.sesion = @idSesion)
                    OR EXISTS (SELECT 1 FROM dbo.TomaAsistencia t WHERE t.sesion = @idSesion) THEN 1 ELSE 0 END AS BIT);
END;
GO
