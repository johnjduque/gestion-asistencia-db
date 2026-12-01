-- E2E paquete G: migracion 85 up -> down -> up (ufn_sesion_tiene_asistencia y uv_sesion_estado.tieneAsistencia, @exigirHabilitado del validador de
-- grupo, mensajes CTA_001..CTA_003). Lo ejecuta test/test_e2e_g_migracion_85.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde
-- schema/ (con la 85). Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EG_MIG85_UP1_OK      el up sobre una BD ya desplegada deja la funcion, la columna, el parametro y los mensajes (idempotente)
--   E2EG_MIG85_DOWN_OK     el down restaura la version de la 84: sin funcion, sin columna, sin parametro, sin mensajes y la regla de cancelar en cada SP
--   E2EG_MIG85_UP2_OK      el up (dos veces) vuelve a dejar todo
--   E2EG_MIG85_ROLLBACK_OK la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_ID(N'dbo.ufn_sesion_tiene_asistencia', N'FN') IS NULL
    THROW 59990, 'TEST FAILED: E2EG_MIG85 la base inicial no tiene la 85 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/85_e2e_g_datos_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_sesion_tiene_asistencia', N'FN') IS NULL
   OR NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.uv_sesion_estado') AND name = N'tieneAsistencia')
   OR NOT EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_validar_grupo_exista_por_id_interno') AND name = N'@exigirHabilitado')
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003')) <> 3
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003')) <> 3
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion')) NOT LIKE N'%ufn_sesion_tiene_asistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion_coordinador')) NOT LIKE N'%ufn_sesion_tiene_asistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_consulta_grupo_docente_titular_interno')) NOT LIKE N'%@exigirHabilitado = 0%'
    THROW 59991, 'TEST FAILED: E2EG_MIG85 el up no deja los objetos de la 85.', 1;
PRINT 'E2EG_MIG85_UP1_OK';
GO
:r $(MIGDIR)/85_e2e_g_datos_down.sql
GO
IF OBJECT_ID(N'dbo.ufn_sesion_tiene_asistencia', N'FN') IS NOT NULL
   OR EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.uv_sesion_estado') AND name = N'tieneAsistencia')
   OR EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_validar_grupo_exista_por_id_interno') AND name = N'@exigirHabilitado')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003'))
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003'))
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion')) LIKE N'%ufn_sesion_tiene_asistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion')) NOT LIKE N'%FROM dbo.TomaAsistencia t WHERE t.sesion = @idSesionDefecto%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cancelar_sesion_coordinador')) LIKE N'%ufn_sesion_tiene_asistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_consulta_grupo_docente_titular_interno')) LIKE N'%@exigirHabilitado%'
    THROW 59992, 'TEST FAILED: E2EG_MIG85 el down no restauro la version de la 84.', 1;
PRINT 'E2EG_MIG85_DOWN_OK';
GO
:r $(MIGDIR)/85_e2e_g_datos_up.sql
GO
:r $(MIGDIR)/85_e2e_g_datos_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_sesion_tiene_asistencia', N'FN') IS NULL
   OR NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.uv_sesion_estado') AND name = N'tieneAsistencia')
   OR NOT EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_validar_grupo_exista_por_id_interno') AND name = N'@exigirHabilitado')
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('CTA_001', 'CTA_002', 'CTA_003')) <> 3
    THROW 59993, 'TEST FAILED: E2EG_MIG85 el segundo up no deja los objetos de la 85.', 1;
PRINT 'E2EG_MIG85_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59994, 'TEST FAILED: E2EG_MIG85 transaccion abierta.', 1;
PRINT 'E2EG_MIG85_ROLLBACK_OK';
GO
