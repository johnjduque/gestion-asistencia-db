-- E2E H-75: migracion 86 up -> down -> up (nombres del catalogo con tilde y resolucion sin tildes en
-- usp_resolver_area_componente_asignatura_interno). Lo ejecuta test/test_e2e_h75_migracion_86.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD
-- ya desplegada desde schema/ (con la 86). Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EH75_MIG86_UP1_OK      el up sobre una BD ya desplegada deja los nombres nuevos y el SP con COLLATE (idempotente)
--   E2EH75_MIG86_DOWN_OK     el down devuelve los nombres viejos y el SP anterior (sin COLLATE)
--   E2EH75_MIG86_UP2_OK      el up (dos veces) vuelve a dejar todo
--   E2EH75_MIG86_ROLLBACK_OK la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF NOT EXISTS (SELECT 1 FROM dbo.Componente WHERE codigo = N'ESP' AND nombre COLLATE Latin1_General_BIN2 = N'Específicas')
    THROW 59990, 'TEST FAILED: E2EH75_MIG86 la base inicial no tiene la 86 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/86_e2e_h75_catalogo_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.Componente WHERE nombre COLLATE Latin1_General_BIN2 IN (N'Básicas', N'Específicas', N'Institucionales', N'Electivas')) <> 4
   OR NOT EXISTS (SELECT 1 FROM dbo.Area WHERE codigo = N'ISW' AND nombre COLLATE Latin1_General_BIN2 = N'Ingeniería de Software')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_resolver_area_componente_asignatura_interno')) NOT LIKE N'%Latin1_General_CI_AI%'
    THROW 59991, 'TEST FAILED: E2EH75_MIG86 el up no deja los nombres nuevos y el SP con COLLATE.', 1;
PRINT 'E2EH75_MIG86_UP1_OK';
GO
:r $(MIGDIR)/86_e2e_h75_catalogo_down.sql
GO
IF (SELECT COUNT(*) FROM dbo.Componente WHERE nombre COLLATE Latin1_General_BIN2 IN (N'basicas', N'especificas', N'institucionales', N'electivas')) <> 4
   OR NOT EXISTS (SELECT 1 FROM dbo.Area WHERE codigo = N'ISW' AND nombre COLLATE Latin1_General_BIN2 = N'Ingenieria de Software')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_resolver_area_componente_asignatura_interno')) LIKE N'%Latin1_General_CI_AI%'
    THROW 59992, 'TEST FAILED: E2EH75_MIG86 el down no restauro los nombres ni el SP anteriores.', 1;
PRINT 'E2EH75_MIG86_DOWN_OK';
GO
:r $(MIGDIR)/86_e2e_h75_catalogo_up.sql
GO
:r $(MIGDIR)/86_e2e_h75_catalogo_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.Componente WHERE nombre COLLATE Latin1_General_BIN2 IN (N'Básicas', N'Específicas', N'Institucionales', N'Electivas')) <> 4
   OR NOT EXISTS (SELECT 1 FROM dbo.Area WHERE codigo = N'ISW' AND nombre COLLATE Latin1_General_BIN2 = N'Ingeniería de Software')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_resolver_area_componente_asignatura_interno')) NOT LIKE N'%Latin1_General_CI_AI%'
    THROW 59993, 'TEST FAILED: E2EH75_MIG86 el segundo up no deja los nombres nuevos y el SP con COLLATE.', 1;
PRINT 'E2EH75_MIG86_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59994, 'TEST FAILED: E2EH75_MIG86 transaccion abierta.', 1;
PRINT 'E2EH75_MIG86_ROLLBACK_OK';
GO
