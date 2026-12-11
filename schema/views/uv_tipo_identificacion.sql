USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-006B (migracion 146): expone la regla de formato del numero por tipo (admiteLetras, longitudMinima, longitudMaxima).
CREATE OR ALTER  VIEW [dbo].[uv_tipo_identificacion]
AS
SELECT  id,
		tipoIdentificacion,
		nombre,
		admiteLetras,
		longitudMinima,
		longitudMaxima
FROM	TipoIdentificacion
GO
