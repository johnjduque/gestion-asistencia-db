# CLAUDE.md

Guía operativa del repositorio de base de datos para Claude Code y asistentes de IA.

> **Fuente de verdad:** Este archivo es un índice operativo. La gobernanza normativa, principios obligatorios y precedencia están estipulados en [AGENTS.md](AGENTS.md). **Si algo aquí discrepa con AGENTS.md o con el contrato de baseline, gana AGENTS.md.**

---

## ⚡ Comandos Clave (PowerShell)

### Entorno Docker Automatizado (Recomendado)
```powershell
# Levantar SQL Server, esperar estado healthy, desplegar esquema y correr pruebas
.\run_local_env.ps1 -All

# Solo iniciar contenedor y esperar healthcheck
.\run_local_env.ps1 -Up

# Desplegar esquema sobre el contenedor activo
.\run_local_env.ps1 -Deploy

# Correr suite de pruebas sobre el contenedor activo
.\run_local_env.ps1 -Test

# Detener el contenedor
.\run_local_env.ps1 -Down

# CUIDADO: -Clean ejecuta `docker compose down -v` (borra volúmenes). No correrlo contra el laboratorio oficial.
.\run_local_env.ps1 -Clean
```

> **Contenedor oficial:** el laboratorio se levanta con `AsistenciasUCO-Infra\infra.ps1 stack up <escenario>` (volumen `asis-datos-mssql`; guía `AsistenciasUCO-Infra/docs/runbooks/PRUEBAS_LOCALES.md`). `run_local_env.ps1` y `docker-compose.dev.yml` son del flujo anterior y usan otro volumen (`sql_server_asistencias_data`).
>
> **Desplegar:** BD nueva, `deploy_schema.ps1`. BD con datos, `scripts/migrar.ps1 -Modo Estado` → `Detectar` → `Baseline -SoloDetectadas` → `Aplicar` (las migraciones van antes de `deploy_schema`; ver `docs/runbooks/ACTUALIZAR_BD_LOCAL_EXISTENTE.md`).

### Ejecución Manual de Scripts
```powershell
# 1. Despliegue directo del esquema en contenedor SQL Server
.\deploy_schema.ps1

# Despliegue con parámetros explícitos
.\deploy_schema.ps1 -ContainerName "sqlserver" -Password "TuPasswordSeguro123!"

# 2. Ejecución directa y resumen de la suite de pruebas unitarias
.\test_summary.ps1

# Ejecutar pruebas apuntando a un contenedor específico
.\test_summary.ps1 -ContainerName "sqlserver" -Password "TuPasswordSeguro123!"

# 3. Congelamiento y verificación de hashes de manifiestos
.\scripts\freeze-manifest.ps1

# 4. Regenerar o verificar el catálogo de mensajes desde schema/seed (docs/catalogos/catalogo-mensajes.md)
.\scripts\generar-catalogo-mensajes.ps1
.\scripts\generar-catalogo-mensajes.ps1 -Check

# 5. Tarea de migración (registro en dbo.MigracionAplicada; ver docs/work-items/VAL-oleada3-bd-pendientes/PLAN.md)
.\scripts\migrar.ps1                                   # estado (solo lectura)
.\scripts\migrar.ps1 -Modo Baseline -HastaVersion 40   # registrar sin ejecutar en una base que ya las tiene
.\scripts\migrar.ps1 -Modo Aplicar                     # aplicar solo las pendientes
.\scripts\migrar.ps1 -Modo Detectar                    # solo lectura: que migraciones ya estan en la base (scripts/migrar-marcadores.json)
.\scripts\migrar.ps1 -Modo Baseline -SoloDetectadas    # base vieja sin registro: registra solo las detectadas (ver docs/runbooks/ACTUALIZAR_BD_LOCAL_EXISTENTE.md)
```

Una migración nueva debe agregar sus marcadores en `scripts/migrar-marcadores.json` (lo exige `test/test_val_migrar_detectar.ps1`).

---

## 🧭 Enrutamiento Rápido de Documentación

Antes de sugerir o modificar código SQL, consulta los documentos de referencia:

| Si vas a trabajar en... | Lee primero: |
| :--- | :--- |
| **Procedimientos Almacenados** | [docs/arquitectura/transaccion-procedimiento.md](docs/arquitectura/transaccion-procedimiento.md)<br>[docs/arquitectura/DOCUMENTACION_PROCEDIMIENTOS_INTERNOS.md](docs/arquitectura/DOCUMENTACION_PROCEDIMIENTOS_INTERNOS.md)<br>[docs/arquitectura/DOCUMENTACION_PROCEDIMIENTOS_PUBLICOS.md](docs/arquitectura/DOCUMENTACION_PROCEDIMIENTOS_PUBLICOS.md) |
| **Contrato Maestro / Baseline** | [docs/contracts/DB_BASELINE_CONTRACT.md](docs/contracts/DB_BASELINE_CONTRACT.md) |
| **Catálogo de Errores y Mensajes** | [docs/catalogos/catalogo-mensajes.md](docs/catalogos/catalogo-mensajes.md) |
| **Parámetros Globales** | [docs/catalogos/catalogo-parametros.md](docs/catalogos/catalogo-parametros.md) |
| **Mapeo con Endpoints de API** | [docs/arquitectura/especificacion_sp_endpoints.md](docs/arquitectura/especificacion_sp_endpoints.md) |
| **Diagrama de Entidad-Relación** | [docs/modelos/ModeloEntidadRelacion.md](docs/modelos/ModeloEntidadRelacion.md) |
| **Excepciones a las skills de BD** | [docs/arquitectura/excepciones-skills-bd.md](docs/arquitectura/excepciones-skills-bd.md) |

> **Antes de modificar la BD, lea las skills de `.agents/skills/` que aplican y `excepciones-skills-bd.md`** (regla 28A de AGENTS.md).

---

## 🛠️ Convenciones de Desarrollo T-SQL

- **Separación Interno / Público:**
  - `usp_<nombre>_interno`: Atómico, realiza la mutación en la tabla, recibe parámetros validados.
  - `usp_<nombre>`: Orquestador o fachada pública, valida permisos, inicia transacción y captura excepciones.
- **Transacciones Seguras:**
  - `SET XACT_ABORT ON;` siempre, también con savepoint. Excepciones reales: `usp_crear_decano`, `usp_crear_coordinador`, `usp_registrar_o_actualizar_plan_estudio` y la fachada de `usp_reservar_notificaciones_salientes` (E5).
  - ROLLBACK del CATCH, plantilla oficial de AGENTS.md §1.3 con dos variantes: transacción propia (`IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;`) o savepoint con `@transaccionPropia` (`IF @@TRANCOUNT > 0 AND @transaccionPropia = 1 ROLLBACK TRANSACTION;`).
  - Salida: `idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado`; los rechazos de negocio también pueden salir como `THROW 51000` con `DBCODE=<código>`.
- **Mensajes:**
  - Usar siempre códigos y textos canónicos de [docs/catalogos/catalogo-mensajes.md](docs/catalogos/catalogo-mensajes.md).
- **Pruebas:**
  - Todo cambio debe reflejarse en `test_suite.sql` o suites en `test/` y verificar exit code 0 (`DB GATE PASS`) con `.\test_summary.ps1`; `test_suite.sql` solo no basta.