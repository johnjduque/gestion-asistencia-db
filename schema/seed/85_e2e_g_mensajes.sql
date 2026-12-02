USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E-G (H-53): CTA_001..CTA_003 = etiqueta institucional del estado de la cuenta de acceso que devuelve la admision de un estudiante
-- (ACTIVA, PENDIENTE_VERIFICACION, PENDIENTE_SINCRONIZACION). El backend las lee del catalogo (campo nombreEstadoCuenta); el codigo del
-- estado sigue viajando aparte en estadoCuenta. Idempotente (MERGE por codigo).
-- Mismo contenido que migrations/85_e2e_g_datos_up.sql.
MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('CTA_001', 'INFORMATIVO', 'BAJO', N'Activa'),
    ('CTA_002', 'INFORMATIVO', 'BAJO', N'Pendiente de verificación'),
    ('CTA_003', 'INFORMATIVO', 'BAJO', N'Pendiente de sincronización')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

MERGE INTO [dbo].[CatalogoMensajeTecnico] AS Target
USING (VALUES
    ('CTA_001', 'INFORMATIVO', 'BAJO', N'Etiqueta del estado de cuenta ACTIVA: la cuenta de acceso existe y esta habilitada.'),
    ('CTA_002', 'INFORMATIVO', 'BAJO', N'Etiqueta del estado de cuenta PENDIENTE_VERIFICACION: cuenta nueva deshabilitada hasta que el titular active su cuenta con el enlace del correo.'),
    ('CTA_003', 'INFORMATIVO', 'BAJO', N'Etiqueta del estado de cuenta PENDIENTE_SINCRONIZACION: el proveedor de identidad fallo; la base de datos quedo confirmada y el desfase se repara al repetir.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
