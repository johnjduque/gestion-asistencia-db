USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-093 (migracion 96): rechazos del alta de decano y coordinador cuando la persona ya tiene el rol.
--   DEC_021: ya es decano, pero inactivo (DEC_020 cubre al decano activo).
--   COO_004: ya es coordinador activo. COO_005: ya es coordinador, pero inactivo.
-- TD-104 (mismo paquete de cierre): RTM_001, tope de conexiones de tiempo real (SSE) por usuario (429).
-- Idempotente (MERGE por codigo). Mismo contenido que migrations/96_td093_unicidad_altas_up.sql.
MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('DEC_021', 'BUSINESS_ERROR', 'MEDIO', N'La persona ya está registrada como decano, pero está inactiva. Actívala desde la lista de decanos.'),
    ('COO_004', 'BUSINESS_ERROR', 'MEDIO', N'La persona ya está registrada como coordinador.'),
    ('COO_005', 'BUSINESS_ERROR', 'MEDIO', N'La persona ya está registrada como coordinador, pero está inactiva. Actívala desde la lista de coordinadores.'),
    ('RTM_001', 'BUSINESS_ERROR', 'BAJO',  N'Tienes demasiadas pestañas abiertas con actualizaciones en tiempo real. Cierra alguna y vuelve a intentar.')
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
    ('DEC_021', 'BUSINESS_ERROR', 'MEDIO', N'Regla TD-093: la persona tiene un registro de Decano inactivo (Decano.estado = 0); el alta no lo reactiva; sin escrituras.'),
    ('COO_004', 'BUSINESS_ERROR', 'MEDIO', N'Regla TD-093: la persona ya tiene un registro de Coordinador activo (Coordinador.estado = 1); sin escrituras.'),
    ('COO_005', 'BUSINESS_ERROR', 'MEDIO', N'Regla TD-093: la persona tiene un registro de Coordinador inactivo (Coordinador.estado = 0); el alta no lo reactiva; sin escrituras.'),
    ('RTM_001', 'BUSINESS_ERROR', 'BAJO',  N'Regla TD-104: el usuario supero el tope de conexiones SSE simultaneas (app.adapters.realtime.max-conexiones-por-usuario).')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
