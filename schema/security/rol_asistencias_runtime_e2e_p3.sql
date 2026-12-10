USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E P3 (2026-12-10): indicadores de facultades y destinatarios del aviso de festivos del administrador.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_indicadores_facultades', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_indicadores_facultades] TO [rol_asistencias_runtime];
GO

IF OBJECT_ID(N'dbo.usp_consultar_destinatarios_festivos_aplicados', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_destinatarios_festivos_aplicados] TO [rol_asistencias_runtime];
GO
