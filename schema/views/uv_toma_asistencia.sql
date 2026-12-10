USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B.2 (CONTRACT §2.5): una fila por toma de asistencia con su modo, estado, ventana de la sesion y conteos.
--   horasSesion = ufn_horas_sesion(inicio, fin); totalTomasSesion = tomas de la sesion; horasToma = horasSesion /
--   totalTomasSesion (0 si la sesion esta cancelada). Conteos de la toma por RazonCausa (literales de catalogo cerrado,
--   [SUPUESTO-B-03]): totalPresentes AN, totalAusentes SJC, totalExcusas EX. tieneQrActivo = token sin fechaCierreUtc.
-- PC (puntos de control, docs/work-items/PC-puntos-control-tomas/CONTRACT.md §A.2): agrega al final el punto de control de la
--   toma (uv_toma_punto_control): fechaPuntoControlUtc, ordenPuntoControl, minutosTramoAnterior, minutosTramoSiguiente y
--   fechaAperturaSiguienteUtc. horasToma (1/n) queda OBSOLETO (expand & contract): se conserva por compatibilidad y ningun
--   calculo de horas debe usarlo; las horas salen de uv_asistencia_sesion_horas.
CREATE OR ALTER VIEW [dbo].[uv_toma_asistencia]
AS
SELECT  idToma = t.id,
        idSesion = t.sesion,
        idGrupo = s.grupo,
        numero = t.numero,
        idModo = m.id,
        codigoModo = m.codigo,
        nombreModo = m.nombre,
        usaCodigoQr = m.usaCodigoQr,
        marcaAusentesAlCerrar = m.marcaAusentesAlCerrar,
        idEstado = e.id,
        codigoEstado = e.codigo,
        nombreEstado = e.nombre,
        estaAbierta = e.estaAbierta,
        esImplicita = t.esImplicita,
        idDocenteApertura = t.docenteApertura,
        fechaAperturaUtc = t.fechaAperturaUtc,
        fechaCierreUtc = t.fechaCierreUtc,
        totalAusentesMarcados = t.totalAusentesMarcados,
        fechaHoraInicioSesion = s.fechaHoraInicio,
        fechaHoraFinSesion = s.fechaHoraFin,
        estaSesionCancelada = CAST(CASE WHEN sc.sesion IS NULL THEN 0 ELSE 1 END AS BIT),
        horasSesion = h.horasSesion,
        totalTomasSesion = n.totalTomas,
        horasToma = CAST(CASE WHEN sc.sesion IS NULL AND n.totalTomas > 0 THEN h.horasSesion / n.totalTomas ELSE 0 END AS DECIMAL(12,6)),
        totalRegistros = CASE WHEN d.totalRegistros IS NULL THEN 0 ELSE d.totalRegistros END,
        totalPresentes = CASE WHEN d.totalPresentes IS NULL THEN 0 ELSE d.totalPresentes END,
        totalAusentes = CASE WHEN d.totalAusentes IS NULL THEN 0 ELSE d.totalAusentes END,
        totalExcusas = CASE WHEN d.totalExcusas IS NULL THEN 0 ELSE d.totalExcusas END,
        tieneQrActivo = CAST(CASE WHEN EXISTS (SELECT 1 FROM dbo.TokenAsistenciaToma tk WHERE tk.toma = t.id AND tk.fechaCierreUtc IS NULL) THEN 1 ELSE 0 END AS BIT),
        fechaPuntoControlUtc = pc.fechaPuntoControlUtc,
        ordenPuntoControl = pc.ordenPuntoControl,
        minutosTramoAnterior = pc.minutosTramoAnterior,
        minutosTramoSiguiente = pc.minutosTramoSiguiente,
        fechaAperturaSiguienteUtc = pc.fechaAperturaSiguienteUtc
FROM    dbo.TomaAsistencia t
INNER JOIN dbo.Sesion s
ON      s.id = t.sesion
INNER JOIN dbo.ModoTomaAsistencia m
ON      m.id = t.modo
INNER JOIN dbo.EstadoTomaAsistencia e
ON      e.id = t.estado
LEFT JOIN dbo.SesionCancelacion sc
ON      sc.sesion = t.sesion
INNER JOIN dbo.uv_toma_punto_control pc
ON      pc.idToma = t.id AND pc.idSesion = t.sesion
CROSS APPLY (SELECT horasSesion = dbo.ufn_horas_sesion(s.fechaHoraInicio, s.fechaHoraFin)) h
CROSS APPLY (SELECT totalTomas = COUNT(1) FROM dbo.TomaAsistencia t2 WHERE t2.sesion = t.sesion) n
OUTER APPLY (
        SELECT  totalRegistros = COUNT(1),
                totalPresentes = SUM(CASE WHEN rc.codigo = N'AN' THEN 1 ELSE 0 END),
                totalAusentes = SUM(CASE WHEN rc.codigo = N'SJC' THEN 1 ELSE 0 END),
                totalExcusas = SUM(CASE WHEN rc.codigo = N'EX' THEN 1 ELSE 0 END)
        FROM    dbo.DetalleAsistencia da
        INNER JOIN dbo.RazonCausa rc ON rc.id = da.razonCausa
        WHERE   da.toma = t.id
) d;
GO
