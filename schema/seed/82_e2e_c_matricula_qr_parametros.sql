USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E-C (H-41): bloqueo del PIN/token de matricula del estudiante autenticado tras demasiados intentos con un codigo invalido.
--   MATRICULA_QR/PIN_MAX_FALLOS      intentos fallidos permitidos por usuario autenticado dentro de la ventana (el siguiente se bloquea).
--   MATRICULA_QR/PIN_VENTANA_MINUTOS ventana deslizante, en minutos, en la que se cuentan los fallos (y duracion del bloqueo desde el mas antiguo).
-- Los aciertos no cuentan. Sin fila en CatalogoParametroEdicion: no son editables por el administrador (limites de seguridad, como
-- MATRICULA_QR/LIMITE_IP_POR_MINUTO). Idempotente y sin pisar el valor administrado (WHEN MATCHED solo actualiza tipoDato y valorDefecto).
-- Mismo contenido que migrations/82_e2e_c_matricula_qr_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('MATRICULA_QR', 'PIN_MAX_FALLOS',      N'5',  'INT', N'5'),
    ('MATRICULA_QR', 'PIN_VENTANA_MINUTOS', N'15', 'INT', N'15')
) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
