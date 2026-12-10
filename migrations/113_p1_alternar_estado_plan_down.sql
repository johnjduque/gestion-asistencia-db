-- ============================================================================
-- MIGRACION DOWN 113: alternar el estado del plan de estudios de forma atomica (E2E P1, V2B-011)
--   Crea usp_alternar_estado_plan_estudio (bloqueo UPDLOCK, HOLDLOCK sobre el plan; invoca usp_cambiar_estado_plan_estudio dentro de la
--   misma transaccion) y concede EXECUTE al rol runtime. Dos alternancias concurrentes ya no se pierden.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION DOWN 113: alternar el estado del plan de estudios de forma atomica';
GO
IF OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio', N'P') IS NOT NULL
    REVOKE EXECUTE ON [dbo].[usp_alternar_estado_plan_estudio] FROM [rol_asistencias_runtime];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_alternar_estado_plan_estudio];
GO
PRINT 'MIGRACION DOWN 113: completada';
GO
