-- E2E decisiones de negocio: migracion 94 up -> down -> up (H-17 cancelados por inasistencia, H-18 materias del estudiante con estado, H-19 reapertura de la revision).
-- Lo ejecuta test/test_e2e_decisiones_migracion_94.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 94).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EDEC_MIG94_UP1_OK / E2EDEC_MIG94_DOWN_OK / E2EDEC_MIG94_UP2_OK / E2EDEC_MIG94_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
-- Decision 5B del 2026-12-10 (migracion 118): el esquema desplegado ya no tiene ufn_revision_cancelacion_reabrible; la precondicion solo exige el resto de la 94.
IF OBJECT_ID(N'dbo.usp_consultar_materias_estudiante') IS NULL OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_materias_estudiante')) NOT LIKE N'%esMatriculaActiva%'
    THROW 59990, 'TEST FAILED: E2EDEC_MIG94 la base inicial no tiene la 94 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/94_e2e_decisiones_negocio_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_evaluar_alertas_inasistencia_grupo')) NOT LIKE N'%ufn_revision_cancelacion_reabrible%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_kpis_decano')) NOT LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_comparativa_programas_facultad')) NOT LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_materias_estudiante')) NOT LIKE N'%esMatriculaActiva%'
    THROW 59991, 'TEST FAILED: E2EDEC_MIG94 el up no deja la funcion ni los cuatro procedimientos.', 1;
PRINT 'E2EDEC_MIG94_UP1_OK';
GO
:r $(MIGDIR)/94_e2e_decisiones_negocio_down.sql
GO
IF OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NOT NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_evaluar_alertas_inasistencia_grupo')) LIKE N'%ufn_revision_cancelacion_reabrible%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_kpis_decano')) LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_comparativa_programas_facultad')) LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_materias_estudiante')) LIKE N'%esMatriculaActiva%'
    THROW 59992, 'TEST FAILED: E2EDEC_MIG94 el down no restauro los procedimientos ni elimino la funcion.', 1;
PRINT 'E2EDEC_MIG94_DOWN_OK';
GO
:r $(MIGDIR)/94_e2e_decisiones_negocio_up.sql
GO
:r $(MIGDIR)/94_e2e_decisiones_negocio_up.sql
GO
IF OBJECT_ID(N'dbo.ufn_revision_cancelacion_reabrible') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_evaluar_alertas_inasistencia_grupo')) NOT LIKE N'%ufn_revision_cancelacion_reabrible%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_kpis_decano')) NOT LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_comparativa_programas_facultad')) NOT LIKE N'%estudiantesCanceladosInasistencia%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_materias_estudiante')) NOT LIKE N'%esMatriculaActiva%'
    THROW 59993, 'TEST FAILED: E2EDEC_MIG94 el segundo up no deja la funcion ni los cuatro procedimientos.', 1;
PRINT 'E2EDEC_MIG94_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59994, 'TEST FAILED: E2EDEC_MIG94 transaccion abierta.', 1;
PRINT 'E2EDEC_MIG94_ROLLBACK_OK';
GO
