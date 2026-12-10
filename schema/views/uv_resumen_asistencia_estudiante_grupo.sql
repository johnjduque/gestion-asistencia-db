USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU066/HU067/HU069/HU070: una fila por matricula (EstudianteGrupo) con sus cifras de asistencia.
-- Denominador (D1): sesiones vencidas CON registro del grupo. Falta (D2): asistio = 0 con razon SJC; la excusa (EX) no cuenta.
-- CULM-001 B.2 (CONTRACT §2.6, §2.9, DEC-012, DEC-024, NB-2): inasistencia por HORAS conservando los nombres.
--   sesionesEjecutadas: sesiones vencidas, con registro (Asistencia o TomaAsistencia) y no canceladas (sin cambio de nombre).
--   asistencias / faltasSinJustaCausa / excusas: pasan a contar TOMAS (con una toma por sesion = sesiones, igual que antes).
--   tomasDictadas / horasDictadas: tomas y horas (ufn_horas_sesion) de esas mismas sesiones, sin mirar el estado de la toma.
--   horasAsistidas / horasFalta / horasExcusa: suma de uv_asistencia_sesion_horas en esas sesiones; horasSinRegistro =
--   horasDictadas - las tres (nunca negativo).
--   porcentajeInasistencia = ufn_calcular_porcentaje_inasistencia_horas(horasFalta, horasDictadas); codigoPermanencia sobre ese
--   porcentaje (ufn_clasificar_permanencia sin cambio). porcentajeInasistenciaSesiones = formula anterior por sesiones
--   (sesionesConFaltaSinJustaCausa / sesionesEjecutadas), solo trazabilidad. umbralAdvertencia / umbralPerdida: parametros.
--   sesionesAsistidas / sesionesConFaltaSinJustaCausa / sesionesConExcusa: sesiones por estado consolidado (consumidores
--   diferidos a D).
-- ATA D2 (ADDENDUM_ATA_ASISTENCIA_TOMAS_AVISOS B): la perdida se mide contra el PERIODO. Columnas nuevas AL FINAL: sesionesPeriodo y
--   horasPeriodo (suma de horasSesion de las sesiones con cuentaParaPeriodo = 1 de cualquier fecha: programadas, vencidas o futuras,
--   extraordinarias aprobadas incluidas; canceladas y solicitudes pendientes o rechazadas excluidas). porcentajeInasistencia =
--   ufn_calcular_porcentaje_inasistencia_horas(horasFalta, horasPeriodo) y codigoPermanencia se clasifica sobre ese valor.
--   horasDictadas, sesionesEjecutadas, horasAsistidas / horasFalta / horasExcusa / horasSinRegistro y porcentajeInasistenciaSesiones
--   conservan su significado (lo dictado hasta hoy; trazabilidad). Las columnas porcentajeAsistenciaHoras, porcentajeExcusaHoras y
--   porcentajeSinRegistroHoras siguen sobre horasDictadas.
-- CULM-001 B2NM: sin idPrograma (1 fila por matricula); el resumen por programa es uv_resumen_asistencia_estudiante_programa_grupo.
-- PC BD-4 (rendimiento, sin cambio de resultado): las horas se agrupan tambien por idGrupo (grupo de la sesion = grupo de la
-- matricula) y se unen por (idEstudianteGrupo, idGrupo); asi un filtro por grupo llega a uv_asistencia_sesion_horas antes de
-- calcular los tramos de todas las cabeceras.
CREATE OR ALTER VIEW [dbo].[uv_resumen_asistencia_estudiante_grupo]
AS
SELECT  idEstudianteGrupo = eg.id,
        idEstudiante = eg.idEstudiante,
        idGrupo = eg.idGrupo,
        idAsignatura = g.idAsignatura,
        idPeriodoAcademico = g.idPeriodoAcademico,
        codigoEstadoEstudiante = eg.codigoEstadoEstudiante,
        sesionesEjecutadas = CASE WHEN se.sesionesEjecutadas IS NULL THEN 0 ELSE se.sesionesEjecutadas END,
        asistencias = CASE WHEN de.asistencias IS NULL THEN 0 ELSE de.asistencias END,
        faltasSinJustaCausa = CASE WHEN de.faltas IS NULL THEN 0 ELSE de.faltas END,
        excusas = CASE WHEN de.excusas IS NULL THEN 0 ELSE de.excusas END,
        porcentajeInasistencia = p.porcentaje,
        codigoPermanencia = dbo.ufn_clasificar_permanencia(p.porcentaje, eg.codigoEstadoEstudiante),
        tomasDictadas = CASE WHEN se.tomasDictadas IS NULL THEN 0 ELSE se.tomasDictadas END,
        horasDictadas = hd.horasDictadas,
        horasAsistidas = hd.horasAsistidas,
        horasFalta = hd.horasFalta,
        horasExcusa = hd.horasExcusa,
        horasSinRegistro = hd.horasSinRegistro,
        porcentajeAsistenciaHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasAsistidas, hd.horasDictadas),
        porcentajeExcusaHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasExcusa, hd.horasDictadas),
        porcentajeSinRegistroHoras = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasSinRegistro, hd.horasDictadas),
        porcentajeInasistenciaSesiones = CAST(CASE WHEN CASE WHEN se.sesionesEjecutadas IS NULL THEN 0 ELSE se.sesionesEjecutadas END = 0 THEN 0 ELSE 100.0 * CASE WHEN hs.sesionesConFalta IS NULL THEN 0 ELSE hs.sesionesConFalta END / se.sesionesEjecutadas END AS DECIMAL(5,2)),
        umbralAdvertencia = u.umbralAdvertencia,
        umbralPerdida = u.umbralPerdida,
        sesionesAsistidas = CASE WHEN hs.sesionesAsistidas IS NULL THEN 0 ELSE hs.sesionesAsistidas END,
        sesionesConFaltaSinJustaCausa = CASE WHEN hs.sesionesConFalta IS NULL THEN 0 ELSE hs.sesionesConFalta END,
        sesionesConExcusa = CASE WHEN hs.sesionesConExcusa IS NULL THEN 0 ELSE hs.sesionesConExcusa END,
        sesionesPeriodo = CASE WHEN pe.sesionesPeriodo IS NULL THEN 0 ELSE pe.sesionesPeriodo END,
        horasPeriodo = hd.horasPeriodo
