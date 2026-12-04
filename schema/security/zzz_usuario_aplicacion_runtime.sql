USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- TD-099 (cierre pre-pruebas, 2026-12-04): usuario de base de datos del backend con minimo privilegio.
-- El login de servidor [app_asistencias_user] y su clave los crea Infra por ambiente (init-env genera APP_DB_PASSWORD y
-- components/sqlserver/init/01-hardening-least-privilege.sql crea o sincroniza el login). Este script no maneja claves:
-- si el login existe, crea el usuario de la base y lo deja SOLO en rol_asistencias_runtime (EXEC de los SP publicos y
-- SELECT de las vistas uv_*), retirandolo del rol amplio anterior db_app_executor (GRANT EXECUTE/SELECT sobre todo).
-- Sin el login (CI, contenedores desechables) no hace nada. Se ejecuta al final de schema/security (prefijo zzz_), cuando
-- rol_asistencias_runtime ya tiene todos sus permisos.
IF SUSER_ID(N'app_asistencias_user') IS NOT NULL
BEGIN
    IF DATABASE_PRINCIPAL_ID(N'app_asistencias_user') IS NULL
        CREATE USER [app_asistencias_user] FOR LOGIN [app_asistencias_user] WITH DEFAULT_SCHEMA = [dbo];

    IF IS_ROLEMEMBER(N'rol_asistencias_runtime', N'app_asistencias_user') = 0
        ALTER ROLE [rol_asistencias_runtime] ADD MEMBER [app_asistencias_user];

    IF DATABASE_PRINCIPAL_ID(N'db_app_executor') IS NOT NULL AND IS_ROLEMEMBER(N'db_app_executor', N'app_asistencias_user') = 1
        ALTER ROLE [db_app_executor] DROP MEMBER [app_asistencias_user];

    IF IS_ROLEMEMBER(N'db_owner', N'app_asistencias_user') = 1
        ALTER ROLE [db_owner] DROP MEMBER [app_asistencias_user];

    PRINT 'TD-099: [app_asistencias_user] queda solo en rol_asistencias_runtime.';
END
ELSE
BEGIN
    PRINT 'TD-099: sin login [app_asistencias_user] en este servidor; no se crea el usuario de aplicacion.';
END
GO
