-- E2E H-16: migracion 88 up -> down -> up (horasPeriodo en los resumenes de asistencia del docente y del estudiante).
-- Lo ejecuta test/test_e2e_h16_migracion_88.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 88).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EH16_MIG88_UP1_OK / E2EH16_MIG88_DOWN_OK / E2EH16_MIG88_UP2_OK / E2EH16_MIG88_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
    THROW 59985, 'TEST FAILED: E2EH16_MIG88 la base inicial no tiene la 88 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/88_e2e_h16_horas_periodo_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
    THROW 59986, 'TEST FAILED: E2EH16_MIG88 el up no deja horasPeriodo en los dos SP.', 1;
PRINT 'E2EH16_MIG88_UP1_OK';
GO
:r $(MIGDIR)/88_e2e_h16_horas_periodo_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) LIKE N'%horasPeriodo                   = r.horasPeriodo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado')) LIKE N'%horasPeriodo                   = r.horasPeriodo%'
    THROW 59987, 'TEST FAILED: E2EH16_MIG88 el down no restauro los SP anteriores.', 1;
PRINT 'E2EH16_MIG88_DOWN_OK';
GO
:r $(MIGDIR)/88_e2e_h16_horas_periodo_up.sql
GO
:r $(MIGDIR)/88_e2e_h16_horas_periodo_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_grupo_docente_paginado')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
    THROW 59988, 'TEST FAILED: E2EH16_MIG88 el segundo up no deja horasPeriodo en los dos SP.', 1;
PRINT 'E2EH16_MIG88_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59989, 'TEST FAILED: E2EH16_MIG88 transaccion abierta.', 1;
PRINT 'E2EH16_MIG88_ROLLBACK_OK';
GO
