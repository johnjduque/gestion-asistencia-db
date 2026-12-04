-- E2E texto INP del plan de estudio: migracion 95 up -> down -> up (H-29: mensajes GEN_002/GEN_003 con 'INP (año de vigencia)').
-- Lo ejecuta test/test_e2e_texto_inp_migracion_95.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 95).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EINP_MIG95_UP1_OK / E2EINP_MIG95_DOWN_OK / E2EINP_MIG95_UP2_OK / E2EINP_MIG95_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%INP (año de vigencia)%'
    THROW 59990, 'TEST FAILED: E2EINP_MIG95 la base inicial no tiene la 95 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/95_e2e_texto_inp_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%@p_param2 = N''INP (año de vigencia)''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%@p_param1 = N''INP (año de vigencia)''%'
    THROW 59991, 'TEST FAILED: E2EINP_MIG95 el up no deja el texto INP (año de vigencia) en GEN_002 y GEN_003.', 1;
PRINT 'E2EINP_MIG95_UP1_OK';
GO
:r $(MIGDIR)/95_e2e_texto_inp_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) LIKE N'%INP (año de vigencia)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%@p_param2 = ''inp''%'
    THROW 59992, 'TEST FAILED: E2EINP_MIG95 el down no restauro el literal inp.', 1;
PRINT 'E2EINP_MIG95_DOWN_OK';
GO
:r $(MIGDIR)/95_e2e_texto_inp_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%@p_param2 = N''INP (año de vigencia)''%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%@p_param1 = N''INP (año de vigencia)''%'
    THROW 59993, 'TEST FAILED: E2EINP_MIG95 el segundo up no deja el texto INP (año de vigencia).', 1;
PRINT 'E2EINP_MIG95_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59994, 'TEST FAILED: E2EINP_MIG95 transaccion abierta.', 1;
PRINT 'E2EINP_MIG95_ROLLBACK_OK';
GO
