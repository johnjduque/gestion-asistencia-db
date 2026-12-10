USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU065: una fila por sesion con su estado de cumplimiento (D4, D7). Consume uv_sesion_v2 (procedencia temporal) y
-- uv_grupo_programa; no altera las vistas congeladas.
-- CULM-001 B.1 (CONTRACT §2.6): una sesion cancelada (dbo.SesionCancelacion, por el docente o por festivo) sale de la
-- vista y con ello de sesionesProgramadas, vencidas, ejecutadas, cumplimiento, progreso de calendario y tendencia.
-- Columnas sin cambio.
-- CULM-001 B.2 (CONTRACT §2.6, [SUPUESTO-B-06]): tieneRegistroAsistencia = existe Asistencia O existe TomaAsistencia (una toma
-- QR abierta y cerrada sin lecturas cuenta como sesion ejecutada); columnas nuevas totalTomas y horasSesion.
-- CULM-001 B2NM: sin idPrograma (1 fila por sesion); el programa se resuelve con EXISTS uv_grupo_programa.
-- ATA D2 (ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS B): columna nueva AL FINAL cuentaParaPeriodo = 1 si la sesion no es una solicitud de sesion
-- extraordinaria pendiente ni rechazada (EstadoSolicitudSesion.esAprobada = 0: sin literales de catalogo). Sin solicitud (generadas y
-- manuales anteriores a DEC-065) o aprobada cuenta. Las canceladas ya salen de la vista. Es el denominador de la pérdida (horas del periodo).
CREATE OR ALTER VIEW [dbo].[uv_cumplimiento_sesion_grupo]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        idPeriodoAcademico = g.idPeriodoAcademico,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        estaVencida = CAST(CASE WHEN s.procedenciaTemporal IS NOT NULL AND s.fechaHoraFin <= SYSUTCDATETIME() THEN 1 ELSE 0 END AS BIT),
        procedenciaIndeterminada = CAST(CASE WHEN s.procedenciaTemporal IS NULL THEN 1 ELSE 0 END AS BIT),
        tieneRegistroAsistencia = CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.uv_asistencia a WHERE a.idSesion = s.id)
                                           OR EXISTS (SELECT 1 FROM dbo.TomaAsistencia t WHERE t.sesion = s.id) THEN 1 ELSE 0 END AS BIT),
        totalTomas = (SELECT COUNT(1) FROM dbo.TomaAsistencia t WHERE t.sesion = s.id),
        horasSesion = dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin),
        cuentaParaPeriodo = CAST(CASE WHEN esol.id IS NULL OR esol.esAprobada = 1 THEN 1 ELSE 0 END AS BIT)
FROM    dbo.uv_sesion_v2 s
INNER JOIN dbo.uv_grupo g
ON      g.id = s.idGrupo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
WHERE   NOT EXISTS (SELECT 1 FROM dbo.SesionCancelacion sc WHERE sc.sesion = s.id)
GO
