-- ============================================================================
-- MIGRACION DOWN 107: hora local + zona de las sesiones futuras (UTC-ZONA-001)
--   Recomendacion del asesor (2026-12-06): un evento futuro con lugar se guarda como hora local + NOMBRE de la zona
--   (no solo el instante UTC ni el desfase), para recalcular el instante si cambian las reglas de la zona.
--   Retira el job, la vista y la tabla (las filas de dbo.SesionHorarioLocal se pierden; dbo.Sesion conserva sus instantes UTC).
--   Contrato: docs/work-items/UTC-ZONA-001-sesiones-futuras/CONTRACT.md. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 107 DOWN: hora local + zona de las sesiones futuras (UTC-ZONA-001)';
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_recalcular_sesiones_futuras_zona];
GO
DROP VIEW IF EXISTS [dbo].[uv_sesion_horario_local];
GO
IF OBJECT_ID(N'dbo.SesionHorarioLocal', N'U') IS NOT NULL
    DROP TABLE [dbo].[SesionHorarioLocal];
GO
PRINT 'MIGRACION 107 DOWN: completada';
GO
