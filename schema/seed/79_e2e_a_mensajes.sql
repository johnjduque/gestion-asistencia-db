USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E 2026-11-30, paquete A (migracion 79): mensajes propios de dos rechazos que reutilizaban un texto ajeno. Idempotente.
--   GRUP_004  codigo de grupo repetido para la asignatura en el periodo (usp_crear_grupo y usp_actualizar_grupo; H-29). Antes usaban
--             VAL_006, cuyo texto de catalogo es el del correo duplicado.
--   MQR_009   matricula por codigo apagada por el administrador (MATRICULA_QR.HABILITADA = false; H-65). Antes: 404 NOF_APP_011.
MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('GRUP_004', 'BUSINESS_ERROR', 'MEDIO', N'Ya existe un grupo con ese código para la asignatura en el período académico.'),
    ('MQR_009',  'BUSINESS_ERROR', 'MEDIO', N'La matrícula por código está deshabilitada por la institución.')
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
    ('GRUP_004', 'BUSINESS_ERROR', 'MEDIO', N'Regla de unicidad: ya existe en uv_grupo un grupo con el mismo codigo, asignatura y periodo academico.'),
    ('MQR_009',  'BUSINESS_ERROR', 'MEDIO', N'Regla: el parametro MATRICULA_QR/HABILITADA es false o no existe (fail-closed); la matricula por QR o PIN esta apagada.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
