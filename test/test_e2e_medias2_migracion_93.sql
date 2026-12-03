-- E2E Medias 2: migracion 93 up -> down -> up (alertas de perdida del estudiante y nombre "Retirado" de la matricula retirada).
-- Lo ejecuta test/test_e2e_medias2_migracion_93.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 93).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   E2EM2_MIG93_UP1_OK / E2EM2_MIG93_DOWN_OK / E2EM2_MIG93_UP2_OK / E2EM2_MIG93_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_alertas_estudiante')) NOT LIKE N'%tp.codigoMensajeUsuario%'
    THROW 59985, 'TEST FAILED: E2EM2_MIG93 la base inicial no tiene la 93 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_alertas_estudiante')) NOT LIKE N'%tp.codigoMensajeUsuario%'
   OR NOT EXISTS (SELECT 1 FROM dbo.EstadoEstudianteGrupo WHERE codigo = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50)) AND nombre = N'Retirado')
    THROW 59986, 'TEST FAILED: E2EM2_MIG93 el up no deja el mensaje de perdida ni el nombre Retirado.', 1;
PRINT 'E2EM2_MIG93_UP1_OK';
GO
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_alertas_estudiante')) LIKE N'%tp.codigoMensajeUsuario%'
   OR NOT EXISTS (SELECT 1 FROM dbo.EstadoEstudianteGrupo WHERE codigo = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50)) AND nombre = N'Inactivo')
    THROW 59987, 'TEST FAILED: E2EM2_MIG93 el down no restauro el SP ni el nombre Inactivo.', 1;
PRINT 'E2EM2_MIG93_DOWN_OK';
GO
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_up.sql
GO
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_alertas_estudiante')) NOT LIKE N'%tp.codigoMensajeUsuario%'
   OR NOT EXISTS (SELECT 1 FROM dbo.EstadoEstudianteGrupo WHERE codigo = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_RETIRADA') AS NVARCHAR(50)) AND nombre = N'Retirado')
    THROW 59988, 'TEST FAILED: E2EM2_MIG93 el segundo up no deja el mensaje de perdida ni el nombre Retirado.', 1;
PRINT 'E2EM2_MIG93_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59989, 'TEST FAILED: E2EM2_MIG93 transaccion abierta.', 1;
PRINT 'E2EM2_MIG93_ROLLBACK_OK';
GO
