USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E paquete P2 (2026-12-10; migracion 116): parametros y mensajes de las reglas de sesiones, tomas y reclamos.
--   TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS (V2B-112): una toma recien abierta no se cierra para abrir otra antes de estos segundos
--     (el doble clic en "Nueva toma" abria dos tomas y la primera quedaba cerrada con faltas falsas).
--   Mensajes TOM_013 (toma recien abierta), SES_034 (sesion en curso o con tomas no se ajusta), SES_035 (fuera del periodo del grupo),
--   SES_036 (dia festivo), SES_037 (duracion minima), SES_038 (sesion cancelada no se ajusta), REV_030 (con tomas el reclamo exige la toma),
--   REV_031 (reclamo sobre sesion cancelada) y REV_032 (reclamo sobre sesion que no inicio).
-- Idempotente (MERGE por clave natural; los parametros no pisan `valor` si el administrador ya lo cambio).
-- Mismo contenido que migrations/116_e2e_p2_sesiones_tomas_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('TOMA_ASISTENCIA', 'SEGUNDOS_MINIMOS_ENTRE_TOMAS',        N'5',           'INT',    N'5')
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
    ('TOM_013', 'BUSINESS_ERROR', 'BAJO',  N'Acabas de abrir una toma. Espera unos segundos antes de abrir otra.'),
    ('SES_034', 'BUSINESS_ERROR', 'MEDIO', N'No se puede ajustar una sesión que está en curso o que ya tiene tomas de asistencia.'),
    ('SES_035', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe quedar dentro de las fechas del período académico del grupo ({}).'),
    ('SES_036', 'BUSINESS_ERROR', 'MEDIO', N'El {} es un día festivo ({}); no se programan clases ese día.'),
    ('SES_037', 'BUSINESS_ERROR', 'MEDIO', N'La sesión debe durar al menos {} minutos.'),
    ('SES_038', 'BUSINESS_ERROR', 'MEDIO', N'La sesión está cancelada; no se puede ajustar su horario.'),
    ('REV_030', 'BUSINESS_ERROR', 'MEDIO', N'Esta sesión tiene tomas de asistencia: indica la toma a la que corresponde tu reclamo.'),
    ('REV_031', 'BUSINESS_ERROR', 'MEDIO', N'La sesión fue cancelada; no admite reclamos de asistencia.'),
    ('REV_032', 'BUSINESS_ERROR', 'MEDIO', N'La sesión aún no ha iniciado; solo puedes reclamar una inasistencia ya registrada.')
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
    ('TOM_013', 'BUSINESS_ERROR', 'BAJO',  N'Regla: la toma abierta [{}] de la sesion [{}] se abrio hace menos de {} s (TOMA_ASISTENCIA/SEGUNDOS_MINIMOS_ENTRE_TOMAS); sin escrituras.'),
    ('SES_034', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-135: la sesion [{}] esta en curso o ya tiene tomas o asistencia (ufn_sesion_tiene_asistencia); no se cambia su horario; sin escrituras.'),
    ('SES_035', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-133/V2B-093: el periodo del grupo cubre [{}]; la fecha local de la sesion es [{}] y cae fuera del periodo [{}]; sin escrituras.'),
    ('SES_036', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E ola 4 F-05: la fecha local [{}] es el dia festivo activo [{}]; sin escrituras.'),
    ('SES_037', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E ola 4 F-07: HORARIO/DURACION_MINIMA_MINUTOS exige {} min y la sesion dura {} min; sin escrituras.'),
    ('SES_038', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-134: la sesion [{}] esta cancelada (SesionCancelacion existe); no se ajusta su horario; sin escrituras.'),
    ('REV_030', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-158: la sesion [{}] tiene {} toma(s) y el reclamo llego sin toma; sin escrituras.'),
    ('REV_031', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-157: la sesion [{}] esta cancelada (SesionCancelacion existe); no admite reclamos; sin escrituras.'),
    ('REV_032', 'BUSINESS_ERROR', 'MEDIO', N'Regla V2B-157: la sesion [{}] no ha iniciado (inicio posterior a SYSUTCDATETIME()); no admite reclamos; sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
