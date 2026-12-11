USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- A1 Reglas y cierre (2026-12-10; migraciones 130 a 134): parametros y mensajes de las reglas del paquete.
--   SESION/CODIGO_TIPO_CANCELACION_DOCENTE y SESION/CODIGO_TIPO_CANCELACION_COORDINADOR (N5): codigos de TipoCancelacionSesion con que el
--     docente y el coordinador guardan la cancelacion de una sesion (la del coordinador y el rechazo de una solicitud de sesion ya no se
--     guardan como DOCENTE).
--   REVISION_CANCELACION/MAX_REPROPUESTAS (5B): cuantas veces el docente puede volver a proponer una cancelacion que el coordinador rechazo.
--     0 = sin limite (decision del tema 5B).
--   RCN_017: se supero REVISION_CANCELACION/MAX_REPROPUESTAS. ERR_CUPO_GRUPO_INVALIDO: el cupo de un grupo debe ser mayor que cero (antes solo
--   lo rechazaba la peticion HTTP con 400).
-- Idempotente (MERGE por clave natural; los parametros no pisan `valor` si el administrador ya lo cambio).
-- Mismo contenido que migrations/130_a1_tipo_cancelacion_coordinador_up.sql (parametros y tipo) y migrations/131 a 133 (mensajes).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('SESION',               'CODIGO_TIPO_CANCELACION_DOCENTE',      N'DOCENTE',      'STRING', N'DOCENTE'),
    ('SESION',               'CODIGO_TIPO_CANCELACION_COORDINADOR',  N'COORDINADOR',  'STRING', N'COORDINADOR'),
    ('REVISION_CANCELACION', 'MAX_REPROPUESTAS',                     N'0',            'INT',    N'0')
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
    ('RCN_017', 'BUSINESS_ERROR', 'MEDIO', N'Esta propuesta de cancelación ya se volvió a presentar {} veces después de ser rechazada; no se admite una nueva propuesta.'),
    ('ERR_CUPO_GRUPO_INVALIDO', 'VALIDATION_ERROR', 'MEDIO', N'El cupo del grupo debe ser mayor que cero.')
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
    ('RCN_017', 'BUSINESS_ERROR', 'MEDIO', N'Regla 5B: la propuesta ya se volvio a presentar {} veces tras un rechazo y REVISION_CANCELACION/MAX_REPROPUESTAS es {} (revision [{}]); sin escrituras.'),
    ('ERR_CUPO_GRUPO_INVALIDO', 'VALIDATION_ERROR', 'MEDIO', N'Regla A1: @cupoMaximo [{}] del grupo [{}] es menor o igual que cero; el cupo es opcional pero, si llega, debe ser mayor que cero; sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
