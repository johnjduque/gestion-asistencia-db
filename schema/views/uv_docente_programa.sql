USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- HU062/HU089: una fila por vinculo (docente, programa). No depende de los grupos (un docente recien
-- vinculado aparece con totalGruposPrograma = 0). uv_docente y uv_auth_docente no cambian.
-- MEJORAS-SERGIO-2026-11-18 (migracion 56): sin columnas de tipo de vinculacion.
CREATE OR ALTER VIEW [dbo].[uv_docente_programa]
AS
SELECT		idDocentePrograma = dp.id,
			idDocente = di.id,
			di.idUsuario,

			idTipoIdentificacion = u.idTipoIdentificacion,
			codigoTipoIdentificacion = u.TipoIdentificacion,
			u.numeroIdentificacion,
			u.primerNombre,
			u.segundoNombre,
			u.primerApellido,
			u.segundoApellido,
			u.nombreCompleto,
			u.correo,

			idPrograma = pr.id,
			pr.nombrePrograma,
			pr.idFacultad,
			pr.nombreFacultad,
			pr.idInstitucion,

			dp.fechaVinculacionUtc,
			estaActivoVinculacion = dp.estado,
			estaActivoUsuario = u.estaActivoUsuario,
			estaActivoDocentePrograma = CASE WHEN dp.estado = 1 AND u.estaActivoUsuario = 1 AND pr.estaActivoPrograma = 1 THEN 1 ELSE 0 END,

			totalGruposPrograma = (
				SELECT	COUNT(DISTINCT x.idGrupo)
				FROM	uv_docente x
				WHERE	x.id = di.id AND x.idPrograma = pr.id
			)
FROM		DocentePrograma dp
INNER JOIN	uv_docente_identidad di
ON			dp.docente = di.id
INNER JOIN	uv_usuario u
ON			di.idUsuario = u.id
INNER JOIN	uv_programa pr
ON			dp.programa = pr.id
GO
