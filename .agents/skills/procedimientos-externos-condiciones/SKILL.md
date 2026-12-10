---
name: procedimientos-externos-condiciones
description: >-
  Estándar canónico corporativo y reglas estructurales obligatorias para todos los procedimientos almacenados públicos u orquestadores (sin sufijo _interno) en gestionasistenciadb.
---

# Documentación Técnica de Arquitectura: Procedimientos Almacenados Públicos / Orquestadores (Sin Sufijo _interno)

## Generalidades del Estándar Canónico para Procedimientos Públicos

Esta documentación especifica la arquitectura, reglas de negocio, contrato de firma, estructura del resultset unificado y flujo de control para **todos los Procedimientos Almacenados Públicos u Orquestadores** (aquellos sin el sufijo `_interno`) en la base de datos `gestionasistenciadb`.

### Reglas Estructurales Obligatorias (Modelo Canónico)
1. **Inmutabilidad de Nombres Preexistentes**: Queda **estrictamente prohibido renombrar o alterar el nombre de los procedimientos almacenados, vistas, funciones o tablas preexistentes** en la base de datos. Todos los objetos ya creados deben conservar su nombre original sin modificaciones.
2. **Respeto Estricto al Modelo Jerárquico RBAC**: Toda validación de perfil ejecutor en procedimientos almacenados públicos u orquestadores debe respetar las fronteras del **`modelo-jerarquico-rbac`** (ej. `Administrador` gestiona únicamente Decanos/Facultades/Periodos; `Coordinador` vincula docentes a su programa mediante `usp_vincular_docente_programa` excluyendo al Administrador; `Docente` aprueba/registra estudiantes en sus grupos).
3. **Firma de Cabecera Sin Parámetros OUTPUT**:
   - Los procedimientos públicos/orquestadores NO llevan parámetros de salida (`OUTPUT`) en su firma de cabecera.
   - Todo parámetro de entrada de tipo `UNIQUEIDENTIFIER` (UUID) inicia obligatoriamente con el prefijo `id` (`@idTipoIdIdentificacion`, `@idGrupo`, `@idCorrelacion`, `@idEstudianteGrupo`, `@idGrupoSesion`, `@idEstadoAsistencia`, `@idEstudiante`, `@idSesion`).
2. **Zona de Declaración e Inicialización (`AS` ... `BEGIN`)**:
   - Declaraciones con `DECLARE` ubicadas **exclusivamente en la cabecera: después del `AS` y antes del primer `BEGIN`**.
   - Inicialización de GUIDs por defecto utilizando `dbo.ufn_obtener_parametro_guid(@variable, 'GENERAL', 'GUID_DEFECTO_CORRELACION')`.
   - Limpieza de texto únicamente mediante `TRIM(@variable)`.
   - **PROHIBIDO EL USO DE `ISNULL`, `COALESCE` E `IIF`**, en todo caso y también en agregaciones (decisión del equipo 2026-12-10, tema 10B). Una agregación que puede venir vacía se resuelve con `IF` o con una condición explícita `IS NULL`. El código existente que aún los usa se está migrando en un paquete aparte.
   - Variables locales de respuesta inicializadas internamente:
     ```sql
     DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
     DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
     DECLARE @estadoResultado BIT = 1;
     ```
3. **Flujo Lógico Estandarizado de Gestión de Entidades y Consulta por Vistas**:
   - **Obligatoriedad de Consulta a Través de Vistas Base (`uv_*`)**: Toda lectura o validación de existencia de información dentro del procedimiento público u orquestador debe realizarse obligatoriamente por medio de las **vistas base (`uv_*`)** (ej. `uv_docente`, `uv_estudiante_grupo`, `uv_sesion`), estando prohibido realizar `SELECT` directo a tablas físicas del MER.
   - Consultar si existe en la vista correspondiente (`uv_...`).
   - Si existe: validar estado activo y actualizar datos pertinentes.
   - Si no existe: invocar al procedimiento interno de sincronización/creación (`*_interno`).
4. **Estructura de Bloques y Documentación Paso a Paso**:
   - Inicio del cuerpo con `BEGIN SET NOCOUNT ON; BEGIN TRY ... END TRY BEGIN CATCH ... END CATCH`.
   - Comentarios estructurados por pasos (`-- PASO 1: ...`, `-- PASO 2: ...`).
   - Todo `IF` lleva explícitamente `BEGIN` y `END`.
5. **Consumo Centralizado del Catálogo de Mensajes**:
   - Invocación a `dbo.usp_obtener_mensaje_catalogo` concatenando `' Correlacion: ' + CAST(@idCorrelacionDefecto AS NVARCHAR(50))` al mensaje técnico.
   - Manejo de excepciones en bloque `CATCH` invocando `'SYS_001'` y capturando la traza mediante `dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto)`.
6. **Bloque Final Obligatorio de Retorno (Resultset Unificado)** (tupla `idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado`; los rechazos de negocio también pueden salir como `THROW 51000` con `DBCODE=<código>` en el mensaje técnico):
   ```sql
   SELECT
       idCorrelacion           = @idCorrelacionDefecto,
       mensajeUsuarioResultado = @mensajeUsuarioResultado,
       mensajeTecnicoResultado = @mensajeTecnicoResultado,
       estadoResultado         = @estadoResultado;
   ```

