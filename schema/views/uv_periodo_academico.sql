USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CIERRE-W2A (punto 4): `estado` resuelto en la base con la fecha local institucional (TIEMPO/ZONA_HORARIA_SQLSERVER), igual que
-- uv_grupo: aun no inicia, vigente hoy o ya termino. El cliente no deduce el estado con su reloj.
-- DEUDA-001 P2 / TD-115: los tres valores salen de CatalogoParametro (PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO;
-- seed 90), sin literales; los SP que comparan el estado leen los mismos parametros.
CREATE OR ALTER  VIEW [dbo].[uv_periodo_academico]
AS
SELECT		id = pa.id,
			idInstitucion = i.id,
			nombreInstitucion = i.nombre,
			nombre = pa.nombre,
			codigo = pa.codigo,
			fechaInicio = pa.fechaInicio,
			fechaFin = pa.fechaFin,
			anio = pa.anio,
			estado = CASE WHEN t.fechaLocalInstitucional < pa.fechaInicio THEN e.estadoPlaneacion
			              WHEN t.fechaLocalInstitucional > pa.fechaFin THEN e.estadoCerrado
			              ELSE e.estadoActivo END

FROM		PeriodoAcademico pa
INNER JOIN	uv_institucion i
ON			pa.institucion = i.id
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE COALESCE(
            (SELECT TOP 1 valor
             FROM dbo.CatalogoParametro
             WHERE grupo = 'TIEMPO'
               AND clave = 'ZONA_HORARIA_SQLSERVER'
               AND estaActivo = 1),
            'SA Pacific Standard Time'
        ) AS DATE
    )
) t
CROSS APPLY (
    SELECT estadoPlaneacion = CAST((SELECT TOP 1 valor FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave = 'ESTADO_PLANEACION' AND estaActivo = 1) AS VARCHAR(20)),
           estadoActivo     = CAST((SELECT TOP 1 valor FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave = 'ESTADO_ACTIVO' AND estaActivo = 1) AS VARCHAR(20)),
           estadoCerrado    = CAST((SELECT TOP 1 valor FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave = 'ESTADO_CERRADO' AND estaActivo = 1) AS VARCHAR(20))
) e
GO
