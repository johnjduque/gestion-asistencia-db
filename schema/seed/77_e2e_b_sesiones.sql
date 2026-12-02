USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-11-30, paquete B (sesiones extraordinarias). Migracion 78. Idempotente; no pisa el valor administrado del parametro.
--   SESION/DURACION_MAXIMA_HORAS: una sesion creada o reprogramada a mano no puede durar mas de este numero de horas (H-21).
--   SES_029: la sesion solicitada ya empezo (H-02).   SES_030: la sesion supera la duracion maxima ({} = horas) (H-21).
--   SES_031: la solicitud venció antes de aprobarse (H-02).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('SESION', 'DURACION_MAXIMA_HORAS', N'6', 'INT', N'6')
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
    ('SES_029', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe empezar en una fecha y hora futuras; no se puede programar ni mover una sesión a un momento que ya pasó.'),
    ('SES_030', 'BUSINESS_ERROR', 'MEDIO', N'La sesión no puede durar más de {} horas.'),
    ('SES_031', 'BUSINESS_ERROR', 'MEDIO', N'La solicitud venció porque la sesión ya empezó; el docente debe solicitar una nueva fecha.')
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
    ('SES_029', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-02: fechaHoraInicio es anterior o igual a la hora actual (usp_validar_sesion_extraordinaria_interno); la sesion no se crea ni se reprograma.'),
    ('SES_030', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-21: la duracion de la sesion supera SESION/DURACION_MAXIMA_HORAS ({} horas); la sesion no se crea ni se reprograma.'),
    ('SES_031', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-02: usp_aprobar_solicitud_sesion con la sesion {} sin cambios; la solicitud pendiente tiene fechaHoraInicio anterior o igual a la hora actual.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
