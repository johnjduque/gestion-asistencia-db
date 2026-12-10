-- E2E paquete P2: migraciones 116 a 119 down -> up -> up (idempotente). Lo ejecuta test/test_e2e_p2_migraciones.ps1 con sqlcmd y la variable MIGDIR.
-- Parte de una BD ya desplegada desde schema/ (con las cuatro). Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EP2_MIG_DOWN_OK / E2EP2_MIG_UP1_OK / E2EP2_MIG_UP2_OK / E2EP2_MIG_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_ID(N'dbo.ufn_sesion_esta_en_curso') IS NULL OR OBJECT_ID(N'dbo.usp_validar_sesion_calendario_interno') IS NULL
   OR OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NOT NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_radicar_solicitud_revision_interno')) NOT LIKE N'%REV_031%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_sesiones_grupo_docente')) NOT LIKE N'%canceladaPorFestivo%'
    THROW 59990, 'TEST FAILED: E2EP2_MIG la base inicial no tiene las migraciones 116 a 119 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_down.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_down.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_down.sql
GO
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_down.sql
GO
IF OBJECT_ID(N'dbo.ufn_sesion_esta_en_curso') IS NOT NULL OR OBJECT_ID(N'dbo.usp_validar_sesion_calendario_interno') IS NOT NULL
   OR OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_evaluar_alertas_inasistencia_grupo')) NOT LIKE N'%ufn_revision_cancelacion_reabrible%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_radicar_solicitud_revision_interno')) LIKE N'%REV_031%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_sesiones_grupo_docente')) LIKE N'%canceladaPorFestivo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_abrir_toma_asistencia')) LIKE N'%SEGUNDOS_MINIMOS_ENTRE_TOMAS%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_actualizar_sesion_interno')) LIKE N'%usp_validar_sesion_calendario_interno%'
   OR NOT EXISTS (SELECT 1 FROM dbo.TransicionRevisionCancelacion WHERE id = '7C1E0C40-5E51-4C0A-9A01-000000000003')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'TOMA_ASISTENCIA' AND clave = 'SEGUNDOS_MINIMOS_ENTRE_TOMAS')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('TOM_013', 'SES_034', 'SES_035', 'SES_036', 'SES_037', 'SES_038', 'REV_030', 'REV_031', 'REV_032'))
    THROW 59991, 'TEST FAILED: E2EP2_MIG el down no devolvio los objetos, la transicion, los parametros y los mensajes a su estado anterior.', 1;
PRINT 'E2EP2_MIG_DOWN_OK';
GO
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_up.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_up.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_up.sql
GO
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_sesion_esta_en_curso') IS NULL OR OBJECT_ID(N'dbo.usp_validar_sesion_calendario_interno') IS NULL
   OR OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NOT NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_evaluar_alertas_inasistencia_grupo')) LIKE N'%ufn_revision_cancelacion_reabrible%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_radicar_solicitud_revision_interno')) NOT LIKE N'%REV_031%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_sesiones_grupo_docente')) NOT LIKE N'%canceladaPorFestivo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_abrir_toma_asistencia')) NOT LIKE N'%SEGUNDOS_MINIMOS_ENTRE_TOMAS%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_actualizar_sesion_interno')) NOT LIKE N'%usp_validar_sesion_calendario_interno%'
   OR EXISTS (SELECT 1 FROM dbo.TransicionRevisionCancelacion WHERE id = '7C1E0C40-5E51-4C0A-9A01-000000000003')
   OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'TOMA_ASISTENCIA' AND clave = 'SEGUNDOS_MINIMOS_ENTRE_TOMAS')
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('TOM_013', 'SES_034', 'SES_035', 'SES_036', 'SES_037', 'SES_038', 'REV_030', 'REV_031', 'REV_032')) <> 9
    THROW 59992, 'TEST FAILED: E2EP2_MIG el up no deja los objetos, la transicion borrada, el parametro y los nueve mensajes.', 1;
PRINT 'E2EP2_MIG_UP1_OK';
GO
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_up.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_up.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_up.sql
GO
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NOT NULL OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('TOM_013', 'SES_034', 'SES_035', 'SES_036', 'SES_037', 'SES_038', 'REV_030', 'REV_031', 'REV_032')) <> 9
    THROW 59993, 'TEST FAILED: E2EP2_MIG el segundo up (idempotente) cambio el resultado.', 1;
PRINT 'E2EP2_MIG_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59994, 'TEST FAILED: E2EP2_MIG transaccion abierta.', 1;
PRINT 'E2EP2_MIG_ROLLBACK_OK';
GO
