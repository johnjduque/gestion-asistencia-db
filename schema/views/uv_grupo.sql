USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER VIEW [dbo].[uv_grupo]
AS
SELECT		id = g.id,
			idPeriodoAcademico = pa.id,
			fechaInicioPeriodoAcademico = pa.fechaInicio,
			fechaFinPeriodoAcademico = pa.fechaFin,
			idAsignatura = a.id,
			nombreAsignatura = a.nombre,
			
			-- Referencia al Docente
			idDocente = g.docente, 
			
			codigo = g.codigo,
			nombre = g.nombre,
			
			-- CAPACIDAD Y ESTADÍSTICAS
			capacidadMaximaPermitida = g.cantidadEstudiantes, 
			estudiantesActivos = eg.cantidadActivos,
			estudiantesFinalizados = eg.cantidadFinalizados,
			estudiantesCanceladosVoluntad = eg.cantidadCanceladoPorVoluntadPropia,
			estudiantesCanceladosInasistencia = eg.cantidadCanceladoPorInasistencia,
			
			-- CÁLCULO DE DISPONIBILIDAD
			cuposDisponibles = (g.cantidadEstudiantes - eg.cantidadActivos),
			
			-- ESTADO DE HABILITACIÓN
			grupoEstaHablitado = CASE WHEN t.fechaLocalInstitucional BETWEEN pa.fechaInicio AND pa.fechaFin THEN 1 ELSE 0 END,
			grupoEstaHablitadoTexto = CASE WHEN t.fechaLocalInstitucional BETWEEN pa.fechaInicio AND pa.fechaFin THEN 'SI' ELSE 'NO' END

FROM		Grupo g
INNER JOIN	uv_periodo_academico pa 
ON			g.periodoAcademico = pa.id
INNER JOIN	uv_asignatura a 
ON			g.asignatura = a.id
INNER JOIN	uv_estadistica_grupo eg 
ON			g.id = eg.id
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE (SELECT CASE WHEN s.v IS NULL THEN 'SA Pacific Standard Time' ELSE s.v END FROM (SELECT (SELECT TOP 1 valor
             FROM dbo.CatalogoParametro
             WHERE grupo = 'TIEMPO'
               AND clave = 'ZONA_HORARIA_SQLSERVER'
               AND estaActivo = 1) AS v) AS s) AS DATE
    )
) t
GO