FROM    dbo.uv_estudiante_grupo eg
INNER JOIN dbo.uv_grupo g
ON      g.id = eg.idGrupo
LEFT JOIN (
            SELECT  c.idGrupo,
                    sesionesEjecutadas = COUNT(*),
                    tomasDictadas = SUM(c.totalTomas),
                    horasDictadas = SUM(c.horasSesion)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1
            GROUP BY c.idGrupo
          ) se
ON      se.idGrupo = eg.idGrupo
LEFT JOIN (
            SELECT  c.idGrupo,
                    sesionesPeriodo = COUNT(*),
                    horasPeriodo = SUM(c.horasSesion)
            FROM    dbo.uv_cumplimiento_sesion_grupo c
            WHERE   c.cuentaParaPeriodo = 1
            GROUP BY c.idGrupo
          ) pe
ON      pe.idGrupo = eg.idGrupo
LEFT JOIN (
            SELECT  v.idEstudianteGrupo,
                    asistencias = SUM(CASE WHEN v.asistio = 1 THEN 1 ELSE 0 END),
                    faltas = SUM(CASE WHEN v.asistio = 0 AND v.codigoRazonCausa = N'SJC' THEN 1 ELSE 0 END),
                    excusas = SUM(CASE WHEN v.codigoRazonCausa = N'EX' THEN 1 ELSE 0 END)
            FROM    dbo.uv_detalle_asistencia_v2 v
            INNER JOIN dbo.uv_cumplimiento_sesion_grupo c ON c.idSesion = v.idSesion AND c.estaVencida = 1
            GROUP BY v.idEstudianteGrupo
          ) de
