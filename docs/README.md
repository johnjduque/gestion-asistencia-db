# 📚 Índice General de Documentación - gestionasistenciadb

Bienvenido a la documentación oficial del sistema de base de datos `gestionasistenciadb`. La documentación está organizada en 5 categorías principales para facilitar la navegación y el mantenimiento.

---

## 🏛️ 1. Arquitectura y Especificaciones de Backend (`docs/arquitectura/`)

Documentos principales que definen las reglas de negocio, firmas de endpoints, patrones de transacciones y el plan general de desarrollo:

- 📄 [**`Plan_de_Trabajo_Historias_de_Usuario.md`**](arquitectura/Plan_de_Trabajo_Historias_de_Usuario.md): Matriz de Historias de Usuario del repositorio de BD (el catálogo vigente es `AsistenciasUCO-Infra/docs/user-stories/HU-CATALOG.md`).
- 📄 [**`DOCUMENTACION_PROCEDIMIENTOS_INTERNOS.md`**](arquitectura/DOCUMENTACION_PROCEDIMIENTOS_INTERNOS.md): Especificación de procedimientos internos (`*_interno`).
- 📄 [**`DOCUMENTACION_PROCEDIMIENTOS_PUBLICOS.md`**](arquitectura/DOCUMENTACION_PROCEDIMIENTOS_PUBLICOS.md): Especificación de procedimientos públicos sin sufijo `_interno`.
- 📄 [**`excepciones-skills-bd.md`**](arquitectura/excepciones-skills-bd.md): Únicos casos en que el código no cumple una skill de BD (leer antes de modificar la BD).
- 📄 [**`especificacion_sp_endpoints.md`**](arquitectura/especificacion_sp_endpoints.md): Mapeo directo entre procedimientos almacenados y endpoints consumidos por la API.
- 📄 [**`transaccion-procedimiento.md`**](arquitectura/transaccion-procedimiento.md): Especificación técnica canónica de transacciones T-SQL en base de datos.

---

## 📐 2. Modelos de Diseño y Dominio (`docs/modelos/`)

Modelos gráficos y conceptuales del sistema en sintaxis Mermaid y especificaciones de clases:

- 📄 [**`ModeloEntidadRelacion.md`**](modelos/ModeloEntidadRelacion.md): Diagrama Entidad-Relación (MER) físico y lógico.
- 📄 [**`DiagramaDeClases.md`**](modelos/DiagramaDeClases.md): Diagrama de clases y entidades orientadas a objetos.
- 📄 [**`DiagramaDeDominio.md`**](modelos/DiagramaDeDominio.md): Modelo conceptual de dominios académicos y de asistencia.

---

## 📋 3. Catálogos Maestros y Configuración (`docs/catalogos/`)

Catálogos estandarizados consumidos por los procedimientos almacenados y lógica de aplicación:

- 📄 [**`catalogo-mensajes.md`**](catalogos/catalogo-mensajes.md): Mensajes del sistema (códigos de validación, error y éxito).
- 📄 [**`catalogo-parametros.md`**](catalogos/catalogo-parametros.md): Parámetros globales y constantes del sistema.
- 📄 [**`prioridades-desarrollo.md`**](catalogos/prioridades-desarrollo.md): Matriz de priorización de desarrollo por entregables.

---

## 📊 4. Reportes de Auditoría e Históricos (`docs/reportes/`)

Informes de auditoría y análisis arquitectónicos realizados sobre la base de datos:

- 🌐 [**`reporte_analisis_arquitectura_rbac.html`**](reportes/reporte_analisis_arquitectura_rbac.html): Reporte técnico de la arquitectura de Vistas Autorizadas (`uv_auth_*`) y RBAC.
- 🔒 [**`arquitectura/DB_SESSION_CONTEXT_Y_VISTAS_AUTORIZADAS.md`**](arquitectura/DB_SESSION_CONTEXT_Y_VISTAS_AUTORIZADAS.md): Politica fail-closed de `uv_auth_*`, ciclo de vida de `SESSION_CONTEXT` y clasificacion de extensiones `develop` (DB-GP-001C).
- 📄 [**`reporte_auditoria_roles_permisos_jerarquia_develop.md`**](reportes/reporte_auditoria_roles_permisos_jerarquia_develop.md): Auditoría de roles y custodia jerárquica.
- 📄 [**`reporte_comparativo_transacciones_especificacion.md`**](reportes/reporte_comparativo_transacciones_especificacion.md): Análisis comparativo de cobertura transaccional.
- 📄 [**`reporte_historias_de_usuario_cobertura_develop.md`**](reportes/reporte_historias_de_usuario_cobertura_develop.md): Reporte de cobertura de HUs en la base de datos.
- 📄 [**`PR_Eliminar.md`**](reportes/PR_Eliminar.md): Listado analítico de procedimientos complejos objeto de depuración.

---

## 🗄️ 5. Datos y Muestreo de Entidades (`docs/datos/`)

- 📄 [**`ListadoObjetosDominio.md`**](datos/ListadoObjetosDominio.md): Inventario de objetos y datos de muestreo.


---

## 🧭 6. Runbooks, contratos y archivo

- 📄 [**`runbooks/ACTUALIZAR_BD_LOCAL_EXISTENTE.md`**](runbooks/ACTUALIZAR_BD_LOCAL_EXISTENTE.md): cómo llevar una BD con datos hasta `develop` (`migrar.ps1`: `Estado` → `Detectar` → `Baseline -SoloDetectadas` → `Aplicar`; las migraciones van antes de `deploy_schema.ps1`).
- 📄 [**`runbooks/DESPLIEGUE_SIN_DATOS_DEMOSTRACION.md`**](runbooks/DESPLIEGUE_SIN_DATOS_DEMOSTRACION.md): despliegue sin datos de demostración.
- 📄 [**`contracts/`**](contracts/): contratos congelados con su `.sha256` (no se editan).
- 🗃️ [**`archive/`**](archive/): documentos históricos (`backend_specification.md`, `DOCUMENTACION_PROCEDIMIENTOS_ORQUESTADORES.md`, `6_Entregable.md`, `prompt_transacciones_reactivas_y_documentacion.md`), cada uno con el aviso de qué lo reemplaza.

## 🧪 Cómo probar y desplegar

- BD nueva: `deploy_schema.ps1`. Pruebas: `test_summary.ps1`, que debe terminar en `DB GATE PASS`.
- Contenedor oficial del laboratorio: `AsistenciasUCO-Infra\infra.ps1 stack up <escenario>` (volumen `asis-datos-mssql`; guía `AsistenciasUCO-Infra/docs/runbooks/PRUEBAS_LOCALES.md`). `run_local_env.ps1 -Clean` ejecuta `docker compose down -v`: no usarlo contra el laboratorio.
- Datos de prueba: 73 usuarios con `infra.ps1 datos-prueba cargar -Yes` (ver `scripts/datos-prueba/README.md` y `USUARIOS.md`).
