-- ============================================================================
-- MIGRACION DOWN 152: retira los permisos de la depuracion de soportes al rol de la aplicacion
--   Vuelve al estado anterior (el planificador del backend falla con el error 229). No cambia SP ni datos. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 152 DOWN: permisos de la depuracion de soportes';
GO
IF OBJECT_ID(N'dbo.usp_marcar_objeto_soporte_borrado', N'P') IS NOT NULL AND DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NOT NULL
    REVOKE EXECUTE ON [dbo].[usp_marcar_objeto_soporte_borrado] FROM [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_soportes_huerfanos_pendientes_borrado', N'P') IS NOT NULL AND DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NOT NULL
    REVOKE EXECUTE ON [dbo].[usp_consultar_soportes_huerfanos_pendientes_borrado] FROM [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_marcar_soporte_huerfano', N'P') IS NOT NULL AND DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NOT NULL
    REVOKE EXECUTE ON [dbo].[usp_marcar_soporte_huerfano] FROM [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_soportes_borrador_vencidos', N'P') IS NOT NULL AND DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NOT NULL
    REVOKE EXECUTE ON [dbo].[usp_consultar_soportes_borrador_vencidos] FROM [rol_asistencias_runtime];
GO
PRINT 'MIGRACION 152 DOWN: completada';
GO
