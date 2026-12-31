USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- Depuracion de soportes (DEUDA-001 D-04 y DEUDA-002 TD-130): el planificador del backend marca los borradores vencidos como huerfanos
-- y confirma el borrado de sus objetos. Las migraciones 98 y 105 crearon los cuatro SP sin permiso para el rol de la aplicacion.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_soportes_borrador_vencidos', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_soportes_borrador_vencidos] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_marcar_soporte_huerfano', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_marcar_soporte_huerfano] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_soportes_huerfanos_pendientes_borrado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_marcar_objeto_soporte_borrado] TO [rol_asistencias_runtime];
GO
