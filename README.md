# Gestión de Asistencias - Base de Datos (gestionasistenciadb) 🗄️

![DB Quality Gate CI/CD](https://github.com/johnjduque/gestion-asistencia-db/actions/workflows/ci.yml/badge.svg?branch=develop)

Este repositorio contiene el diseño lógico, la estructura y los objetos programables de la base de datos para el **Sistema de Gestión de Asistencias**. El entorno de desarrollo está completamente dockerizado para garantizar que todos los miembros del equipo trabajen sobre la misma versión del motor de bases de datos de forma idéntica.

---

## LOCAL DEVELOPMENT BASELINE

```text
Container: sql_server_asistencias
Database: gestionasistenciadb
State: ALIGNED_WITH_FROZEN_BASELINE
Temporary validation container: REMOVED
DBCODE: ENABLED
Golden Path: FROZEN
Backend integration target: sql_server_asistencias / gestionasistenciadb
```

La base local oficial de desarrollo es `gestionasistenciadb`, en el contenedor que levanta `infra.ps1 stack` (volumen `asis-datos-mssql`). Debe desplegarse desde el codigo SQL versionado actual del repositorio, no copiando archivos fisicos de otra instancia.

## FREEZE STATUS (DB-GP-001C)

```text
DB Golden Path: FROZEN (docs/contracts/DB_BASELINE_CONTRACT.md, sin cambios)
develop extensions: FROZEN as of final commit (docs/contracts/DB_DEVELOP_FREEZE_ADDENDUM.md)
uv_auth_*: FAIL_CLOSED (sin SESSION_CONTEXT => 0 filas)
Manifest: docs/contracts/DB_DEVELOP_FREEZE_MANIFEST.sha256 (verificado por test_summary.ps1)
```

El backend solo puede depender del contrato aprobado (`DB_BASELINE_CONTRACT.md`) salvo que un nuevo work item de alineacion adopte una extension. Todo cambio de esquema posterior al freeze requiere un nuevo work item / decision de contrato. Ver `docs/arquitectura/DB_SESSION_CONTEXT_Y_VISTAS_AUTORIZADAS.md`.

Secretos: copie `.env.template` a `.env` (ignorado por Git) y reemplace `CHANGE_ME`. Nunca versione una contrasena; el gate `NO_HARDCODED_DB_PASSWORD` escanea scripts, workflows y plantillas `.env*`.

---

## 🛠️ Stack Tecnológico
* **Motor:** SQL Server 2022+ (Compatibilidad Nivel 160)
* **Entorno Local:** Docker & Docker Desktop
* **IDE Recomendado:** VS Code / Antigravity IDE con extensión *SQL Server (mssql)* o Azure Data Studio / SSMS 21.
* **Control de Versiones:** Git + GitHub / Azure DevOps

---

## 📁 Arquitectura Universal del Esquema (`/schema`)

El proyecto utiliza un **enfoque modular por objetos**. En lugar de crear archivos de parches sueltos (`fix-*.sql`), cada objeto de la base de datos se mantiene en un archivo `.sql` individual bajo la carpeta `schema/`:

```text
/schema
├── /tables/              <-- Un archivo por cada Tabla (ej. Usuario.sql, Grupo.sql)
├── /functions/           <-- Un archivo por cada Función UFN (ej. ufn_validar_correo.sql)
├── /views/               <-- Un archivo por cada Vista (ej. uv_usuario.sql)
└── /stored-procedures/   <-- Un archivo por cada Procedimiento Almacenado (ej. usp_sincronizar_usuario_interno.sql)
```

### 💡 Flujo de Modificación
1. Edita directamente el archivo del objeto que necesites modificar (por ejemplo `schema/stored-procedures/usp_sincronizar_usuario_interno.sql`).
2. Ejecuta el script universal `.\deploy_schema.ps1` para compilar los cambios en tu entorno local.

---

## ⚙️ Guía de Despliegue y Pruebas Locales (Paso a Paso)

### 1. Prerrequisitos
* [Docker Desktop](https://www.docker.com/products/docker-desktop/) ejecutándose.

### 2. Levantar SQL Server (contenedor oficial)

El orquestador oficial es `infra.ps1 stack` (desde la raíz del workspace) y el volumen oficial de datos es `asis-datos-mssql`. Guía completa: `AsistenciasUCO-Infra/docs/runbooks/PRUEBAS_LOCALES.md`.

```powershell
.\AsistenciasUCO-Infra\infra.ps1 stack up basico     # BD + Seguridad + Backend y Frontend
.\AsistenciasUCO-Infra\infra.ps1 stack status
.\AsistenciasUCO-Infra\infra.ps1 stack down
```

Base `gestionasistenciadb`, puerto `1433`. No cree otro SQL Server por su cuenta: el `docker-compose.dev.yml` y `run_local_env.ps1` de este repositorio (contenedor `sql_server_asistencias`, volumen `sql_server_asistencias_data`) son del flujo anterior.

> **Advertencia:** `run_local_env.ps1 -Clean` ejecuta `docker compose down -v` (borra volúmenes). No lo corra contra el contenedor del laboratorio. Tampoco `docker volume prune` ni `--force-recreate`.

### 3. Datos de prueba

`.\AsistenciasUCO-Infra\infra.ps1 datos-prueba cargar -Yes` recrea la base desde cero con 73 usuarios de prueba (directorio en `scripts/datos-prueba/USUARIOS.md`; procedimiento manual en `scripts/datos-prueba/README.md`). Es destructivo: solo en el laboratorio.

---

## 🚀 Comandos de Despliegue y Pruebas

### 🔹 Cómo desplegar

**Base nueva (vacía):** `deploy_schema.ps1` compila todas las tablas, funciones, vistas y procedimientos.

```powershell
.\deploy_schema.ps1 -ContainerName "sql_server_asistencias"
```

**Base con datos (existente):** las migraciones se aplican **antes** de `deploy_schema.ps1`, con `scripts/migrar.ps1` y en este orden:

```powershell
.\scripts\migrar.ps1 -Modo Estado                      # solo lectura
.\scripts\migrar.ps1 -Modo Detectar                    # qué migraciones ya están en la base
.\scripts\migrar.ps1 -Modo Baseline -SoloDetectadas    # registra solo las detectadas
.\scripts\migrar.ps1 -Modo Aplicar                     # aplica las pendientes
.\deploy_schema.ps1 -ContainerName "sql_server_asistencias"
```

Nunca use `-Modo Aplicar` con la tabla `dbo.MigracionAplicada` vacía: re-ejecutaría las migraciones viejas. Detalle y ensayo en `docs/runbooks/ACTUALIZAR_BD_LOCAL_EXISTENTE.md`.

### 🔹 Ejecutar el Quality Gate (`test_summary.ps1`)
Es el gate de BD: corre `test_suite.sql` (que incluye las pruebas de `test/`) y verifica paridad y escaneo de secretos; debe terminar en `DB GATE PASS` con código 0. La CI lo ejecuta después de `deploy_schema.ps1` sobre una base nueva: para reproducirla, despliegue primero desde cero. Correr solo `test_suite.sql` sobre un respaldo no basta.

```powershell
.\test_summary.ps1 -ContainerName "sql_server_asistencias"
```

### Pruebas que escriben o reinicializan la base

`test_summary.ps1` valida que el destino sea `gestionasistenciadb` (Developer Edition) e **inserta filas de prueba** (por ejemplo, una sesion `QA Concurrent Upsert` para la prueba de concurrencia). Ejecutarlo sobre la instancia oficial solo con autorizacion del equipo DB.

No ejecutar `DROP DATABASE`, recreaciones de esquema ni pruebas destructivas sobre la base oficial `gestionasistenciadb`.

Las pruebas destructivas requieren un entorno desechable explicitamente autorizado, con controles que impidan afectar `sql_server_asistencias` y su volumen.

---

## SQL Server local - Docker Compose (flujo anterior)

El camino vigente es `infra.ps1 stack` (ver la sección 2). `docker-compose.dev.yml` queda para quien necesite un contenedor aislado de este repositorio:

- Contenedor `sql_server_asistencias`, base `gestionasistenciadb`, puerto local `1433`.
- Volumen externo `sql_server_asistencias_data` (distinto del volumen oficial `asis-datos-mssql` del laboratorio).
- Variable de credencial: `SQL_CONTAINER_PASSWORD`, definida solo en `.env` local, ignorado por Git.

Un `docker compose up` convencional puede intentar recrear un contenedor existente. Para iniciar uno ya creado use `docker start sql_server_asistencias`; antes de administrarlo desde Compose, simule con `docker compose --dry-run` y use `--no-recreate`.

No ejecute `docker compose down -v`, `docker volume prune` ni `docker compose up --force-recreate` sobre una instancia con datos que quiera conservar (`run_local_env.ps1 -Clean` hace `down -v`).

Mantenga respaldos verificados fuera del volumen Docker. No versione archivos `.env`, credenciales ni respaldos `.bak`.
