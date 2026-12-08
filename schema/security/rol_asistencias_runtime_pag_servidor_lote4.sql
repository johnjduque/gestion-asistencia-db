USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 4 (2026-12-07): periodos y historial de cierres masivos paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_periodos_academicos_consulta_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_periodos_academicos_consulta_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_historial_cierres_masivos_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_historial_cierres_masivos_paginado] TO [rol_asistencias_runtime];
GO
