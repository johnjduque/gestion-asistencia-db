USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE OR ALTER  VIEW [dbo].[uv_institucion]
AS
SELECT	id,
		nombre,
		estaActivaInstitucion =  estado,
		estaActivaTextoInstitucion = CASE WHEN estado = 1 THEN 'SI' ELSE 'NO' END
FROM	Institucion
GO
