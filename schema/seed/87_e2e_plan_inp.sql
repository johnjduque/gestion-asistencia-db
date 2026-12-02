USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-11-30, H-31 (el plan de estudio aceptaba cualquier entero positivo como INP, p. ej. 1800). Migracion 87. Idempotente; no pisa el valor administrado de los parametros.
--   El INP del plan es el anio de vigencia (YYYY) o el anio y el periodo (YYYYP, p. ej. 20241). El Frontend toma los primeros 4 digitos como anio.
--   PLAN_ESTUDIO/INP_ANIO_MINIMO     primer anio admitido (1990).
--   PLAN_ESTUDIO/INP_ANIOS_FUTURO    cuantos anios por delante del actual se admiten (5): un plan se puede registrar con antelacion.
--   PLAN_ESTUDIO/INP_PERIODO_MAXIMO  mayor periodo admitido en el formato YYYYP (3: semestres 1 y 2 e intersemestral).
--   PLA_007: el INP no tiene el formato esperado o su anio queda fuera del rango ({} = anio minimo, {} = anio maximo).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('PLAN_ESTUDIO', 'INP_ANIO_MINIMO',    N'1990', 'INT', N'1990'),
    ('PLAN_ESTUDIO', 'INP_ANIOS_FUTURO',   N'5',    'INT', N'5'),
    ('PLAN_ESTUDIO', 'INP_PERIODO_MAXIMO', N'3',    'INT', N'3')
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
    ('PLA_007', 'BUSINESS_ERROR', 'MEDIO', N'El INP del plan debe ser un año (por ejemplo 2027) o un año con su periodo (por ejemplo 20271), entre {} y {}.')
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
    ('PLA_007', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E H-31: usp_registrar_o_actualizar_plan_estudio recibio un inp que no es YYYY ni YYYYP (periodo 1..PLAN_ESTUDIO/INP_PERIODO_MAXIMO) o cuyo anio esta fuera de [PLAN_ESTUDIO/INP_ANIO_MINIMO, anio actual + PLAN_ESTUDIO/INP_ANIOS_FUTURO]; el plan no se crea ni se modifica.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
