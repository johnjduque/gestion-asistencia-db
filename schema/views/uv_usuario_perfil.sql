USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_usuario_perfil]
AS
SELECT		idUsuario = a.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = CASE WHEN u.estado = 1 THEN 1 ELSE 0 END
FROM		Administrador a
INNER JOIN	Usuario u
ON			a.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'AD') p

UNION

SELECT		idUsuario = d.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = CASE WHEN u.estado = 1 THEN 1 ELSE 0 END
FROM		Decano d
INNER JOIN	Usuario u
ON			d.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'DE') p
-- CULM-001 A.2 (D1, como HU121/HU122): un rol de decano inactivo deja de figurar como perfil (RBAC y roles activos)
WHERE		d.estado = 1

UNION

SELECT		idUsuario = c.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = CASE WHEN u.estado = 1 THEN 1 ELSE 0 END
FROM		Coordinador c
INNER JOIN	Usuario u
ON			c.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'CD') p
-- HU121/HU122 (D1): un rol de coordinador inactivo deja de figurar como perfil (RBAC y roles activos)
WHERE		c.estado = 1

UNION

SELECT		idUsuario = d.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = CASE WHEN u.estado = 1 THEN 1 ELSE 0 END
FROM		Docente d
INNER JOIN	Usuario u
ON			d.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'DO') p

UNION

SELECT		idUsuario = e.usuario,
			idPerfil = p.id,
			codigoPerfil = p.codigo,
			nombrePerfil = p.nombre,
			estado = CASE WHEN u.estado = 1 THEN 1 ELSE 0 END
FROM		Estudiante e
INNER JOIN	Usuario u
ON			e.usuario = u.id
CROSS JOIN	(SELECT TOP 1 id, codigo, nombre FROM Perfil WHERE codigo = 'ES') p
GO
