USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E-C (H-41): MQR_010 = el estudiante autenticado supero el limite de intentos con un codigo de matricula invalido (429). El marcador {}
-- lo llena el backend con la espera restante ("10 minutos", "45 segundos"). Idempotente (MERGE por codigo).
-- Mismo contenido que migrations/82_e2e_c_matricula_qr_up.sql.
MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('MQR_010', 'SECURITY_ERROR', 'BAJO', N'Superaste el número de intentos permitidos con un código de matrícula inválido. Inténtalo de nuevo en {}.')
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
    ('MQR_010', 'SECURITY_ERROR', 'BAJO', N'Bloqueo por intentos fallidos de codigo de matricula: el usuario supero MATRICULA_QR/PIN_MAX_FALLOS fallos dentro de MATRICULA_QR/PIN_VENTANA_MINUTOS; espera restante [{}].')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
