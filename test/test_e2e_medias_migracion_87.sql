-- E2E Medias (H-31 y H-30): migracion 87 up -> down -> up (INP del plan con rango y correoConfirmado en el directorio de estudiantes).
-- Lo ejecuta test/test_e2e_medias_migracion_87.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 87).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EM_MIG87_UP1_OK      el up sobre una BD ya desplegada deja parametros, PLA_007 y los dos SP nuevos (idempotente)
--   E2EM_MIG87_DOWN_OK     el down retira parametros y PLA_007 y devuelve los dos SP anteriores
--   E2EM_MIG87_UP2_OK      el up (dos veces) vuelve a dejar todo
--   E2EM_MIG87_ROLLBACK_OK la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF NOT EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'PLAN_ESTUDIO' AND clave = 'INP_ANIO_MINIMO')
    THROW 59980, 'TEST FAILED: E2EM_MIG87 la base inicial no tiene la 87 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/87_e2e_medias_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'PLAN_ESTUDIO' AND clave IN ('INP_ANIO_MINIMO', 'INP_ANIOS_FUTURO', 'INP_PERIODO_MAXIMO')) <> 3
   OR NOT EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'PLA_007')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%PLA_007%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_buscar_estudiantes_institucion_paginado')) NOT LIKE N'%correoConfirmado      = CAST(u.correoConfirmado AS BIT)%'
    THROW 59981, 'TEST FAILED: E2EM_MIG87 el up no deja parametros, PLA_007 y los SP nuevos.', 1;
PRINT 'E2EM_MIG87_UP1_OK';
GO
:r $(MIGDIR)/87_e2e_medias_down.sql
GO
IF EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'PLAN_ESTUDIO' AND clave LIKE 'INP[_]%')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'PLA_007')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'PLA_007')
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) LIKE N'%PLA_007%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_buscar_estudiantes_institucion_paginado')) LIKE N'%correoConfirmado      = CAST(u.correoConfirmado AS BIT)%'
    THROW 59982, 'TEST FAILED: E2EM_MIG87 el down no restauro los SP ni retiro parametros y mensaje.', 1;
PRINT 'E2EM_MIG87_DOWN_OK';
GO
:r $(MIGDIR)/87_e2e_medias_up.sql
GO
:r $(MIGDIR)/87_e2e_medias_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'PLAN_ESTUDIO' AND clave IN ('INP_ANIO_MINIMO', 'INP_ANIOS_FUTURO', 'INP_PERIODO_MAXIMO')) <> 3
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'PLA_007') <> 1
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_registrar_o_actualizar_plan_estudio')) NOT LIKE N'%PLA_007%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_buscar_estudiantes_institucion_paginado')) NOT LIKE N'%correoConfirmado      = CAST(u.correoConfirmado AS BIT)%'
    THROW 59983, 'TEST FAILED: E2EM_MIG87 el segundo up no deja todo en su sitio.', 1;
PRINT 'E2EM_MIG87_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59984, 'TEST FAILED: E2EM_MIG87 transaccion abierta.', 1;
PRINT 'E2EM_MIG87_ROLLBACK_OK';
GO
