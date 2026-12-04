-- TD-093: migracion 96 up -> down -> up (indices unicos de personas y roles, usp_resolver_persona_alta_interno y DEC_021/COO_004/COO_005).
-- Lo ejecuta test/test_td093_migracion_96.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (con la 96).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   TD093_MIG96_UP1_OK / TD093_MIG96_DOWN_OK / TD093_MIG96_UP2_OK / TD093_MIG96_ROLLBACK_OK
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF OBJECT_ID(N'dbo.usp_resolver_persona_alta_interno', N'P') IS NULL
    THROW 59690, 'TEST FAILED: TD093_MIG96 la base inicial no tiene la 96 (desplegar schema/ de la rama primero).', 1;
GO
:r $(MIGDIR)/96_td093_unicidad_altas_up.sql
GO
IF OBJECT_ID(N'dbo.usp_resolver_persona_alta_interno', N'P') IS NULL
   OR (SELECT COUNT(*) FROM sys.indexes WHERE is_unique = 1 AND name IN ('UX_Usuario_correo', 'UX_Usuario_tipo_numero', 'UX_Docente_usuario', 'UX_Decano_usuario',
        'UX_Coordinador_usuario', 'UX_Estudiante_usuario', 'UX_Administrador_usuario')) <> 7
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_coordinador_interno')) NOT LIKE N'%COO_005%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) NOT LIKE N'%DEC[_]021%'
   OR (SELECT COUNT(*) FROM sys.sql_modules WHERE object_id IN (OBJECT_ID(N'dbo.usp_crear_decano'), OBJECT_ID(N'dbo.usp_crear_decano_con_facultad'),
        OBJECT_ID(N'dbo.usp_crear_coordinador'), OBJECT_ID(N'dbo.usp_crear_coordinador_con_programa')) AND definition LIKE N'%usp_resolver_persona_alta_interno%') <> 4
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('DEC_021', 'COO_004', 'COO_005')) <> 3
    THROW 59691, 'TEST FAILED: TD093_MIG96 el up no deja indices, SP y mensajes.', 1;
PRINT 'TD093_MIG96_UP1_OK';
GO
:r $(MIGDIR)/96_td093_unicidad_altas_down.sql
GO
IF OBJECT_ID(N'dbo.usp_resolver_persona_alta_interno', N'P') IS NOT NULL
   OR EXISTS (SELECT 1 FROM sys.indexes WHERE name IN ('UX_Usuario_correo', 'UX_Usuario_tipo_numero', 'UX_Docente_usuario', 'UX_Decano_usuario',
        'UX_Coordinador_usuario', 'UX_Estudiante_usuario', 'UX_Administrador_usuario'))
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_coordinador_interno')) LIKE N'%COO_005%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) LIKE N'%DEC_021%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_decano_interno')) NOT LIKE N'%DEC_020%'
   OR EXISTS (SELECT 1 FROM sys.sql_modules WHERE object_id IN (OBJECT_ID(N'dbo.usp_crear_decano'), OBJECT_ID(N'dbo.usp_crear_decano_con_facultad'),
        OBJECT_ID(N'dbo.usp_crear_coordinador'), OBJECT_ID(N'dbo.usp_crear_coordinador_con_programa')) AND definition LIKE N'%usp_resolver_persona_alta_interno%')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo IN ('DEC_021', 'COO_004', 'COO_005'))
    THROW 59692, 'TEST FAILED: TD093_MIG96 el down no restauro el estado de la 95.', 1;
PRINT 'TD093_MIG96_DOWN_OK';
GO
:r $(MIGDIR)/96_td093_unicidad_altas_up.sql
GO
IF OBJECT_ID(N'dbo.usp_resolver_persona_alta_interno', N'P') IS NULL
   OR (SELECT COUNT(*) FROM sys.indexes WHERE is_unique = 1 AND name IN ('UX_Usuario_correo', 'UX_Usuario_tipo_numero', 'UX_Docente_usuario', 'UX_Decano_usuario',
        'UX_Coordinador_usuario', 'UX_Estudiante_usuario', 'UX_Administrador_usuario')) <> 7
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_coordinador_interno')) NOT LIKE N'%COO_005%'
    THROW 59693, 'TEST FAILED: TD093_MIG96 el segundo up no deja indices y SP.', 1;
PRINT 'TD093_MIG96_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0 THROW 59694, 'TEST FAILED: TD093_MIG96 transaccion abierta.', 1;
PRINT 'TD093_MIG96_ROLLBACK_OK';
GO
