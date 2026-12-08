USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 6 (2026-12-07): toma filtrada con conteos, acciones masivas, resumen y detalle de la sesion paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_asistencias_toma_filtrada_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_asistencias_toma_filtrada_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_marcar_asistencias_toma_masivo', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_marcar_asistencias_toma_masivo] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_resumen_tomas_sesion_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_resumen_tomas_sesion_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_registros_sesion_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_registros_sesion_paginado] TO [rol_asistencias_runtime];
GO
