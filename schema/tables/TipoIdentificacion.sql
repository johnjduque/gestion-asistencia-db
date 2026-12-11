USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-006B (migracion 146): cada tipo guarda su regla de formato del numero de identificacion (admiteLetras, longitudMinima y
-- longitudMaxima); la aplica dbo.ufn_validar_numero_identificacion_tipo. Los valores se siembran en schema/seed/01_tipo_identificacion.sql.
IF OBJECT_ID('dbo.[TipoIdentificacion]', 'U') IS NULL
BEGIN
CREATE TABLE [dbo].[TipoIdentificacion] (
    [id] uniqueidentifier NOT NULL,
    [tipoIdentificacion] nvarchar(5) NOT NULL,
    [nombre] nvarchar(50) NOT NULL,
    [admiteLetras] bit NOT NULL,
    [longitudMinima] int NOT NULL,
    [longitudMaxima] int NOT NULL
);

ALTER TABLE [dbo].[TipoIdentificacion] ADD CONSTRAINT [PK_TipoIdentificacion] PRIMARY KEY CLUSTERED ([id]);
ALTER TABLE [dbo].[TipoIdentificacion] ADD CONSTRAINT [CK_TipoIdentificacion_longitud]
    CHECK ([longitudMinima] >= 1 AND [longitudMaxima] >= [longitudMinima]);
END
GO
