-- H-62: migracion 81 up -> down -> up (filtro de accion de la auditoria por fragmento en usp_consultar_auditoria_eventos_paginado). Lo ejecuta
-- test/test_h62_migracion_81.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 81). Todo ocurre dentro de UNA
-- transaccion que se revierte al final.
--   H62_MIG81_UP1_OK      el up sobre una BD ya desplegada deja el filtro por fragmento (idempotente)
--   H62_MIG81_DOWN_OK     el down restaura el filtro por igualdad exacta
--   H62_MIG81_UP2_OK      el up (dos veces) vuelve a dejar el filtro por fragmento
--   H62_MIG81_ROLLBACK_OK la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_auditoria_eventos_paginado')) NOT LIKE N'%Latin1_General_100_CI_AI%'
    THROW 59820, 'TEST FAILED: H62_MIG81 la base inicial no tiene la 81 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/81_h62_auditoria_filtro_accion_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_auditoria_eventos_paginado')) NOT LIKE N'%Latin1_General_100_CI_AI%'
    THROW 59821, 'TEST FAILED: H62_MIG81 el up no deja el filtro por fragmento.', 1;
PRINT 'H62_MIG81_UP1_OK';
GO
:r $(MIGDIR)/81_h62_auditoria_filtro_accion_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_auditoria_eventos_paginado')) LIKE N'%Latin1_General_100_CI_AI%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_auditoria_eventos_paginado')) NOT LIKE N'%a.action = @accionFiltro%'
    THROW 59822, 'TEST FAILED: H62_MIG81 el down no restauro el filtro exacto.', 1;
PRINT 'H62_MIG81_DOWN_OK';
GO
:r $(MIGDIR)/81_h62_auditoria_filtro_accion_up.sql
GO
:r $(MIGDIR)/81_h62_auditoria_filtro_accion_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_auditoria_eventos_paginado')) NOT LIKE N'%Latin1_General_100_CI_AI%'
    THROW 59823, 'TEST FAILED: H62_MIG81 el segundo up no deja el filtro por fragmento.', 1;
PRINT 'H62_MIG81_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59824, 'TEST FAILED: H62_MIG81 transaccion abierta.', 1;
PRINT 'H62_MIG81_ROLLBACK_OK';
GO
