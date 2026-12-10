-- E2E P1: migracion 112 up -> down -> up (desborde de pagina, FAC_003/FAC_004/PROG_009, rango de anios del periodo, periodo cerrado inmutable).
-- Lo ejecuta test/test_e2e_p1_migracion_112.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 112).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   P1_MIG112_UP1_OK / P1_MIG112_DOWN_OK / P1_MIG112_UP2_OK / P1_MIG112_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) NOT LIKE N'%FAC[_]003%'
    THROW 59695, 'TEST FAILED: P1_MIG112 la base inicial no tiene la 112 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/112_p1_e2e_integridad_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) NOT LIKE N'%FAC[_]003%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_coordinador_interno')) NOT LIKE N'%PROG[_]009%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cambiar_estado_facultad_interno')) NOT LIKE N'%FAC[_]004%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_periodo_academico')) NOT LIKE N'%PER[_]013%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_eliminar_periodo_academico')) NOT LIKE N'%PER[_]008%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_consulta_paginada_sin_contexto_interno')) NOT LIKE N'%2147483647%'
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('PER_013', 'FAC_003', 'FAC_004', 'PROG_009')) <> 4
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave IN ('ANIO_MINIMO', 'ANIO_MAXIMO')) <> 2
    THROW 59696, 'TEST FAILED: P1_MIG112 el up no deja los SP y los mensajes.', 1;
PRINT 'P1_MIG112_UP1_OK';
GO
:r $(MIGDIR)/112_p1_e2e_integridad_down.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) LIKE N'%FAC[_]003%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_coordinador_interno')) LIKE N'%PROG[_]009%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_cambiar_estado_facultad_interno')) LIKE N'%FAC[_]004%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_periodo_academico')) LIKE N'%PER[_]013%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_validar_consulta_paginada_sin_contexto_interno')) LIKE N'%2147483647%'
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('PER_013', 'FAC_003', 'FAC_004', 'PROG_009'))
   OR EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'PERIODO' AND clave IN ('ANIO_MINIMO', 'ANIO_MAXIMO'))
    THROW 59697, 'TEST FAILED: P1_MIG112 el down no restauro el estado de la 111.', 1;
PRINT 'P1_MIG112_DOWN_OK';
GO
:r $(MIGDIR)/112_p1_e2e_integridad_up.sql
GO
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) NOT LIKE N'%FAC[_]003%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_periodo_academico')) NOT LIKE N'%PER[_]013%'
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('PER_013', 'FAC_003', 'FAC_004', 'PROG_009')) <> 4
    THROW 59698, 'TEST FAILED: P1_MIG112 el segundo up no deja los SP y los mensajes.', 1;
PRINT 'P1_MIG112_UP2_OK';
GO
-- Migracion 113 (alternar el estado del plan): up -> down -> up
:r $(MIGDIR)/113_p1_alternar_estado_plan_down.sql
GO
IF OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio', N'P') IS NOT NULL
    THROW 59690, 'TEST FAILED: P1_MIG112 el down 113 no retiro usp_alternar_estado_plan_estudio.', 1;
:r $(MIGDIR)/113_p1_alternar_estado_plan_up.sql
GO
IF OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio', N'P') IS NULL
   OR NOT EXISTS (SELECT 1 FROM sys.database_permissions dp WHERE dp.major_id = OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio')
                  AND dp.permission_name = N'EXECUTE' AND dp.state = N'G' AND USER_NAME(dp.grantee_principal_id) = N'rol_asistencias_runtime')
    THROW 59689, 'TEST FAILED: P1_MIG112 el up 113 no crea el SP ni concede EXECUTE.', 1;
PRINT 'P1_MIG113_UP_DOWN_UP_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59699, 'TEST FAILED: P1_MIG112 transaccion abierta.', 1;
PRINT 'P1_MIG112_ROLLBACK_OK';
GO
