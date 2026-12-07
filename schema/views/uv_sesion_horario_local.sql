USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-ZONA-001 (2026-12-06): vista delgada de lectura sobre dbo.SesionHorarioLocal (uso interno de los SP; DENY SELECT al
-- rol runtime en zz_rol_asistencias_runtime_skills_bd_vistas_internas.sql). Las escrituras y las lecturas con bloqueo van
-- a la tabla.
CREATE OR ALTER VIEW [dbo].[uv_sesion_horario_local]
AS
SELECT		idSesion = sesion,
			fechaHoraInicioLocal,
			fechaHoraFinLocal,
			zonaHorariaIana,
			zonaHorariaSqlServer,
			fechaHoraInicioUtcVigente,
			fechaHoraFinUtcVigente,
			fechaRegistroUtc,
			fechaRecalculoUtc,
			idCorrelacion
FROM		dbo.SesionHorarioLocal
GO