---

## Excepciones documentadas y patrones vigentes (REC4, 2026-10-29)

Las reglas anteriores siguen siendo la norma. Estas excepciones están **acotadas** y existen porque el código vigente las necesita por corrección o seguridad (auditoría BD 2026-10-28).

1. **SP de lectura (patrón READ_QUERY_RESULTSET).** Un SP público que solo consulta puede:
   - validar ejecutor, correlación y ámbito;
   - ante un error, hacer `THROW` con el código de catálogo (`VAL_001`, `KPI_001`, `GEN_001`, `SEC_00x`);
   - devolver las filas de la consulta en lugar del resultset de 4 columnas.

   Debe documentarse `READ_QUERY_RESULTSET` en su cabecera y agregarse a las listas de exclusión de `test/test_contract_closure.sql`. Los SP que **escriben** mantienen el resultset de 4 columnas y el TRY/CATCH con `SYS_001`.
2. **Lecturas con bloqueo.**
   - Dentro de una transacción, las lecturas que necesitan `UPDLOCK`/`HOLDLOCK` (cupo, correlativos, unicidad concurrente) pueden ir **a la tabla**, porque las vistas no garantizan el bloqueo sobre la fila física.
   - El resto de las lecturas sigue la regla de vistas `uv_*`.
3. **`ISNULL`/`COALESCE`/`IIF`.**
   - Prohibidos **en todo caso** (decisión del equipo 2026-12-10, tema 10B): ni para limpiar o completar parámetros, ni en agregaciones (`SUM`/`COUNT`/`AVG` sobre un conjunto que puede venir vacío) ni en cálculos derivados de ellas.
   - Se resuelve con `IF` o con condiciones explícitas con `IS NULL`.
   - El código existente que aún los usa (incluidas las agregaciones que antes se permitían) se está migrando en un paquete aparte; el código nuevo no debe usarlos.
4. **Transacciones: `XACT_ABORT`.**
   - **SP que abre su propia transacción con un patrón simple:** `SET XACT_ABORT ON` es obligatorio, y en el CATCH va `IF XACT_STATE() <> 0 ROLLBACK`. Ejemplos: `usp_ejecutar_cierre_masivo_periodo` y `usp_generar_sesiones_grupo`.
   - **SP con transacción propia o savepoint:** si `@@TRANCOUNT = 0` hace `BEGIN TRAN` y marca `@transaccionPropia = 1`; si no, `SAVE TRANSACTION`, y revisa `XACT_STATE()` en todos los caminos. **También lleva `SET XACT_ABORT ON`** (auditoría BD M-6; ver `docs/arquitectura/excepciones-skills-bd.md` E5). Ejemplos: `usp_sincronizar_usuario` y `usp_registrar_asistencias_sesion`.
   - **Únicas excepciones sin `XACT_ABORT ON`** (su contrato exige preservar la transacción del llamador o sus validaciones salen como `THROW 51000`): `usp_crear_decano`, `usp_crear_coordinador`, `usp_registrar_o_actualizar_plan_estudio` y la fachada de `usp_reservar_notificaciones_salientes` (su interno sí lo activa). Ninguna otra.
   - **ROLLBACK del CATCH, plantilla oficial (decisión 11A, AGENTS.md §1.3):** transacción propia, `IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;`. Savepoint, `IF @@TRANCOUNT > 0 AND @transaccionPropia = 1 ROLLBACK TRANSACTION;`; con transacción del llamador no revierte la ajena (error 266/3915): devuelve `SYS_001` y el llamador decide (E10).
5. **Catálogos y nombres internos.**
   - Los estados y tipos se resuelven contra tablas de catálogo (`Estado*`, `Catalogo*`, `CategoriaJustificacion`, etc.), nunca con códigos fijos en T-SQL.
   - Los procedimientos internos se llaman `usp_<nombre>_interno` (la familia `usp_internal_*` ya no existe).
   - La aplicación ejecuta con el rol `rol_asistencias_runtime`: `GRANT EXECUTE` por procedimiento público (nunca sobre el esquema) y `GRANT SELECT` por vista; la única tabla accesible es `dbo.AuditoriaEvento` (`SELECT, INSERT`). Un SP nuevo expuesto a la API se agrega a la lista de grants de `schema/security/`.
6. **Paginación.**
   - Los SP de consulta paginada llevan el sufijo `_paginado` y reciben `@numeroPagina` y `@tamanoPagina`; los valores por defecto los define cada SP y el máximo es `PAGINACION/TAMANO_MAXIMO` (100); fuera de rango responden `PAG_001`.
   - Devuelven las filas con `totalRegistros` (`COUNT(*) OVER()`); el backend lo mapea a `totalElementos` de `ApiPageResponse`.
7. **Validación compartida.** Cuando la validación se repite entre SP, se extrae a un `usp_validar_*_interno` (ver `modelo-jerarquico-rbac` §4).
8. **Estilo (DECLARE en la cabecera y `-- PASO n`).**
   - Son **obligatorios en el código nuevo**.
   - El código anterior **no se reescribe solo por estilo**: se ajusta cuando el SP se modifica por otra razón.
   - Mover un `DECLARE` con valor inicial cambia el momento en que se evalúa, así que debe partirse en `DECLARE` y `SET`.
