USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-12-10, paquete P1 (integridad de administracion y decanatura). Migracion 112. Idempotente; no pisa el valor administrado de los parametros.
--   PERIODO/ANIO_MINIMO y PERIODO/ANIO_MAXIMO: anios admitidos en las fechas de un periodo academico (2000 y 2100). Un periodo del anio 0001 o
--   cerca de 9999 se aceptaba (o desbordaba el calculo de la fecha de fin y respondia 500).
--   PER_013: las fechas del periodo caen fuera del rango de anios ({} = anio minimo, {} = anio maximo).
--   FAC_003: el alta de un decano no desplaza al titular activo de la facultad indicada (F-02).
--   FAC_004: no se inactiva una facultad con programas activos.
--   PROG_009: el alta de un coordinador no desplaza al coordinador activo del programa indicado (F-03).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('PERIODO', 'ANIO_MINIMO', N'2000', 'INT', N'2000'),
    ('PERIODO', 'ANIO_MAXIMO', N'2100', 'INT', N'2100')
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
    ('PER_013', 'BUSINESS_ERROR', 'MEDIO', N'Las fechas del período deben estar entre los años {} y {}.'),
    ('FAC_003', 'BUSINESS_ERROR', 'ALTO',  N'La facultad ya tiene un decano titular activo. Para cambiarlo, edita la facultad.'),
    ('FAC_004', 'BUSINESS_ERROR', 'ALTO',  N'No se puede inactivar la facultad porque tiene programas activos. Inactiva primero sus programas.'),
    ('PROG_009', 'BUSINESS_ERROR', 'ALTO', N'El programa ya tiene un coordinador activo. Para cambiarlo, edita el programa.')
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
    ('PER_013', 'BUSINESS_ERROR', 'MEDIO', N'Regla E2E P1: el anio de fechaInicio o fechaFin del periodo esta fuera de [PERIODO/ANIO_MINIMO, PERIODO/ANIO_MAXIMO] ({}..{}); no se escribe nada.'),
    ('FAC_003', 'BUSINESS_ERROR', 'ALTO',  N'Regla E2E F-02: la facultad {} ya tiene un decano activo distinto del que se registra; el alta no lo desplaza (el cambio de titular es usp_actualizar_facultad); sin escrituras.'),
    ('FAC_004', 'BUSINESS_ERROR', 'ALTO',  N'Regla E2E P1: la facultad {} tiene al menos un Programa activo (Programa.estado = 1); no se inactiva.'),
    ('PROG_009', 'BUSINESS_ERROR', 'ALTO', N'Regla E2E F-03: el programa {} ya tiene un coordinador activo distinto del que se registra; el alta no lo desplaza (el cambio de coordinador es usp_actualizar_programa_academico); sin escrituras.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
