USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-099 (cierre pre-pruebas, 2026-12-04): la purga programada de auditoria del backend (PurgaAuditoriaScheduler,
-- AuditEventJpaRepository: "delete from AuditEventEntity where occurredAt < :limite") borra por JPA las filas vencidas de
-- AuditoriaEvento, la unica tabla que el backend escribe directamente (TD-010, opcion A). Con el backend conectado como
-- app_asistencias_user (solo rol_asistencias_runtime) faltaba ese permiso y la purga fallaba con el error 229.
-- Se concede solo DELETE; UPDATE sigue sin concederse (un evento de auditoria no se modifica).
GRANT DELETE ON [dbo].[AuditoriaEvento] TO [rol_asistencias_runtime];
GO
