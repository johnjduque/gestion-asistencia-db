-- ============================================================================
-- MIGRACION UP 143: decision 10B parte 2, vistas sin ISNULL, COALESCE ni IIF
--   Reescribe 1 objeto con CASE (semantica identica; misma firma y mismas columnas).
--   Decision 10B (2026-12-10): ISNULL, COALESCE e IIF prohibidos en la BD en todo caso, tambien en agregaciones.
--   Down: 143_sin_isnull_vistas_parte2_down.sql.
--   Idempotente (CREATE OR ALTER).
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 143 UP: decision 10B parte 2, vistas sin ISNULL, COALESCE ni IIF';
GO
-- >>> schema/views/uv_periodo_academico.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CIERRE-W2A (punto 4): `estado` resuelto en la base con la fecha local institucional (TIEMPO/ZONA_HORARIA_SQLSERVER), igual que
-- uv_grupo: aun no inicia, vigente hoy o ya termino. El cliente no deduce el estado con su reloj.
-- DEUDA-001 P2 / TD-115: los tres valores salen de CatalogoParametro (PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO;
-- seed 90), sin literales; los SP que comparan el estado leen los mismos parametros con la misma funcion (auditoria P2 I-3: sin
-- parametro la vista da cadena vacia, igual que ufn_obtener_parametro, y los consumidores fallan cerrado con CAT_009).
-- E2E P3 F-23: cierreEjecutado = 1 cuando el cierre masivo del periodo ya corrio (PeriodoAcademico.fechaCierreUtc); el selector de cierre masivo
-- lo usa para no ofrecer un periodo ya cerrado. El estado (por fechas) no cambia.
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
			              ELSE e.estadoActivo END,
			cierreEjecutado = CAST(CASE WHEN pa.fechaCierreUtc IS NULL THEN 0 ELSE 1 END AS BIT)

FROM		PeriodoAcademico pa
INNER JOIN	uv_institucion i
ON			pa.institucion = i.id
CROSS APPLY (
    SELECT zona = (SELECT TOP 1 valor
                   FROM dbo.CatalogoParametro
                   WHERE grupo = 'TIEMPO'
                     AND clave = 'ZONA_HORARIA_SQLSERVER'
                     AND estaActivo = 1)
) z
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE CASE WHEN z.zona IS NULL THEN 'SA Pacific Standard Time' ELSE z.zona END AS DATE
    )
) t
CROSS APPLY (
    SELECT estadoPlaneacion = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
           estadoActivo     = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
           estadoCerrado    = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20))
) e
GO
GO