ON      de.idEstudianteGrupo = eg.id
LEFT JOIN (
            SELECT  h.idEstudianteGrupo, h.idGrupo,
                    horasAsistidas = SUM(h.horasAsistidas),
                    horasFalta = SUM(h.horasFalta),
                    horasExcusa = SUM(h.horasExcusa),
                    sesionesAsistidas = SUM(CASE WHEN h.codigoRazonCausaConsolidado = N'AN' THEN 1 ELSE 0 END),
                    sesionesConFalta = SUM(CASE WHEN h.tieneFaltaSinJustaCausa = 1 THEN 1 ELSE 0 END),
                    sesionesConExcusa = SUM(CASE WHEN h.codigoRazonCausaConsolidado = N'EX' THEN 1 ELSE 0 END)
            FROM    dbo.uv_asistencia_sesion_horas h
            INNER JOIN dbo.uv_cumplimiento_sesion_grupo c ON c.idSesion = h.idSesion AND c.estaVencida = 1 AND c.tieneRegistroAsistencia = 1
            GROUP BY h.idEstudianteGrupo, h.idGrupo
          ) hs
ON      hs.idEstudianteGrupo = eg.id AND hs.idGrupo = eg.idGrupo
CROSS APPLY (
            SELECT  horasDictadas = CAST(CASE WHEN se.horasDictadas IS NULL THEN 0 ELSE se.horasDictadas END AS DECIMAL(12,6)),
                    horasPeriodo = CAST(CASE WHEN pe.horasPeriodo IS NULL THEN 0 ELSE pe.horasPeriodo END AS DECIMAL(12,6)),
                    horasAsistidas = CAST(CASE WHEN hs.horasAsistidas IS NULL THEN 0 ELSE hs.horasAsistidas END AS DECIMAL(12,6)),
                    horasFalta = CAST(CASE WHEN hs.horasFalta IS NULL THEN 0 ELSE hs.horasFalta END AS DECIMAL(12,6)),
                    horasExcusa = CAST(CASE WHEN hs.horasExcusa IS NULL THEN 0 ELSE hs.horasExcusa END AS DECIMAL(12,6)),
                    horasSinRegistro = CAST(CASE WHEN CASE WHEN se.horasDictadas IS NULL THEN 0 ELSE se.horasDictadas END - CASE WHEN hs.horasAsistidas IS NULL THEN 0 ELSE hs.horasAsistidas END - CASE WHEN hs.horasFalta IS NULL THEN 0 ELSE hs.horasFalta END - CASE WHEN hs.horasExcusa IS NULL THEN 0 ELSE hs.horasExcusa END < 0 THEN 0 ELSE CASE WHEN se.horasDictadas IS NULL THEN 0 ELSE se.horasDictadas END - CASE WHEN hs.horasAsistidas IS NULL THEN 0 ELSE hs.horasAsistidas END - CASE WHEN hs.horasFalta IS NULL THEN 0 ELSE hs.horasFalta END - CASE WHEN hs.horasExcusa IS NULL THEN 0 ELSE hs.horasExcusa END END AS DECIMAL(12,6))
          ) hd
CROSS APPLY (SELECT porcentaje = dbo.ufn_calcular_porcentaje_inasistencia_horas(hd.horasFalta, hd.horasPeriodo)) p
CROSS APPLY (
            SELECT  umbralAdvertencia = TRY_CAST(NULLIF(TRIM(CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_ADVERTENCIA') AS NVARCHAR(20))), '') AS DECIMAL(5,2)),
                    umbralPerdida = TRY_CAST(NULLIF(TRIM(CAST(dbo.ufn_obtener_parametro('ASISTENCIA', 'UMBRAL_ALERTA_PERDIDA') AS NVARCHAR(20))), '') AS DECIMAL(5,2))
          ) u;
GO
