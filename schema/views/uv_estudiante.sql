USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 B2NM (DEC-020, R6): 1 fila por (estudiante, grupo, programa del grupo); ya no exige EstudiantePrograma.
-- tieneVinculoPrograma = 1 cuando el estudiante tiene EstudiantePrograma en ese programa.
-- H-24 (E2E 2026-11-30): "estudiante registrado" = todo estudiante vinculado a un programa, tenga o no grupos. La segunda rama agrega una fila
-- por cada EstudiantePrograma sin ninguna matricula en grupos de ese programa (grupo, asignatura y plan en NULL, tieneVinculoPrograma = 1); las filas
-- por grupo de la primera rama no cambian. Quien filtre por grupo (idGrupo = x) o cuente grupos (COUNT DISTINCT idGrupo) no ve la fila sin grupo.
CREATE OR ALTER     VIEW	[dbo].[uv_estudiante]
AS
SELECT		ei.id,
			ei.idUsuario,
			ei.numeroIdentificacion,
			ei.nombreCompleto,
			ei.estaActivoUsuario,

			idInstitucion = pr.idInstitucion,
			nombreInstitucion = pr.nombreInstitucion,

			idFacultad = pr.idFacultad,
			nombreFacultad = pr.nombreFacultad,
			idPrograma = pr.id,
			nombrePrograma = pr.nombrePrograma,

			idPlanEstudio = gp.idPlanEstudio,
			inpPlanEstudio = gp.inpPlanEstudio,
			idAsignatura = a.id,
			nombreAsignatura = a.nombre,
			idGrupo = g.id,
			nombreGrupo = g.nombre,

			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,

			estaActivoEstudiante = CASE WHEN ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1 THEN 1 ELSE 0 END,
			estaActivoTextoEstudiante = CASE WHEN ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1 THEN 'SI' ELSE 'NO' END,
			tieneVinculoPrograma = CAST(CASE WHEN EXISTS (SELECT 1 FROM EstudiantePrograma ep WHERE ep.estudiante = ei.id AND ep.programa = pr.id) THEN 1 ELSE 0 END AS BIT)

FROM		uv_estudiante_identidad ei
INNER JOIN	uv_estudiante_grupo eg
ON			ei.id = eg.idEstudiante
INNER JOIN	uv_grupo g
ON			eg.idGrupo = g.id
INNER JOIN	uv_asignatura a
ON			g.idAsignatura = a.id
INNER JOIN	uv_grupo_programa gp
ON			gp.idGrupo = g.id
INNER JOIN	uv_programa pr
ON			gp.idPrograma = pr.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'ES') p

UNION ALL

SELECT		ei.id,
			ei.idUsuario,
			ei.numeroIdentificacion,
			ei.nombreCompleto,
			ei.estaActivoUsuario,

			pr.idInstitucion,
			pr.nombreInstitucion,

			pr.idFacultad,
			pr.nombreFacultad,
			pr.id,
			pr.nombrePrograma,

			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS INT),
			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS NVARCHAR(50)),
			CAST(NULL AS UNIQUEIDENTIFIER),
			CAST(NULL AS NVARCHAR(50)),

			p.id,
			p.codigo,
			p.nombre,

			CASE WHEN ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1 THEN 1 ELSE 0 END,
			CASE WHEN ei.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1 THEN 'SI' ELSE 'NO' END,
			CAST(1 AS BIT)

FROM		EstudiantePrograma ep
INNER JOIN	uv_estudiante_identidad ei
ON			ei.id = ep.estudiante
INNER JOIN	uv_programa pr
ON			pr.id = ep.programa
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'ES') p
WHERE		NOT EXISTS (SELECT 1
						FROM	uv_estudiante_grupo eg
						INNER JOIN uv_grupo_programa gp
						ON		gp.idGrupo = eg.idGrupo
						WHERE	eg.idEstudiante = ei.id AND gp.idPrograma = pr.id)
GO
