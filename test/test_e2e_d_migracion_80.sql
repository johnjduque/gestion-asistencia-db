-- Migracion 80 up -> down -> up (campana E2E 2026-11-30, paquete D: padron y busquedas). Lo ejecuta test/test_e2e_d_migracion_80.ps1 con sqlcmd y la
-- variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 80). Todo ocurre dentro de UNA transaccion que se revierte.
--   E2ED_MIG80_UP1_OK       el up sobre una BD ya desplegada deja los objetos nuevos (idempotente)
--   E2ED_MIG80_DOWN_OK      el down restaura el texto anterior (sin fila sin grupo, sin busqueda por correo, KPI por grupos y collation de la BD)
--   E2ED_MIG80_UP2_OK       el up (dos veces) vuelve a dejar los objetos nuevos
--   E2ED_MIG80_ROLLBACK_OK  la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID('dbo.uv_estudiante')) NOT LIKE N'%CAST(NULL AS UNIQUEIDENTIFIER),%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_estudiantes_institucion_paginado')) NOT LIKE N'%u.correo COLLATE Latin1_General_100_CI_AI%'
    THROW 59790, 'TEST FAILED: E2ED_MIG80 la base inicial no tiene los objetos de la 80 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/80_e2e_d_padron_busquedas_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID('dbo.uv_estudiante')) NOT LIKE N'%CAST(NULL AS UNIQUEIDENTIFIER),%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_estudiantes_institucion_paginado')) NOT LIKE N'%u.correo COLLATE Latin1_General_100_CI_AI%'
    THROW 59791, 'TEST FAILED: E2ED_MIG80 el up no es idempotente sobre la base desplegada.', 1;
PRINT 'E2ED_MIG80_UP1_OK';
GO
:r $(MIGDIR)/80_e2e_d_padron_busquedas_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID('dbo.uv_estudiante')) LIKE N'%CAST(NULL AS UNIQUEIDENTIFIER),%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_estudiantes_institucion_paginado')) LIKE N'%COLLATE Latin1_General_100_CI_AI%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_asignaturas_paginado')) LIKE N'%COLLATE Latin1_General_100_CI_AI%'
    THROW 59792, 'TEST FAILED: E2ED_MIG80 el down no restauro el texto anterior de los objetos.', 1;
PRINT 'E2ED_MIG80_DOWN_OK';
GO
:r $(MIGDIR)/80_e2e_d_padron_busquedas_up.sql
GO
:r $(MIGDIR)/80_e2e_d_padron_busquedas_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID('dbo.uv_estudiante')) NOT LIKE N'%CAST(NULL AS UNIQUEIDENTIFIER),%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_estudiantes_institucion_paginado')) NOT LIKE N'%u.correo COLLATE Latin1_General_100_CI_AI%'
   OR OBJECT_DEFINITION(OBJECT_ID('dbo.usp_buscar_asignaturas_paginado')) NOT LIKE N'%COLLATE Latin1_General_100_CI_AI%'
    THROW 59793, 'TEST FAILED: E2ED_MIG80 el up no dejo los objetos nuevos tras el down.', 1;
PRINT 'E2ED_MIG80_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0
    THROW 59794, 'TEST FAILED: E2ED_MIG80 transaccion abierta tras el rollback.', 1;
PRINT 'E2ED_MIG80_ROLLBACK_OK';
GO
