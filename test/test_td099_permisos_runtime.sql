USE [gestionasistenciadb];
GO
SET NOCOUNT ON;
GO

-- ============================================================================
-- TD-099: permisos del rol del backend (rol_asistencias_runtime) sobre AuditoriaEvento, la unica tabla que escribe por JPA.
--   TD099_01  SELECT, INSERT y DELETE (purga programada) concedidos; UPDATE no concedido
--   TD099_02  si existe app_asistencias_user, pertenece solo a rol_asistencias_runtime (ni db_owner ni db_app_executor)
-- Solo lectura de metadatos.
-- ============================================================================
PRINT 'TEST START: test_td099_permisos_runtime';

DECLARE @rol INT = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime');
DECLARE @tabla INT = OBJECT_ID(N'dbo.AuditoriaEvento');
DECLARE @concedidos NVARCHAR(200) = (
    SELECT STRING_AGG(p.permission_name, ',') WITHIN GROUP (ORDER BY p.permission_name)
    FROM sys.database_permissions p
    WHERE p.grantee_principal_id = @rol AND p.major_id = @tabla AND p.class = 1 AND p.state IN ('G', 'W'));

IF @rol IS NULL OR @concedidos IS NULL OR @concedidos <> N'DELETE,INSERT,SELECT'
    THROW 59710, 'TEST FAILED TD099_01: rol_asistencias_runtime debe tener exactamente SELECT, INSERT y DELETE sobre AuditoriaEvento.', 1;
PRINT 'TEST_PASS:TD099_01_AUDITORIA_SELECT_INSERT_DELETE';

IF DATABASE_PRINCIPAL_ID(N'app_asistencias_user') IS NOT NULL
   AND (IS_ROLEMEMBER(N'rol_asistencias_runtime', N'app_asistencias_user') <> 1
        OR IS_ROLEMEMBER(N'db_owner', N'app_asistencias_user') = 1
        OR (DATABASE_PRINCIPAL_ID(N'db_app_executor') IS NOT NULL AND IS_ROLEMEMBER(N'db_app_executor', N'app_asistencias_user') = 1))
    THROW 59711, 'TEST FAILED TD099_02: app_asistencias_user debe pertenecer solo a rol_asistencias_runtime.', 1;
PRINT 'TEST_PASS:TD099_02_USUARIO_APLICACION_SOLO_RUNTIME';
GO
