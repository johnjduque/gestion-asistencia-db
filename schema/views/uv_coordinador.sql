USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW	[dbo].[uv_coordinador]
AS
SELECT		ci.id,
			ci.idUsuario,
			ci.numeroIdentificacion,
			ci.nombreCompleto,
			ci.estaActivoUsuario,

			idPrograma = pr.id,
			nombrePrograma = pr.nombrePrograma,

			-- HU121/HU122 (D2): un coordinador sin programa conserva su facultad (Coordinador.facultad)
			idFacultad = fa.id,
			nombreFacultad = fa.nombreFacultad,
			idInstitucion = fa.idInstitucion,
			nombreInstitucion = fa.nombreInstitucion,

			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,

			estaActivoCoordinador = CASE WHEN ci.estaActivoUsuario = 1 AND ci.estaActivoRolCoordinador = 1 AND (pr.id IS NULL OR pr.estaActivoPrograma = 1) THEN 1 ELSE 0 END,
			estaActivoTextoCoordinador = CASE WHEN ci.estaActivoUsuario = 1 AND ci.estaActivoRolCoordinador = 1 AND (pr.id IS NULL OR pr.estaActivoPrograma = 1) THEN 'SI' ELSE 'NO' END,

			-- HU121/HU122: datos editables y estado del rol
			ci.primerNombre,
			ci.segundoNombre,
			ci.primerApellido,
			ci.segundoApellido,
			ci.correo,
			ci.estaActivoRolCoordinador

FROM		uv_coordinador_identidad ci
LEFT JOIN	uv_programa pr
ON			ci.id = pr.idCoordinador
LEFT JOIN	uv_facultad fa
ON			fa.id = CASE WHEN pr.idFacultad IS NULL THEN ci.idFacultadCoordinador ELSE pr.idFacultad END
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'CD') p
GO
