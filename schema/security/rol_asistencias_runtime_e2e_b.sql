USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-11-30, paquete B: el validador interno de la sesion extraordinaria solo se alcanza por encadenamiento de propiedad
-- desde usp_crear_sesion_interno y usp_actualizar_sesion_interno; el rol runtime no lo ejecuta directo.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO
IF OBJECT_ID(N'dbo.usp_validar_sesion_extraordinaria_interno', N'P') IS NULL
    THROW 52781, 'E2E_B_RUNTIME: usp_validar_sesion_extraordinaria_interno requerido ausente.', 1;
GO
DENY EXECUTE ON [dbo].[usp_validar_sesion_extraordinaria_interno] TO [rol_asistencias_runtime];
GO
