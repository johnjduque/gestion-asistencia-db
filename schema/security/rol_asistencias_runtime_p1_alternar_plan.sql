USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E V2B-011 (migracion 113): EXEC del SP publico que alterna el estado del plan de estudios de forma atomica. Aditivo e idempotente.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio', N'P') IS NULL
    THROW 52150, 'P1_RUNTIME_GRANT: usp_alternar_estado_plan_estudio requerido ausente.', 1;
GO

GRANT EXECUTE ON [dbo].[usp_alternar_estado_plan_estudio] TO [rol_asistencias_runtime];
GO
