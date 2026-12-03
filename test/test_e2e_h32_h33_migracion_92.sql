-- E2E H-32/H-33: migracion 92 up -> down -> up (usp_consultar_grupos_paginado con @codigoCaracter y las columnas de periodo).
-- Lo ejecuta test/test_e2e_h32_h33_migracion_92.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 92).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EH32_MIG92_UP1_OK / E2EH32_MIG92_DOWN_OK / E2EH32_MIG92_UP2_OK / E2EH32_MIG92_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_grupos_paginado')) NOT LIKE N'%@caracterNormalizado%'
    THROW 59985, 'TEST FAILED: E2EH32_MIG92 la base inicial no tiene la 92 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_grupos_paginado')) NOT LIKE N'%@caracterNormalizado%'
   OR NOT EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_consultar_grupos_paginado') AND name = N'@codigoCaracter')
    THROW 59986, 'TEST FAILED: E2EH32_MIG92 el up no deja el parametro @codigoCaracter ni el filtro.', 1;
PRINT 'E2EH32_MIG92_UP1_OK';
GO
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_grupos_paginado')) LIKE N'%@caracterNormalizado%'
   OR EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_consultar_grupos_paginado') AND name = N'@codigoCaracter')
    THROW 59987, 'TEST FAILED: E2EH32_MIG92 el down no quito el parametro ni el filtro.', 1;
PRINT 'E2EH32_MIG92_DOWN_OK';
GO
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_up.sql
GO
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_grupos_paginado')) NOT LIKE N'%@caracterNormalizado%'
   OR NOT EXISTS (SELECT 1 FROM sys.parameters WHERE object_id = OBJECT_ID(N'dbo.usp_consultar_grupos_paginado') AND name = N'@codigoCaracter')
    THROW 59988, 'TEST FAILED: E2EH32_MIG92 el segundo up (idempotente) no deja el filtro.', 1;
PRINT 'E2EH32_MIG92_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59989, 'TEST FAILED: E2EH32_MIG92 transaccion abierta.', 1;
PRINT 'E2EH32_MIG92_ROLLBACK_OK';
GO
