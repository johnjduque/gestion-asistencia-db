USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER    VIEW [dbo].[uv_decano]
AS
SELECT		di.id,
			di.idUsuario,
			di.numeroIdentificacion,
			di.nombreCompleto,
			di.estaActivoUsuario,			
			idInstitucion = f.idInstitucion,
			nombreInstitucion = f.nombreInstitucion,
			idFacultad = f.id,
			nombreFacultad = f.nombreFacultad,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			-- CULM-001 A.2-8 (A2-C5): el estado propio del rol (Decano.estado) tambien cuenta.
			estaActivoDecano = CASE WHEN di.estaActivoUsuario = 1 AND d.estado = 1 AND (f.id IS NULL OR f.estaActivaFacultad = 1) THEN 1 ELSE 0 END,
			estaActivoTextoDecano = CASE WHEN di.estaActivoUsuario = 1 AND d.estado = 1 AND (f.id IS NULL OR f.estaActivaFacultad = 1) THEN 'SI' ELSE 'NO' END,
			-- CIERRE-W1B (punto 4): nombres separados, al final para no mover las columnas previas
			di.primerNombre,
			di.segundoNombre,
			di.primerApellido,
			di.segundoApellido,
			-- Correo y tipo de documento (codigo corto), al final para no mover las columnas previas
			di.correo,
			di.TipoIdentificacion

FROM		uv_decano_identidad di
INNER JOIN	Decano d
ON			d.id = di.id
LEFT JOIN   uv_facultad f 
ON			di.id = f.idDecano
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM uv_perfil WHERE codigo = 'DE') p
GO
