-- E2E H-47: migracion 91 up -> down -> up (plazo del reclamo: limite inclusivo al final del dia N, unico calculo en la funcion en linea).
-- Lo ejecuta test/test_e2e_h47_migracion_91.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 91).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EH47_MIG91_UP1_OK / E2EH47_MIG91_DOWN_OK / E2EH47_MIG91_UP2_OK / E2EH47_MIG91_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_plazo_justificacion_interno')) NOT LIKE N'%IF @ahora > @fechaLimiteUtc%'
    THROW 59975, 'TEST FAILED: E2EH47_MIG91 la base inicial no tiene la 91 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_plazo_justificacion_interno')) NOT LIKE N'%IF @ahora > @fechaLimiteUtc%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.ufn_calcular_fecha_limite_justificacion')) NOT LIKE N'%ufn_calcular_fecha_limite_justificacion_conjunto%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.ufn_calcular_fecha_limite_justificacion_conjunto')) NOT LIKE N'%DATEADD(NANOSECOND, -100%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.uv_sesion_estudiante_reclamo')) NOT LIKE N'%SYSUTCDATETIME() <= lim.fechaLimiteUtc%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.uv_asistencia_toma_estudiante')) NOT LIKE N'%SYSUTCDATETIME() <= lim.fechaLimiteUtc%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_sesiones_materia_estudiante')) NOT LIKE N'%SYSUTCDATETIME() <= lim.fechaLimiteUtc%'
    THROW 59976, 'TEST FAILED: E2EH47_MIG91 el up no deja el limite inclusivo en la funcion, las vistas y los SP.', 1;
IF dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T14:00:00') IS NULL
   OR dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T14:00:00') <> (SELECT fechaLimiteUtc FROM dbo.ufn_calcular_fecha_limite_justificacion_conjunto('2027-02-01T14:00:00'))
   OR DATEPART(NANOSECOND, dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T14:00:00')) <> 999999900
    THROW 59977, 'TEST FAILED: E2EH47_MIG91 el limite tras el up no es el ultimo instante del dia N.', 1;
PRINT 'E2EH47_MIG91_UP1_OK';
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_plazo_justificacion_interno')) LIKE N'%IF @ahora > @fechaLimiteUtc%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.ufn_calcular_fecha_limite_justificacion_conjunto')) LIKE N'%DATEADD(NANOSECOND, -100%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.uv_sesion_estudiante_reclamo')) LIKE N'%SYSUTCDATETIME() <= lim.fechaLimiteUtc%'
    THROW 59978, 'TEST FAILED: E2EH47_MIG91 el down no restauro el limite exclusivo.', 1;
IF DATEPART(NANOSECOND, dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T14:00:00')) <> 0
   OR DATEPART(NANOSECOND, (SELECT fechaLimiteUtc FROM dbo.ufn_calcular_fecha_limite_justificacion_conjunto('2027-02-01T14:00:00'))) <> 0
    THROW 59979, 'TEST FAILED: E2EH47_MIG91 el limite tras el down no es la medianoche exclusiva.', 1;
PRINT 'E2EH47_MIG91_DOWN_OK';
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_up.sql
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_plazo_justificacion_interno')) NOT LIKE N'%IF @ahora > @fechaLimiteUtc%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.ufn_calcular_fecha_limite_justificacion_conjunto')) NOT LIKE N'%DATEADD(NANOSECOND, -100%'
   OR DATEPART(NANOSECOND, dbo.ufn_calcular_fecha_limite_justificacion('2027-02-01T14:00:00')) <> 999999900
    THROW 59980, 'TEST FAILED: E2EH47_MIG91 el segundo up no deja el limite inclusivo.', 1;
PRINT 'E2EH47_MIG91_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59981, 'TEST FAILED: E2EH47_MIG91 transaccion abierta.', 1;
PRINT 'E2EH47_MIG91_ROLLBACK_OK';
GO
