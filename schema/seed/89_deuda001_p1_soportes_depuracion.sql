USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-001 P1 / TD-CULM001-D-04 (migracion 98): depuracion de soportes en borrador (DRAFT) que nunca se adjuntaron.
--   ARCHIVO/ESTADO_HUERFANO           estado del soporte depurado (ORPHAN; sin literal quemado en los SP)
--   ARCHIVO/DIAS_DEPURACION_BORRADOR  dias que un borrador espera antes de ser depurado (7)
--   ARC_007: el soporte no es elegible para depuracion (adjuntado o aun no vencido).
-- Idempotente (MERGE por clave natural); los parametros no pisan `valor` si el administrador ya lo cambio.
-- Mismo contenido que migrations/98_deuda001_p1_depuracion_soportes_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('ARCHIVO', 'ESTADO_HUERFANO',          N'ORPHAN', 'STRING', N'ORPHAN'),
    ('ARCHIVO', 'DIAS_DEPURACION_BORRADOR', N'7',      'INT',    N'7')
) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('ARC_007', 'BUSINESS_ERROR', 'MEDIO', N'El soporte no se puede depurar: está adjuntado a una solicitud o aún no venció el plazo.')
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
    ('ARC_007', 'BUSINESS_ERROR', 'MEDIO', N'TD-CULM001-D-04: el soporte no es elegible para depuracion (estado distinto de borrador o fechaRegistroUtc posterior a la referencia menos ARCHIVO/DIAS_DEPURACION_BORRADOR dias); sin cambios.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
