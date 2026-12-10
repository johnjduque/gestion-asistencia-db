USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.1 (CONTRACT §2.5): una fila por sesion (sobre uv_sesion_v2, que no se modifica) con su estado de
-- cancelacion (dbo.SesionCancelacion, LEFT) y la ventana de registro con tolerancia:
--   ventanaAperturaUtc = inicio - ASISTENCIA/TOLERANCIA_MINUTOS (NULL si la procedencia temporal es INDETERMINADA)
--   ventanaCierreUtc   = fin + ASISTENCIA/MARGEN_RETARDO_MINUTOS
--   ventanaAbierta     = no cancelada, procedencia confirmada y apertura <= SYSUTCDATETIME() < cierre
-- Los dos parametros se leen una sola vez (CROSS APPLY); un parametro ausente o negativo vale 0 (regla estricta).
-- horasSesion = minutos de la sesion / 60 (0 si fin <= inicio).
-- CULM-001 / DEC-065 (2): estadoSolicitud (codigo de EstadoSolicitudSesion; NULL si la sesion no tiene solicitud: generadas y manuales
-- anteriores a DEC-065) y pendienteAprobacion (solicitud en espera): una sesion pendiente no tiene ventana abierta ni admite tomas.
-- BD-6 (columna AL FINAL): solicitudRechazada = la solicitud de sesion extraordinaria fue RECHAZADA (estado final no aprobado): la sesion nunca
-- existio como clase, por eso las consultas del cronograma la excluyen de listados y conteos (queda solo en las solicitudes de sesion).
-- CULM-001 B.2 (CONTRACT §2.5): totalTomas (tomas de la sesion), tieneTomaAbierta e idTomaAbierta (la toma sin fechaCierreUtc).
-- E2E H-46 (columna AL FINAL): tieneAsistencia = la sesion ya tiene asistencia o toma (dbo.ufn_sesion_tiene_asistencia, la regla de usp_cancelar_sesion):
-- con 1 no se puede cancelar (SES_012 / SES_016), por eso el Frontend no ofrece "Cancelar sesion".
CREATE OR ALTER VIEW [dbo].[uv_sesion_estado]
AS
SELECT  idSesion = s.id,
        idGrupo = s.idGrupo,
        numero = s.numero,
        nombre = s.nombre,
        fechaHoraInicio = s.fechaHoraInicio,
        fechaHoraFin = s.fechaHoraFin,
        procedenciaTemporal = s.procedenciaTemporal,
        estaCancelada = CAST(CASE WHEN sc.sesion IS NULL THEN 0 ELSE 1 END AS BIT),
        idTipoCancelacion = tc.id,
        codigoTipoCancelacion = tc.codigo,
        nombreTipoCancelacion = tc.nombre,
        esCancelacionAutomatica = tc.esAutomatica,
        motivoCancelacion = sc.motivo,
        idDiaFestivo = sc.diaFestivo,
        nombreDiaFestivo = df.nombre,
        fechaCancelacionUtc = sc.fechaCancelacionUtc,
        idUsuarioCancelacion = sc.usuarioEjecutor,
        ventanaAperturaUtc = CASE WHEN s.procedenciaTemporal IS NULL THEN NULL ELSE DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio) END,
        ventanaCierreUtc = DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin),
        ventanaAbierta = CAST(CASE WHEN sc.sesion IS NULL
                                  AND s.procedenciaTemporal IS NOT NULL
                                  AND (esol.esFinal IS NULL OR esol.esFinal = 1)
                                  AND DATEADD(MINUTE, -p.toleranciaMinutos, s.fechaHoraInicio) <= SYSUTCDATETIME()
                                  AND SYSUTCDATETIME() < DATEADD(MINUTE, p.margenMinutos, s.fechaHoraFin) THEN 1 ELSE 0 END AS BIT),
        horasSesion = CAST(CASE WHEN s.fechaHoraFin > s.fechaHoraInicio THEN CAST(DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin) AS DECIMAL(12,6)) / 60 ELSE 0 END AS DECIMAL(12,6)),
        totalTomas = tm.totalTomas,
        tieneTomaAbierta = CAST(CASE WHEN tm.idTomaAbierta IS NULL THEN 0 ELSE 1 END AS BIT),
        idTomaAbierta = tm.idTomaAbierta,
        estadoSolicitud = esol.codigo,
        pendienteAprobacion = CAST(CASE WHEN esol.esFinal = 0 THEN 1 ELSE 0 END AS BIT),
        solicitudRechazada = CAST(CASE WHEN esol.esFinal = 1 AND esol.esAprobada = 0 THEN 1 ELSE 0 END AS BIT),
        tieneAsistencia = dbo.ufn_sesion_tiene_asistencia(s.id)
FROM    dbo.uv_sesion_v2 s
CROSS APPLY (
        SELECT  toleranciaMinutos = CASE WHEN t.valor IS NULL OR t.valor < 0 THEN 0 ELSE t.valor END,
                margenMinutos = CASE WHEN m.valor IS NULL OR m.valor < 0 THEN 0 ELSE m.valor END
        FROM    (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'TOLERANCIA_MINUTOS')) t
        CROSS JOIN (SELECT valor = dbo.ufn_obtener_parametro_int(NULL, 'ASISTENCIA', 'MARGEN_RETARDO_MINUTOS')) m
) p
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = s.id
LEFT JOIN dbo.uv_tipo_cancelacion_sesion tc
ON      tc.id = sc.tipoCancelacion
LEFT JOIN dbo.DiaFestivo df
ON      df.id = sc.diaFestivo
LEFT JOIN dbo.SesionSolicitud ssol
ON      ssol.sesion = s.id
LEFT JOIN dbo.EstadoSolicitudSesion esol
ON      esol.id = ssol.idEstado
OUTER APPLY (
        SELECT  totalTomas = COUNT(1),
                idTomaAbierta = MAX(CASE WHEN t.fechaCierreUtc IS NULL THEN CAST(t.id AS NVARCHAR(36)) ELSE NULL END)
        FROM    dbo.TomaAsistencia t
        WHERE   t.sesion = s.id
) tm0
CROSS APPLY (SELECT totalTomas = CASE WHEN tm0.totalTomas IS NULL THEN 0 ELSE tm0.totalTomas END, idTomaAbierta = CAST(tm0.idTomaAbierta AS UNIQUEIDENTIFIER)) tm;
GO
