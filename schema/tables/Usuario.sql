USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.[Usuario]', 'U') IS NULL
BEGIN
CREATE TABLE [dbo].[Usuario] (
    [id] uniqueidentifier NOT NULL,
    [tipoIdIdentificacion] uniqueidentifier NOT NULL,
    [numeroIdentificacion] nvarchar(20) NOT NULL,
    [primerApellido] nvarchar(50) NOT NULL,
    [segundoApellido] nvarchar(50) NOT NULL,
    [primerNombre] nvarchar(50) NOT NULL,
    [segundoNombre] nvarchar(50) NOT NULL,
    [correo] nvarchar(100) NOT NULL,
    [correoConfirmado] bit NOT NULL,
    [estado] bit NOT NULL
);

ALTER TABLE [dbo].[Usuario] ADD CONSTRAINT [PK_Usuario] PRIMARY KEY CLUSTERED ([id]);
END
GO

-- TD-093 (migracion 96): un correo por persona (collation CI: no distingue mayusculas).
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_Usuario_correo' AND object_id = OBJECT_ID('dbo.Usuario'))
    CREATE UNIQUE NONCLUSTERED INDEX UX_Usuario_correo ON dbo.Usuario (correo);
GO

-- TD-093 (migracion 96): un documento (tipo y numero) por persona.
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_Usuario_tipo_numero' AND object_id = OBJECT_ID('dbo.Usuario'))
    CREATE UNIQUE NONCLUSTERED INDEX UX_Usuario_tipo_numero ON dbo.Usuario (tipoIdIdentificacion, numeroIdentificacion);
GO
