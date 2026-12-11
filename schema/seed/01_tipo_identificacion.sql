USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- Sembrado Idempotente: Tipos de Identificación
-- TD-006B (decisión de Sergio, 2026-12-11): regla de formato del número por tipo. CC, TI, CE y PEP solo dígitos; PA letras y dígitos.
MERGE INTO [dbo].[TipoIdentificacion] AS Target
USING (VALUES
    ('A1B2C3D4-0000-0000-0000-000000000001', 'CC', N'Cédula de ciudadanía', 0, 6, 10),
    ('A1B2C3D4-0000-0000-0000-000000000002', 'TI', 'Tarjeta de identidad', 0, 6, 11),
    ('A1B2C3D4-0000-0000-0000-000000000003', 'PA', 'Pasaporte', 1, 5, 20),
    ('A1B2C3D4-0000-0000-0000-000000000004', 'CE', N'Cédula de extranjería', 0, 6, 10),
    ('A1B2C3D4-0000-0000-0000-000000000005', 'PEP', 'Permiso especial de permanencia', 0, 6, 15)
) AS Source (id, tipoIdentificacion, nombre, admiteLetras, longitudMinima, longitudMaxima)
ON (Target.tipoIdentificacion = Source.tipoIdentificacion)
WHEN MATCHED THEN
    UPDATE SET Target.nombre = Source.nombre,
               Target.admiteLetras = Source.admiteLetras,
               Target.longitudMinima = Source.longitudMinima,
               Target.longitudMaxima = Source.longitudMaxima
WHEN NOT MATCHED THEN
    INSERT (id, tipoIdentificacion, nombre, admiteLetras, longitudMinima, longitudMaxima)
    VALUES (TRY_CAST(Source.id AS UNIQUEIDENTIFIER), Source.tipoIdentificacion, Source.nombre,
            Source.admiteLetras, Source.longitudMinima, Source.longitudMaxima);
GO
