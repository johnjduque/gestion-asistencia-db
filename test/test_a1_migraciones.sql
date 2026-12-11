-- A1 Reglas y cierre: migraciones 130 a 134 down -> up -> up (idempotente). Lo ejecuta test/test_a1_migraciones.ps1 con sqlcmd y la variable MIGDIR.
-- Parte de una BD ya desplegada desde schema/ (con las cinco). Todo ocurre dentro de UNA transaccion que se revierte al final.
--   A1_MIG_DOWN_OK / A1_MIG_UP1_OK / A1_MIG_UP2_OK / A1_MIG_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF NOT EXISTS (SELECT 1 FROM dbo.TipoCancelacionSesion WHERE codigo = N'COORDINADOR')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_decidir_revision_cancelacion')) NOT LIKE N'%RCN_017%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ejecutar_cierre_masivo_periodo')) NOT LIKE N'%PASO 6B%'
    THROW 59980, 'TEST FAILED: A1_MIG la base inicial no tiene las migraciones 130 a 134 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_down.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_down.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_down.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_down.sql
GO
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_down.sql
GO
IF EXISTS (SELECT 1 FROM dbo.TipoCancelacionSesion WHERE codigo = N'COORDINADOR')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE (grupo = 'SESION' AND clave IN ('CODIGO_TIPO_CANCELACION_DOCENTE', 'CODIGO_TIPO_CANCELACION_COORDINADOR')) OR (grupo = 'REVISION_CANCELACION' AND clave = 'MAX_REPROPUESTAS'))
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('RCN_017', 'ERR_CUPO_GRUPO_INVALIDO'))
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('RCN_017', 'ERR_CUPO_GRUPO_INVALIDO'))
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion_coordinador')) LIKE N'%CODIGO_TIPO_CANCELACION_COORDINADOR%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion')) LIKE N'%CODIGO_TIPO_CANCELACION_DOCENTE%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_rechazar_solicitud_sesion')) LIKE N'%CODIGO_TIPO_CANCELACION_COORDINADOR%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_decidir_revision_cancelacion')) LIKE N'%RCN_017%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_destinatarios_revision_cancelacion')) LIKE N'%uv_decano%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_actualizar_grupo')) LIKE N'%ERR_CUPO_GRUPO_INVALIDO%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ejecutar_cierre_masivo_periodo')) LIKE N'%PASO 6B%'
    THROW 59981, 'TEST FAILED: A1_MIG el down no devolvio los objetos, el tipo, los parametros y los mensajes a su estado anterior.', 1;
PRINT 'A1_MIG_DOWN_OK';
GO
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_up.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_up.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_up.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_up.sql
GO
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_up.sql
GO
IF NOT EXISTS (SELECT 1 FROM dbo.TipoCancelacionSesion WHERE id = '7C1E0B10-5E51-4C0A-9A01-000000000004' AND codigo = N'COORDINADOR' AND esAutomatica = 0)
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE (grupo = 'SESION' AND clave IN ('CODIGO_TIPO_CANCELACION_DOCENTE', 'CODIGO_TIPO_CANCELACION_COORDINADOR')) OR (grupo = 'REVISION_CANCELACION' AND clave = 'MAX_REPROPUESTAS')) <> 3
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('RCN_017', 'ERR_CUPO_GRUPO_INVALIDO')) <> 2
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('RCN_017', 'ERR_CUPO_GRUPO_INVALIDO')) <> 2
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion_coordinador')) NOT LIKE N'%CODIGO_TIPO_CANCELACION_COORDINADOR%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion')) NOT LIKE N'%CODIGO_TIPO_CANCELACION_DOCENTE%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_rechazar_solicitud_sesion')) NOT LIKE N'%CODIGO_TIPO_CANCELACION_COORDINADOR%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_decidir_revision_cancelacion')) NOT LIKE N'%RCN_017%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_destinatarios_revision_cancelacion')) NOT LIKE N'%uv_decano%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_actualizar_grupo')) NOT LIKE N'%ERR_CUPO_GRUPO_INVALIDO%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_ejecutar_cierre_masivo_periodo')) NOT LIKE N'%PASO 6B%'
    THROW 59982, 'TEST FAILED: A1_MIG el up no deja el tipo, los tres parametros, los dos mensajes y los siete objetos.', 1;
PRINT 'A1_MIG_UP1_OK';
GO
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_up.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_up.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_up.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_up.sql
GO
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.TipoCancelacionSesion WHERE codigo = N'COORDINADOR') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE (grupo = 'SESION' AND clave IN ('CODIGO_TIPO_CANCELACION_DOCENTE', 'CODIGO_TIPO_CANCELACION_COORDINADOR')) OR (grupo = 'REVISION_CANCELACION' AND clave = 'MAX_REPROPUESTAS')) <> 3
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('RCN_017', 'ERR_CUPO_GRUPO_INVALIDO')) <> 2
    THROW 59983, 'TEST FAILED: A1_MIG el segundo up (idempotente) cambio el resultado.', 1;
PRINT 'A1_MIG_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59984, 'TEST FAILED: A1_MIG transaccion abierta.', 1;
PRINT 'A1_MIG_ROLLBACK_OK';
GO
