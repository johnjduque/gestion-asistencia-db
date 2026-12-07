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
