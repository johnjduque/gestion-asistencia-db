-- Migracion 82 up -> down -> up (E2E paquete C). Lo ejecuta test/test_e2e_c_migracion_82.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya
-- desplegada desde schema/ (seeds 35 y 82). Todo ocurre dentro de UNA transaccion que se revierte.
--   E2E_C_MIG82_SEMILLA_OK     la semilla deja TOLERANCIA_SEGUNDOS = 10 (valor y valorDefecto), PIN_MAX_FALLOS = 5, PIN_VENTANA_MINUTOS = 15 y MQR_010
--   E2E_C_MIG82_ACTUALIZA_OK   el up cambia 60 -> 10 (valor y defecto) y deja intacto un valor administrado distinto de 60
--   E2E_C_MIG82_DOWN_OK        el down devuelve 10 -> 60, retira los 2 parametros y el mensaje, y no toca un valor administrado
--   E2E_C_MIG82_UP2_OK         el up (dos veces) restituye los parametros y el mensaje sin duplicar filas
--   E2E_C_MIG82_ROLLBACK_OK    la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRANSACTION;
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'10' AND valorDefecto = N'10') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave = 'PIN_MAX_FALLOS' AND valor = N'5' AND tipoDato = 'INT') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave = 'PIN_VENTANA_MINUTOS' AND valor = N'15' AND tipoDato = 'INT') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'MQR_010' AND contenido LIKE N'%{}%') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'MQR_010') <> 1
    THROW 59820, 'TEST FAILED: E2E_C_MIG82 la semilla no deja TOLERANCIA_SEGUNDOS = 10, PIN_MAX_FALLOS = 5, PIN_VENTANA_MINUTOS = 15 y MQR_010 (desplegar schema/ de la rama primero).', 1;
PRINT 'E2E_C_MIG82_SEMILLA_OK';
GO
-- Base existente: la tolerancia sigue en 60 y los parametros nuevos no existen
UPDATE dbo.CatalogoParametro SET valor = N'60', valorDefecto = N'60' WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS';
-- (antes de la 82 tampoco existian sus filas de edicion, que siembra el seed 83)
DELETE e FROM dbo.CatalogoParametroEdicion e INNER JOIN dbo.CatalogoParametro p ON p.id = e.parametro
WHERE p.grupo = 'MATRICULA_QR' AND p.clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS');
DELETE FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS');
DELETE FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'MQR_010';
DELETE FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'MQR_010';
GO
:r $(MIGDIR)/82_e2e_c_matricula_qr_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'10' AND valorDefecto = N'10') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS')) <> 2
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'MQR_010') <> 1
    THROW 59821, 'TEST FAILED: E2E_C_MIG82 el up no cambio 60 -> 10 ni creo los parametros y el mensaje.', 1;
-- Un valor administrado distinto de 60 no se pisa (el administrador lo dejo en 25 y el defecto sembrado en 60)
UPDATE dbo.CatalogoParametro SET valor = N'25', valorDefecto = N'60' WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS';
GO
:r $(MIGDIR)/82_e2e_c_matricula_qr_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'25' AND valorDefecto = N'10') <> 1
    THROW 59822, 'TEST FAILED: E2E_C_MIG82 el up piso un valor administrado distinto de 60.', 1;
PRINT 'E2E_C_MIG82_ACTUALIZA_OK';
GO
:r $(MIGDIR)/82_e2e_c_matricula_qr_down.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'25' AND valorDefecto = N'60') <> 1
   OR EXISTS (SELECT 1 FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS'))
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'MQR_010')
   OR EXISTS (SELECT 1 FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'MQR_010')
    THROW 59823, 'TEST FAILED: E2E_C_MIG82 el down no retiro parametros y mensaje o toco un valor administrado.', 1;
PRINT 'E2E_C_MIG82_DOWN_OK';
GO
:r $(MIGDIR)/82_e2e_c_matricula_qr_up.sql
GO
:r $(MIGDIR)/82_e2e_c_matricula_qr_up.sql
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'MATRICULA_QR' AND clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS')) <> 2
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeUsuario WHERE codigo = 'MQR_010') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoMensajeTecnico WHERE codigo = 'MQR_010') <> 1
   OR (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'25') <> 1
    THROW 59824, 'TEST FAILED: E2E_C_MIG82 el up repetido no es idempotente o duplico filas.', 1;
PRINT 'E2E_C_MIG82_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF (SELECT COUNT(*) FROM dbo.CatalogoParametro WHERE grupo = 'ASISTENCIA_QR' AND clave = 'TOLERANCIA_SEGUNDOS' AND valor = N'10') <> 1
    THROW 59825, 'TEST FAILED: E2E_C_MIG82 la transaccion no se revirtio.', 1;
PRINT 'E2E_C_MIG82_ROLLBACK_OK';
GO
