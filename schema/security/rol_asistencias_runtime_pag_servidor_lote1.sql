USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- PAG-SERVIDOR lote 1 (2026-12-06): "Mis grupos" del docente y "Mis materias" del estudiante paginados en la BD.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_consultar_grupos_docente_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_grupos_docente_paginado] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.usp_consultar_materias_estudiante_paginado', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_consultar_materias_estudiante_paginado] TO [rol_asistencias_runtime];
GO
