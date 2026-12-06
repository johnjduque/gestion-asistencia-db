USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-ZONA-001 (2026-12-06): el job diario del backend (RecalculoSesionesFuturasZonaScheduler) ejecuta
-- usp_recalcular_sesiones_futuras_zona. Sin DML directo sobre dbo.SesionHorarioLocal: solo escribe el SP.
-- La vista uv_sesion_horario_local es interna (DENY SELECT en zz_rol_asistencias_runtime_skills_bd_vistas_internas.sql).
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_recalcular_sesiones_futuras_zona', N'P') IS NOT NULL
    GRANT EXECUTE ON [dbo].[usp_recalcular_sesiones_futuras_zona] TO [rol_asistencias_runtime];
GO
IF OBJECT_ID(N'dbo.SesionHorarioLocal', N'U') IS NOT NULL
    DENY INSERT, UPDATE, DELETE ON [dbo].[SesionHorarioLocal] TO [rol_asistencias_runtime];
GO
