# Documentación Técnica de Arquitectura: Procedimientos Almacenados Internos (*_interno)

## Generalidades del Estándar Canónico Corporativo

Esta documentación especifica la arquitectura, reglas de negocio, contrato de firma, parámetros de catálogo consumidos y flujo de control para **todos los Procedimientos Almacenados con sufijo `_interno`** en la base de datos `gestionasistenciadb`.

### Reglas Estructurales Obligatorias
1. **Nombres de Variables UUID**: Toda variable, parámetro o columna `UNIQUEIDENTIFIER` inicia obligatoriamente con el prefijo `id` (ej. `@idTipoIdIdentificacion`, `@idCorrelacion`, `@idDocente`, `@idGrupo`, `@idEstudiante`, `@idPrograma`, `@idSesion`, `@idPerfil`).
2. **Parámetros de Salida Unificados**: Todo procedimiento expone exactamente:
   - `@mensajeUsuarioResultado NVARCHAR(4000) OUTPUT`
   - `@mensajeTecnicoResultado NVARCHAR(4000) OUTPUT`
   - `@estadoResultado BIT OUTPUT`
3. **Zona de Declaración e Inicialización (`AS` ... `BEGIN`)**:
   - `DECLARE` únicamente ubicado entre el `AS` y el primer `BEGIN`.
   - Inicialización de GUIDs mediante `dbo.ufn_obtener_parametro_guid(@variable, 'MODULO/GENERAL', 'NOMBRE_PARAMETRO')`.
   - Limpieza de cadenas mediante `TRIM(@variable)`.
   - **Prohibido el uso de `ISNULL`, `COALESCE` e `IIF`**, en todo caso y también en agregaciones (decisión 2026-12-10, tema 10B; el código existente se está migrando).
4. **Respuesta Inicial**: Limpieza e inicialización desde catálogo con `dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA')` y `@estadoResultado = 1`.
5. **Catálogo de Mensajes Centralizado**: Respuestas gestionadas a través de `dbo.usp_obtener_mensaje_catalogo` concatenando `' Correlacion: ' + CAST(@idCorrelacionDefecto AS NVARCHAR(50))` en el mensaje técnico.
6. **Manejo Centralizado de Excepciones**: En el bloque `CATCH`, se invoca `dbo.usp_obtener_mensaje_catalogo` con `'SYS_001'` y se registra la traza mediante `dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto)`.

---

## Catálogo de Procedimientos Internos (25 SPs)

---

### 1. `dbo.usp_sincronizar_usuario_interno`
- **Propósito**: Registra un nuevo usuario en la tabla `dbo.Usuario` tras aplicar validaciones biográficas, unicidad y políticas de complejidad de clave.
- **Parámetros de Entrada**:
  - `@idTipoIdIdentificacion UNIQUEIDENTIFIER`: Identificador del tipo de documento.
  - `@numeroIdentificacion NVARCHAR(20)`: Número de identificación (texto, TD-006: 4 a 20 caracteres A-Z y 0-9, sin espacios; se guarda en mayúsculas).
  - `@primerApellido NVARCHAR(255)` / `@segundoApellido NVARCHAR(255)`
  - `@primerNombre NVARCHAR(255)` / `@segundoNombre NVARCHAR(255)`
  - `@correo NVARCHAR(255)`
  - `@password NVARCHAR(500)`: Hash de la contraseña.
  - `@idCorrelacion UNIQUEIDENTIFIER`: ID de trazabilidad.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `VAL_003`, `VAL_004`, `VAL_005`, `VAL_007`, `GEN_004`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de `@idCorrelacionDefecto`.
  2. PASO 2: Invocación a `usp_validar_tipo_identificacion_exista_por_id_interno` y `usp_validar_unicidad_usuario_interno`.
  3. PASO 3: Validación de formato con UFNs (`ufn_validar_numero`, `ufn_validar_texto`, `ufn_validar_correo`).
  4. PASO 4: Inserción final en `dbo.Usuario`.

---

### 2. `dbo.usp_registrar_docente_en_grupo_interno`

> **ELIMINADO (2026-10-29):** este objeto se borró de `schema/` por no tener uso (migración `migrations/08_eliminar_codigo_sin_uso_up.sql`, work item `docs/work-items/BD-eliminar-codigo-sin-uso/`). El texto siguiente es histórico.
- **Propósito**: Vincula o actualiza el docente asignado a un grupo académico.
- **Parámetros de Entrada**:
  - `@idDocente UNIQUEIDENTIFIER`
  - `@idGrupo UNIQUEIDENTIFIER`
  - `@idCorrelacion UNIQUEIDENTIFIER`
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_005`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de `@idCorrelacionDefecto`.
  2. PASO 2: Invocación a `usp_validar_docente_exista_por_id_interno`, `usp_validar_grupo_exista_para_docente_interno`, `usp_validar_cruce_horario_docente_interno`.
  3. PASO 3: `UPDATE dbo.Grupo SET docente = @idDocenteDefecto WHERE id = @idGrupoDefecto`.

---

### 3. `dbo.usp_registrar_estudiante_en_grupo_interno`
- **Propósito**: Inscribe a un estudiante en un grupo de clase específico con estado activo (`'A'`).
- **Parámetros de Entrada**:
  - `@idEstudiante UNIQUEIDENTIFIER`
  - `@idGrupo UNIQUEIDENTIFIER`
  - `@idCorrelacion UNIQUEIDENTIFIER`
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_001`, `GEN_004`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de correlación.
  2. PASO 2: Obtención del ID del Estado Activo `'A'` desde `uv_estado_estudiante_grupo`.
  3. PASO 3: Ejecución secuencial de validaciones (`usp_validar_estudiante_exista_por_id_interno`, `usp_validar_grupo_exista_por_id_interno`, `usp_validar_cruce_horario_estudiante_interno`, `usp_validar_registro_estudiante_en_grupo_interno`).
  4. PASO 4: Inserción en `dbo.EstudianteGrupo`.

---

### 4. `dbo.usp_registrar_estudiante_en_programa_interno`
- **Propósito**: Vincula un estudiante a un programa académico verificando pertenencia institucional.
- **Parámetros de Entrada**:
  - `@idEstudiante UNIQUEIDENTIFIER`
  - `@idPrograma UNIQUEIDENTIFIER`
  - `@idCorrelacion UNIQUEIDENTIFIER`
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_002`, `INST_001`, `EST_003`, `GEN_004`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de correlación.
  2. PASO 2: Verificación de coincidencia institucional cruzada (Estudiante vs Programa vs Facultad).
  3. PASO 3: Validación de inscripción previa en `dbo.EstudiantePrograma` e inserción en caso de no existir.

---

### 5. `dbo.usp_sincronizar_asistencia_estudiante_interno`
- **Propósito**: Registra o actualiza la asistencia/asistencia tardía/falta/justificación de un estudiante en una sesión.
- **Parámetros de Entrada**:
  - `@idEstudiante UNIQUEIDENTIFIER`
  - `@idSesion UNIQUEIDENTIFIER`
  - `@codigoEstado NVARCHAR(5)`: código canónico de `dbo.RazonCausa` (`'AN'`, `'SJC'`, `'EX'`). Alias legacy **solo internos**: `'A'` → `AN` y `'F'` → `SJC` (el caller `usp_registrar_asistencia_estudiante_autonomo` se retiró en CULM-001 D.7); el batch público los rechaza antes de llegar aquí.
  - `@idCorrelacion UNIQUEIDENTIFIER`
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `SES_001`, `EST_004`, `RC_001`, `GEN_004`, `SYS_001`.
- **Catálogo cerrado**: un código inexistente en `dbo.RazonCausa` responde `RC_001` (`estadoResultado = 0`); **no** inserta ni actualiza `RazonCausa`. `asistio = 1` solo para `AN`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de correlación.
  2. PASO 2: Asignación por defecto de código de estado (`'A'`).
  3. PASO 3: Verificación de existencia de la sesión y franja horaria.
  4. PASO 4: Verificación de la matrícula del estudiante en el grupo.
  5. PASO 5: Resolución de la razón causa **existente** en `dbo.RazonCausa` (sin creación dinámica; `RC_001` si no existe).
  6. PASO 6: Inserción/actualización de cabecera (`dbo.Asistencia`) y detalle (`dbo.DetalleAsistencia`).

---

### 6. `dbo.usp_sincronizar_docente_interno`
- **Propósito**: Convierte o asocia un usuario existente como Docente (`dbo.Docente`).
- **Parámetros de Entrada**: `@idUsuario UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_006`, `GEN_004`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de correlación.
  2. PASO 2: Validación de existencia del perfil docente (`'DO'`).
  3. PASO 3: Validación de existencia de usuario activo.
  4. PASO 4: Validación de no duplicidad en `dbo.Docente`.
  5. PASO 5: Inserción en `dbo.Docente`.

---

### 7. `dbo.usp_sincronizar_estudiante_interno`
- **Propósito**: Convierte o asocia un usuario existente como Estudiante (`dbo.Estudiante`).
- **Parámetros de Entrada**: `@idUsuario UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_006`, `GEN_004`, `SYS_001`.
- **Flujo de Ejecución**:
  1. PASO 1: Validación de correlación.
  2. PASO 2: Validación de existencia del perfil estudiante (`'ES'`).
  3. PASO 3: Validación de existencia de usuario activo.
  4. PASO 4: Validación de no duplicidad en `dbo.Estudiante`.
  5. PASO 5: Inserción en `dbo.Estudiante`.

---

### 8. `dbo.usp_validar_cruce_horario_docente_interno`
- **Propósito**: Detecta traslapes u homologaciones de horario para un docente entre sus grupos asignados.
- **Parámetros de Entrada**: `@idDocente UNIQUEIDENTIFIER`, `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `HOR_002`, `SYS_001`.
- **Flujo de Ejecución**: Validación previa de existencia del docente (la del grupo la hace el caller; desde 2026-10-29 no exige que el grupo esté en el período vigente), seguida de consulta de traslape horaria en `uv_horario`: mismo día y período académico, franjas que se traslapan (`inicio1 < fin2 AND fin1 > inicio2`; las horas contiguas no son cruce) con otro grupo del que el docente es titular.
- **Mensaje** (2026-10-29): `HOR_002` nombra el grupo en conflicto y la franja (p. ej. "Grupo 1 (Lunes 08:00-10:00)"); el técnico añade el `idGrupo` evaluado.
- **Callers**: `usp_actualizar_grupo` (PASO 3C, cuando cambia el titular). Regla de John (2026-10-29): un docente no puede tener dos grupos a la misma hora. `usp_crear_grupo` no la invoca porque el grupo nace sin horario (`Horario.grupo` es FK a `Grupo`); el SP que en el futuro guarde horarios debe invocarla.

---

### 8.1. `dbo.usp_guardar_horarios_grupo_interno`
- **Propósito**: Núcleo atómico de F1. Reemplaza todas las franjas de `dbo.Horario` del grupo.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@horariosJSON NVARCHAR(MAX)` (arreglo de `{codigoDia, horaInicio, horaFin}` ya validado por el caller), `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `SYS_001`.
- **Flujo de Ejecución**: PASO 1 valida la correlación; PASO 2 hace `DELETE` de las franjas del grupo e `INSERT` de las nuevas (día resuelto por `uv_dia.codigo`). No abre transacción: la controla el caller. Ante un error devuelve `estadoResultado = 0` y el caller deshace lo escrito.
- **Caller**: `usp_guardar_horarios_grupo`, que valida formato (`HOR_004`), traslapes entre franjas (`HOR_003`) y, después de este núcleo, el cruce del docente (`HOR_002`). El runtime no puede ejecutarlo directo (`DENY EXECUTE` en `rol_asistencias_runtime_f1_horario_grupo.sql`).

---

### 8.2. `dbo.usp_precargar_sesiones_grupo_interno`
- **Propósito**: Núcleo atómico de F2. Crea las sesiones futuras que faltan según el horario del grupo y retira las futuras generadas que ya no encajan.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@sesionesCreadas INT`, `@sesionesEliminadas INT`, `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_001` (zona horaria sin configurar), `SES_005` (hora local inexistente), `SYS_001`.
- **Flujo de Ejecución**: PASO 1 valida la correlación; PASO 2 valida la zona horaria institucional; PASO 3 arma las franjas desde hoy (o el inicio del período) hasta el fin del período y las convierte a UTC; PASO 4 elimina las sesiones futuras generadas (`UTC_GENERADOR`) que no encajan, sin asistencia ni clasificación; PASO 5 inserta las que faltan con correlativo protegido (`UPDLOCK, HOLDLOCK`). No abre transacción: la controla el caller.
- **Caller**: `usp_precargar_sesiones_grupo`. El runtime no puede ejecutarlo directo (`DENY EXECUTE` en `rol_asistencias_runtime_f2_precarga_sesiones.sql`).

---

### 8.3. `dbo.usp_validar_gestion_grupo_coordinador_o_titular_interno`
- **Propósito**: Validación compartida de quién puede gestionar el horario y las sesiones de un grupo (skill `procedimientos-externos-condiciones`, REC4 #5). Se extrajo el 2026-11-02 porque el bloque estaba repetido en dos SP y SonarCloud lo marcaba como duplicación.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idUsuarioEjecutor UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@ejecutorEsCoordinador BIT`, `@idDocenteTitular UNIQUEIDENTIFIER`, `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_002`, `SEC_001` (vía `usp_validar_permiso_rbac_usuario_interno`), `VAL_002`, `SEC_002`, `SYS_001`.
- **Flujo de Ejecución**: PASO 1 exige ejecutor con perfil COORDINADOR o DOCENTE; PASO 2 valida que el grupo exista; PASO 3 decide el ámbito: el coordinador debe coordinar el programa de la asignatura del grupo y el docente debe ser su titular.
- **Callers**: `usp_guardar_horarios_grupo` (que además aplica `HOR_005` al docente) y `usp_precargar_sesiones_grupo`.

---

### 8.5. `dbo.usp_resolver_area_componente_asignatura_interno`
- **Propósito**: P5 (2026-11-04). Resuelve el área y el componente de una asignatura por coincidencia exacta (sin distinguir mayúsculas ni espacios extremos) con el código o el nombre de `uv_area` y `uv_componente`. Nunca asigna uno "cualquiera" (antes `usp_crear_asignatura` tomaba `TOP 1` sin orden).
- **Parámetros de Entrada**: `@area NVARCHAR(100)`, `@componente NVARCHAR(100)`, `@obligatorios BIT` (1 en crear; 0 en actualizar, donde un valor vacío conserva el actual), `@idCorrelacion`.
- **Parámetros de Salida**: `@idArea`, `@idComponente` y el triplete estándar.
- **Códigos**: `GEN_001` (área de conocimiento o componente de formación inexistente) y `SYS_001`.
- **Callers**: `usp_crear_asignatura` y `usp_actualizar_asignatura`.

### 8.6. `dbo.usp_guardar_tipo_identificacion_interno`

> **ELIMINADO (2026-11-04):** regla de John: `TipoIdentificacion` es un catálogo de solo consulta. Se borró de `schema/` (migración `migrations/11_hu153_tipos_identificacion_solo_consulta_up.sql`, work item `docs/work-items/HU153-tipos-identificacion-solo-consulta/`). El texto siguiente es histórico.
- **Propósito**: HU153. Núcleo de escritura del catálogo de tipos de documento: inserta (id nulo) o cambia solo el nombre (con id). Transacción propia o savepoint, sin `XACT_ABORT` (REC4 #4).
- **Parámetros de Entrada**: `@idTipoIdentificacion`, `@codigo NVARCHAR(5)`, `@nombre NVARCHAR(50)`, `@idCorrelacion`; **Salida**: triplete estándar.
- **Códigos**: `GEN_004` / `GEN_005` y `SYS_001`.
- **Caller**: `usp_guardar_tipo_identificacion` (valida perfil, formato, existencia y unicidad).

---

### 8.4. `dbo.usp_validar_consulta_paginada_interno`
- **Propósito**: Validación compartida de las consultas paginadas de solo lectura (skill `procedimientos-internos-condiciones`, REC4 #2). Se creó el 2026-11-02 con HU112/HU128/HU143/HU157 para no repetir en cada SP nuevo el bloque de correlación, ejecutor y paginación (SonarCloud falla con más de 3 % de duplicación en código nuevo).
- **Parámetros de Entrada**: `@idUsuarioEjecutor UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`, `@codigoPerfilRequerido NVARCHAR(50)` (lista separada por comas), `@numeroPagina INT`, `@tamanoPagina INT`.
- **Parámetros de Salida**: `@idUsuarioValidado UNIQUEIDENTIFIER` (ejecutor normalizado), `@offset INT` (desplazamiento de la página) y el triplete `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: los de `usp_validar_id_correlacion_esta_presente_interno`, `VAL_001` (ejecutor ausente), `SEC_001` (vía `usp_validar_permiso_rbac_usuario_interno`), `PAG_001` (página < 1, tamaño < 1 o mayor que `PAGINACION.TAMANO_MAXIMO`) y `SYS_001` en el CATCH. El mensaje técnico lleva la correlación.
- **Flujo de Ejecución**: PASO 1 correlación presente; PASO 2 ejecutor obligatorio; PASO 3 perfil exigido; PASO 4 paginación válida; PASO 5 calcula el desplazamiento y fija el `SESSION_CONTEXT` del ejecutor (el caller captura el previo y lo restaura). Ante una falla devuelve `@estadoResultado = 0` y el caller hace `THROW 51000` con el mensaje técnico (lleva `DBCODE=`). Sin transacción ni `XACT_ABORT` (solo lectura). No recibe `GRANT` del runtime.
- **Callers**: `usp_consultar_programas_creditos_facultad_paginado`, `usp_consultar_docentes_facultad_paginado`, `usp_buscar_asignaturas_paginado`, `usp_buscar_estudiantes_institucion_paginado`, `usp_consultar_consolidado_asistencia_grupos_paginado` (HU061) y `usp_consultar_auditoria_eventos_paginado` (HU172).

---

### 8.5. `dbo.usp_validar_consulta_grupo_docente_titular_interno`
- **Propósito**: CIERRE-W3M. Validación compartida de las consultas de solo lectura del docente titular sobre un grupo (matriz de asistencia, resumen de sesiones y resumen por horas), para no repetir el preámbulo en cada SP.
- **Parámetros de Entrada**: `@idUsuarioEjecutor`, `@idCorrelacion`, `@idGrupo`, `@validarPaginacion BIT`, `@numeroPagina INT`, `@tamanoPagina INT` (los dos últimos solo se evalúan con `@validarPaginacion = 1`). **Salida**: triplete estándar.
- **Códigos de Catálogo Consumidos**: los de `usp_validar_id_correlacion_esta_presente_interno`, `GEN_002` (ejecutor ausente), `SEC_001` (perfil DOCENTE), `PAG_001`, `ERR_GRUPO_NO_EXISTE` y `SEC_002` (titularidad).
- **Flujo de Ejecución**: correlación, ejecutor, perfil DOCENTE, paginación (opcional), existencia del grupo y titularidad; el primer fallo gana y el caller hace `THROW 51000` con el mensaje técnico. Sin transacción (solo lectura). No recibe `GRANT` del runtime.
- **Callers**: `usp_consultar_matriz_asistencia_grupo_docente_paginado`, `usp_consultar_resumen_sesiones_grupo_docente` y `usp_consultar_resumen_asistencia_grupo_docente_paginado`.

---

### 9. `dbo.usp_validar_cruce_horario_estudiante_interno`
- **Propósito**: Detecta traslapes de horario para un estudiante en los grupos matriculados.
- **Parámetros de Entrada**: `@idEstudiante UNIQUEIDENTIFIER`, `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `HOR_001`, `SYS_001`.
- **Flujo de Ejecución**: Validaciones previas de existencia e inserción en consulta cruzada de traslape horaria.

---

### 10. `dbo.usp_validar_docente_exista_por_id_interno`
- **Propósito**: Valida que un identificador de docente exista y su usuario asociado se encuentre activo.
- **Parámetros de Entrada**: `@idDocente UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `DOC_001`, `USU_002`, `SYS_001`.

---

### 11. `dbo.usp_validar_estudiante_exista_por_id_interno`
- **Propósito**: Valida que un estudiante exista en la vista `uv_estudiante_identidad` y tenga usuario activo.
- **Parámetros de Entrada**: `@idEstudiante UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `EST_001`, `USU_002`, `SYS_001`.

---

### 12. `dbo.usp_validar_estudiante_grupo_exista_interno`

> **ELIMINADO (2026-10-29):** este objeto se borró de `schema/` por no tener uso (migración `migrations/08_eliminar_codigo_sin_uso_up.sql`, work item `docs/work-items/BD-eliminar-codigo-sin-uso/`). El texto siguiente es histórico.
- **Propósito**: Valida la existencia y estado activo (`'A'`) de un registro de matrícula `EstudianteGrupo`.
- **Parámetros de Entrada**: `@idEstudianteGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `GEN_001`, `USU_002`, `SYS_001`.

---

### 13. `dbo.usp_validar_estudiante_pertenece_a_grupo_de_sesion_interno`
- **Propósito**: Verifica que el estudiante pertenezca de forma activa al grupo asociado a una sesión.
- **Parámetros de Entrada**: `@idEstudiante UNIQUEIDENTIFIER`, `@idSesion UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `SES_001`, `EST_004`, `SYS_001`.

---

### 14. `dbo.usp_validar_fechas_periodo_academico_interno`
- **Propósito**: Comprueba la coherencia y vigencia de las fechas (`fechaInicio < fechaFin`) del periodo académico de un grupo.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_001`, `GEN_002`, `VAL_002`, `SYS_001`.

---

### 15. `dbo.usp_validar_grupo_exista_para_docente_interno`

> **ELIMINADO (2026-10-30):** este interno se borró de `schema/` porque quedó sin callers (migración `migrations/09_eliminar_validar_grupo_docente_up.sql`, work item `docs/work-items/BD-eliminar-validar-grupo-docente/`). Exigía que el grupo estuviera en el período vigente. El texto siguiente es histórico.
- **Propósito**: Valida que un grupo exista en `uv_grupo`, tenga un periodo académico asignado y esté habilitado para docentes.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `GRUP_001`, `GRUP_003`, `SYS_001`.

---

### 16. `dbo.usp_validar_grupo_exista_por_id_interno`
- **Propósito**: Valida existencia, habilitación del periodo académico y cupo máximo de estudiantes disponibles en un grupo.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `GRUP_001`, `GRUP_002`, `GRUP_003`, `SYS_001`.

---

### 17. `dbo.usp_validar_horarios_grupo_interno`
- **Propósito**: Verifica que el grupo especificado posea franjas horarias registradas en la tabla `dbo.Horario`.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GRUP_001`, `SYS_001`.

---

### 18. `dbo.usp_validar_id_correlacion_esta_presente_interno`
- **Propósito**: Validador transversal que verifica la presencia obligatoria de un GUID de correlación en peticiones.
- **Parámetros de Entrada**: `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `CORR_001`, `SYS_001`.

---

### 19. `dbo.usp_validar_id_interno`
- **Propósito**: Comprueba que un identificador `UNIQUEIDENTIFIER` no corresponda al GUID por defecto (`'00000000-0000-0000-0000-000000000000'`).
- **Parámetros de Entrada**: `@id UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `SYS_001`.

---

### 20. `dbo.usp_validar_perfil_existe_por_codigo_interno`
- **Propósito**: Recupera el identificador único del perfil a partir de su código (ej. `'DO'`, `'ES'`, `'AD'`) desde `uv_perfil`.
- **Parámetros de Entrada**: `@codigoPerfil NVARCHAR(10)`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@idPerfilEncontrado UNIQUEIDENTIFIER OUTPUT`, `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_003`, `GEN_001`, `SYS_001`.

---

### 21. `dbo.usp_validar_registro_estudiante_en_grupo_interno`
- **Propósito**: Previene registros duplicados del mismo estudiante en un mismo grupo académico.
- **Parámetros de Entrada**: `@idGrupo UNIQUEIDENTIFIER`, `@idEstudiante UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `EST_002`, `SYS_001`.

---

### 22. `dbo.usp_validar_sesion_exista_por_id_interno`
- **Propósito**: Valida que una sesión de clase exista en la vista `uv_sesion`.
- **Parámetros de Entrada**: `@idSesion UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `SES_001`, `SYS_001`.

---

### 23. `dbo.usp_validar_tipo_identificacion_exista_por_id_interno`
- **Propósito**: Valida la existencia de un tipo de documento en la vista `uv_tipo_identificacion`.
- **Parámetros de Entrada**: `@idTipoId UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `GEN_001`, `SYS_001`.

---

### 24. `dbo.usp_validar_unicidad_usuario_interno`
- **Propósito**: Valida que no exista duplicidad por tipo/número de documento ni por correo electrónico en `uv_usuario`.
- **Parámetros de Entrada**: `@idTipoIdIdentificacion UNIQUEIDENTIFIER`, `@numeroIdentificacion NVARCHAR(20)`, `@correo NVARCHAR(255)`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `ERR_UNICIDAD_DOCUMENTO`, `VAL_006`, `SYS_001`.

---

### 25. `dbo.usp_validar_usuario_existe_por_id_interno`
- **Propósito**: Valida que un usuario exista en `uv_usuario` y se encuentre en estado activo (`estaActivoUsuario = 1`).
- **Parámetros de Entrada**: `@idUsuario UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `VAL_001`, `USU_001`, `USU_002`, `SYS_001`.

---

## Verificación de Integridad y Despliegue

Todos los procedimientos listados en esta documentación han sido compilados y probados en la base de datos `gestionasistenciadb` mediante la ejecución del script `deploy_schema.ps1`.

---

## Addendum HU096-HU098 (2026-10-25)

### `dbo.usp_resolver_institucion_gestor_periodo_interno`
- **Propósito**: resuelve la institución que gestiona períodos para el ejecutor: valida RBAC `ADMINISTRADOR` y toma `dbo.Administrador.institucion` si la institución está activa.
- **Invocado por**: `usp_crear_periodo_academico`, `usp_actualizar_periodo_academico`, `usp_eliminar_periodo_academico`.
- **Códigos de Catálogo Consumidos**: `PER_005` (sin institución activa como administrador).
- Work item: `docs/work-items/HU096-HU097-HU098-periodos-academicos/`.

---

## Addendum REC2 (2026-10-29)

### `dbo.usp_validar_gestion_asignatura_coordinador_interno`
- **Propósito**: validación común para modificar una asignatura existente, en este orden:
  1. ejecutor obligatorio (`GEN_002`);
  2. perfil `COORDINADOR` (`SEC_001`);
  3. existencia de la asignatura (`VAL_002`);
  4. que el ejecutor coordine el programa de la asignatura (`SEC_002`, vía `usp_validar_titularidad_jerarquica_interno` con `PROGRAMA`).
- **Lecturas**: por las vistas `uv_asignatura` y `uv_semestre_plan_estudio`.
- **Parámetros de Entrada**: `@idAsignatura`, `@idUsuarioEjecutor` (puede llegar NULL y entonces responde `GEN_002`), `@idCorrelacion`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Invocado por**: `usp_actualizar_asignatura` y `usp_toggle_estado_asignatura` (este con `@exigirTodosLosProgramas = 1`: `ASI_006` si la asignatura es compartida con un programa que el ejecutor no coordina).
- **Códigos de Catálogo Consumidos**: `GEN_002`, `SEC_001`, `VAL_002`, `SEC_002`, `SYS_001`.
- **Ampliación al decano**: perfil `'COORDINADOR,DECANO'` y titularidad de `FACULTAD`.
- Work item: `docs/work-items/REC2-rbac-asignatura/`.
## Addendum REC5 (2026-10-29): índice de procedimientos internos sin ficha

30 procedimientos `_interno` no tenían ficha en este documento. Propósito tomado del comentario de cabecera del SP; el contrato de salida es el triplete estándar (`@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`), salvo los internos de resolución que lanzan `THROW` (ver work item de su HU).

| SP | Parámetros | Propósito |
|---|---|---|
| `usp_actualizar_datos_usuario_interno` | `@idUsuario, @primerNombre, @segundoNombre, @primerApellido, @segundoApellido, @correo, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | HU121/HU122 (habilitador compartido con IAM-001): actualiza nombres, apellidos y correo de un usuario existente. El tipo y el numero de documento NO se editan aqui (HU159 los corrige con `usp_corregir_documento_usuario_interno`). El correo debe ser unico excluyendo al propio usuario (VAL_006) |
| `usp_corregir_documento_usuario_interno` | `@idUsuario, @idTipoIdIdentificacion, @numeroIdentificacion, @motivo, @idCorrelacion, @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado OUTPUT, @estadoResultado OUTPUT, @documentoCambiado OUTPUT, @soloValidar = 0` | HU159: único punto que corrige el tipo y el número de documento. NULL conserva el actual (sin cambio = no-op). Parámetro `IDENTIDAD.PERMITIR_CORREGIR_DOCUMENTO` distinto de 1 ⇒ `IDE_003`; motivo obligatorio si cambia (`IDE_001`); tipo existente, `VAL_001`, `ERR_UNICIDAD_DOCUMENTO` excluyendo al propio usuario (UPDLOCK/HOLDLOCK). `@soloValidar = 1` valida sin escribir. Sin transacción propia |
| `usp_corregir_identidad_usuario_interno` | `@idUsuario, @idTipoIdIdentificacion, @numeroIdentificacion, @primerNombre, @segundoNombre, @primerApellido, @segundoApellido, @motivo, @accionAuditoria, @tipoRecurso, @idRecurso, @rutaAuditoria, @idUsuarioEjecutor, @idCorrelacion, @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado OUTPUT, @estadoResultado OUTPUT` | HU159: núcleo común de estudiante y decano: valida el documento sin escribir, actualiza nombres (conserva el correo), aplica el documento y registra la auditoría; mensaje `IDE_002`. Sin transacción propia |
| `usp_registrar_auditoria_identidad_interno` | `@idUsuario, @identidadAnterior, @motivo, @accion, @tipoRecurso, @idRecurso, @ruta, @idUsuarioEjecutor, @idCorrelacion` | HU159: inserta en `AuditoriaEvento` la corrección con `metadata` = `{ idUsuario, motivo, anterior, nuevo }` (instantáneas de `ufn_obtener_identidad_usuario_json`). Un error se propaga al CATCH de la fachada |
| `usp_actualizar_facultad_interno` | `@id, @nombre, @idDecano, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_actualizar_facultad_interno] Historias de Usuario: HU110 / HU117 Ambito: operacion atomica de persistencia. Un parametro NULL conserva el valor actual. |
| `usp_actualizar_nombres_usuario_interno` | `@idUsuario, @primerNombre, @segundoNombre, @primerApellido, @segundoApellido` | HU092: actualiza solo los nombres/apellidos de un usuario (los parametros NULL no se tocan). No modifica correo, documento, contrasena ni estado. Las fachadas publicas aportan RBAC, titularidad, validacion y transaccion. |
| `usp_actualizar_programa_academico_interno` | `@idPrograma, @idFacultad, @nombre, @idTipoPrograma, @idCoordinador, @idModalidad, @idJornada, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_actualizar_programa_academico_interno] Historia de Usuario: HU077 Ambito: edicion atomica del programa: valida (con bloqueo del coordinador) y actualiza nombre, tipo, modalidad, jornada y coordinador. La transaccion vive aqui (SET XAC… |
| `usp_actualizar_sesion_interno` | `@idSesion, @nombre, @fechaHoraInicio, @fechaHoraFin, @idCorrelacion, @idUsuarioEjecutor, @procedenciaTemporal, @idCorrelacionResultado, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | UTC-D06-POST-FREEZE: nucleo unico de actualizacion de sesion compartido por * usp_actualizar_sesion    (v1, firma congelada DB-GP-001C) -> @procedenciaTemporal = NULL * usp_actualizar_sesion_v2 (v2, instantes UTC confirmados)   -> @procedenciaTemporal = 'UTC_V… |
| `usp_cambiar_estado_facultad_interno` | `@id, @estaActiva, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_cambiar_estado_facultad_interno] Historia de Usuario: HU111 Ambito: operacion atomica de persistencia del estado de la facultad (sin cascada). |
| `usp_cambiar_estado_programa_academico_interno` | `@idPrograma, @estaActivo, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_cambiar_estado_programa_academico_interno] Historia de Usuario: HU078 Ambito: cambio atomico del estado: rechaza desactivar con grupos habilitados en el periodo vigente (D4) y activar con la facultad inactiva. La transaccion vive aqui… |
| `usp_cambiar_estado_usuario_interno` | `@idUsuario, @estaActivo, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | HU121/HU122 (habilitador compartido con IAM-001): cambia Usuario.estado. Idempotente: si ya tiene el estado destino no modifica nada y responde exito. Sin transaccion propia (corre dentro de la fachada publica). |
| `usp_crear_facultad_interno` | `@id, @nombre, @idInstitucion, @idDecano, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_crear_facultad_interno] Historia de Usuario: HU116 (Alta institucional de nueva facultad) Ámbito: Operación atómica de persistencia para Facultad Estándar: Conforme a procedimientos-internos-condiciones y AGENTS.md |
| `usp_crear_sesion_interno` | `@idGrupo, @nombre, @fechaHoraInicio, @fechaHoraFin, @idCorrelacion, @idUsuarioEjecutor, @procedenciaTemporal, @idCorrelacionResultado, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | UTC-D06-POST-FREEZE: nucleo unico de creacion de sesion compartido por * usp_crear_sesion    (v1, firma congelada DB-GP-001C) -> @procedenciaTemporal = NULL * usp_crear_sesion_v2 (v2, instantes UTC confirmados)   -> @procedenciaTemporal = 'UTC_V2' Las horas y … |
| `usp_insertar_programa_academico_interno` | `@idPrograma, @idFacultad, @nombre, @idTipoPrograma, @idCoordinador, @idModalidad, @idJornada, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_insertar_programa_academico_interno] Historia de Usuario: HU076 Ambito: alta atomica del programa: valida (con bloqueo del coordinador) e inserta con estado activo. La transaccion vive aqui (SET XACT_ABORT ON, transaccion propia o sav… |
| `usp_resolver_facultad_decano_interno` | `@idUsuarioEjecutor, @idCorrelacion, @validarUmbrales, @idFacultad` | Procedimiento: [dbo].[usp_resolver_facultad_decano_interno] HU102/HU103/HU106/HU144: valida correlacion y ejecutor y resuelve la facultad que dirige el decano (ambito). Falla con THROW (DBCODE=...): CORR_001, VAL_001 (ejecutor nulo), KPI_003 (no es decano de u… |
| `usp_resolver_institucion_administrador_interno` | `@idUsuarioEjecutor, @idCorrelacion, @validarUmbrales, @idInstitucion` | Procedimiento: [dbo].[usp_resolver_institucion_administrador_interno] HU133-HU139: valida correlacion y ejecutor y resuelve la institucion del administrador (ambito). Falla con THROW (DBCODE=...): CORR_001, VAL_001 (ejecutor nulo), KPI_004 (no es administrador… |
| `usp_resolver_periodo_kpi_facultad_interno` | `@idFacultad, @idPeriodoSolicitado, @idPeriodo` | Procedimiento: [dbo].[usp_resolver_periodo_kpi_facultad_interno] HU102/HU103/HU106/HU144 (D7): periodo solicitado (PER_001 si no existe) o, por defecto, el mas reciente con grupos habilitados de la facultad. Devuelve NULL si la facultad no tiene grupos habilit… |
| `usp_resolver_periodo_kpi_institucion_interno` | `@idInstitucion, @idPeriodoSolicitado, @idPeriodo` | Procedimiento: [dbo].[usp_resolver_periodo_kpi_institucion_interno] HU133-HU139 (D1): periodo solicitado (PER_001 si no existe) o, por defecto, el mas reciente con grupos habilitados en los programas de la institucion. Devuelve NULL si la institucion no tiene … |
| `usp_resolver_periodo_kpi_interno` | `@idPrograma, @idPeriodoSolicitado, @idPeriodo` | Procedimiento: [dbo].[usp_resolver_periodo_kpi_interno] HU065-HU070 (D8): periodo explicito (debe existir: PER_001) o el vigente del programa (grupo habilitado); NULL si no hay vigente. |
| `usp_resolver_programa_coordinador_interno` | `@idUsuarioEjecutor, @idCorrelacion, @validarUmbrales, @idPrograma` | Procedimiento: [dbo].[usp_resolver_programa_coordinador_interno] HU065-HU070: valida correlacion y ejecutor y resuelve el programa que coordina el usuario (ambito). Falla con THROW (DBCODE=...): VAL_001 (ejecutor nulo), KPI_001 (no es coordinador de un program… |
| `usp_validar_coordinador_de_facultad_interno` | `@idCoordinador, @idFacultad, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | HU121/HU122: valida que el coordinador exista y pertenezca a la facultad indicada. Devuelve GEN_001 ('Coordinador') tanto si no existe como si es de otra facultad, para no revelar su existencia. Sin transaccion propia: corre dentro de la fachada publica que la… |
| `usp_validar_docente_vinculo_activo_programa_interno` | `@idDocente, @idAsignatura, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | HU093 (D12): un docente cuyo vinculo con el programa de la asignatura fue INACTIVADO no puede ser titular de grupos nuevos ni asignarse a un grupo existente (DOC_009). Un docente sin ningun vinculo no se bloquea, para no romper flujos de asignacion previos a l… |
| `usp_validar_estudiante_en_programa_interno` | `@idEstudiante, @idPrograma` | Procedimiento: [dbo].[usp_validar_estudiante_en_programa_interno] HU067/HU069 (CA-06): el estudiante debe tener matricula en un grupo del programa. GEN_001 'Estudiante' tanto si no existe como si es de otro programa (no se revela su existencia). |
| `usp_validar_programa_academico_interno` | `@idPrograma, @idFacultad, @nombre, @idTipoPrograma, @idCoordinador, @idModalidad, @idJornada, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | Procedimiento: [dbo].[usp_validar_programa_academico_interno] Historias de Usuario: HU076 (alta) y HU077 (edicion) Ambito: validaciones de negocio del programa academico. DEBE ejecutarse dentro de la transaccion del llamador: bloquea (UPDLOCK, HOLDLOCK) la fil… |
| `usp_validar_programa_en_facultad_interno` | `@idFacultad, @idPrograma` | Procedimiento: [dbo].[usp_validar_programa_en_facultad_interno] HU144 (CA-05): GEN_001 «Programa» si el programa no existe o pertenece a otra facultad (no se revela cual de los dos). |
| `usp_validar_sesion_operacion_interno` | `@idCorrelacion, @idUsuarioEjecutor, @procedenciaTemporal, @fechaHoraInicio, @fechaHoraFin, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado, @faseValidacion` | Validacion compartida por los nucleos de creacion y actualizacion de sesion. Mantiene en un unico punto las reglas de procedencia, correlacion y seguridad; no abre ni modifica transacciones y deja la gestion transaccional al llamador. |
| `usp_vincular_docente_programa_interno` | `@idDocente, @idPrograma, @idCorrelacion, @mensajeUsuarioResultado, @mensajeTecnicoResultado, @estadoResultado` | HU091: operacion atomica de vinculo (docente, programa). La fachada publica aporta RBAC, titularidad, resolucion de modo y transaccion; aqui solo se valida la unicidad y se inserta (sin tipo de vinculacion desde la migracion 56). |

## Addendum SES-01 (2026-11-03, pendiente de aprobación del owner DB)

### `dbo.usp_validar_sesion_ventana_registro_interno`
- **Propósito**: Valida la ventana de registro ordinario de asistencia: `fechaHoraInicio <= SYSUTCDATETIME() < fechaHoraFin` con procedencia temporal confirmada (`UTC_V2`, `UTC_GENERADOR`, `UTC_OWNER`). Sin tolerancia posterior al cierre; `NULL` (INDETERMINADA) nunca se interpreta con una zona supuesta.
- **Concurrencia**: lee la fila de `dbo.Sesion` con `UPDLOCK, HOLDLOCK`. Debe invocarse **dentro** de la transacción (propia o savepoint) del procedimiento público que escribe: el bloqueo se conserva hasta su `COMMIT`/`ROLLBACK`, el horario no cambia entre validación y escritura, y los lotes concurrentes de la misma sesión se serializan y leen el reloj después de obtener el bloqueo.
- **Parámetros de Entrada**: `@idSesion UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `SES_001`, `SES_007` (no iniciada), `SES_008` (cerrada), `SES_009` (indeterminada), `SYS_001`.
- **Consumidores**: `usp_registrar_asistencias_sesion` (antes de escribir y antes de confirmar) (el consumidor `usp_registrar_asistencia_estudiante_autonomo` se retiró en CULM-001 D.7). No lo usa `usp_resolver_solicitud_revision_asistencia`: la rectificación posterior al cierre es el flujo formal de reclamos (SES-04).
- **Work item**: `docs/work-items/SES-01-cierre-estricto-asistencia/PLAN.md`.

## Addendum validaciones compartidas de sesión (2026-11-10)

### `dbo.usp_validar_docente_titular_sesion_interno`
- **Propósito**: Validación compartida por las consultas de destinatarios que hace el docente sobre una sesión suya: correlación presente, ejecutor y sesión obligatorios, RBAC `DOCENTE` y titularidad jerárquica sobre la sesión (tipo `SESION`). No escribe, no abre transacciones y no lanza; el llamador decide qué hacer con el resultado.
- **Parámetros de Entrada**: `@idSesion UNIQUEIDENTIFIER`, `@idUsuarioEjecutor UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`.
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `GEN_002`, los de `usp_validar_id_correlacion_esta_presente_interno`, `usp_validar_permiso_rbac_usuario_interno` (`SEC_001`) y `usp_validar_titularidad_jerarquica_interno`.
- **Consumidores**: `usp_consultar_destinatarios_sesion_cancelada` y `usp_consultar_destinatarios_sesion_manual` (lanzan `THROW 51000` con el mensaje técnico si `@estadoResultado = 0`).
- **Permisos**: sin `EXECUTE` para `rol_asistencias_runtime`; se usa por encadenamiento de propiedad.

### `dbo.usp_validar_coordinador_sesion_interno` (consumidor nuevo)
- Desde la migración 34 también lo usa `usp_cancelar_sesion_coordinador`, que antes repetía sus cuatro pasos (correlación y ejecutor, RBAC `COORDINADOR`, sesión existente y ámbito del coordinador sobre el grupo).

## Addendum VAL-pendientes-john PRU-15 (2026-11-18): regla de periodo cerrado

### `dbo.usp_validar_periodo_abierto_sesion_interno`
- **Propósito**: Un período queda CERRADO cuando `usp_ejecutar_cierre_masivo_periodo` lo cierra con éxito (`PeriodoAcademico.fechaCierreUtc` no nula, migración 49). Este núcleo rechaza con `PER_008` (nombre del período) cualquier toma, lote o reclamo de una sesión de un período cerrado. Que el período haya terminado por fecha (`uv_periodo_academico.estado = CERRADO`) no lo cierra.
- **Parámetros de Entrada**: `@idSesion UNIQUEIDENTIFIER`, `@idCorrelacion UNIQUEIDENTIFIER`. **Salida**: triplete estándar; en éxito no toca los mensajes ni `@estadoResultado`.
- **Códigos de Catálogo Consumidos**: `PER_008`.
- **Consumidores**: `usp_validar_sesion_ventana_registro_interno` (PASO 2.7: abrir toma o QR, lotes por toma y por sesión, registro por token), `usp_cerrar_toma_asistencia`, `usp_radicar_solicitud_revision_interno` (v2, v3 y v4), `usp_radicar_solicitud_revision_asistencia` (v1), `usp_resolver_solicitud_revision_asistencia` (solo reclamos pendientes) y `usp_retirar_solicitud_revision_asistencia`. No lo usa `usp_cerrar_tomas_vencidas` (el job sigue cerrando tomas abiertas).
- **Permisos**: sin `EXECUTE` para `rol_asistencias_runtime`. Sin escrituras ni transacciones.
- **Work item**: `docs/work-items/VAL-pendientes-john/PLAN.md`.

## Addendum HU074 (2026-11-19)

### `dbo.usp_validar_asignatura_activa_interno`
- **Propósito**: una asignatura inactiva (`Asignatura.estado = 0`, leída por `uv_asignatura.estaActivaAsignatura`) no se usa para crear grupos ni para asociarla a un plan. La existencia la valida el llamador; una asignatura inexistente pasa esta validación.
- **Parámetros de Entrada**: `@idAsignatura`, `@idCorrelacion`, `@bloquearFila BIT = 0` (1: lee `dbo.Asignatura` con `UPDLOCK, HOLDLOCK`; el llamador debe tener una transacción abierta, el bloqueo dura hasta su `COMMIT`).
- **Parámetros de Salida**: `@mensajeUsuarioResultado`, `@mensajeTecnicoResultado`, `@estadoResultado`.
- **Invocado por**: `usp_crear_grupo` (PASO 2B, con `@bloquearFila = 1`, dentro de su transacción hasta el `INSERT`: se serializa con `usp_toggle_estado_asignatura`, que toma el mismo bloqueo) y `usp_asociar_asignatura_plan` (sin bloqueo). Sin `EXECUTE` para `rol_asistencias_runtime`.
- **Códigos de Catálogo Consumidos**: `ASI_010`.
- Work item: `docs/work-items/HU074-estado-asignatura/` (migración 58).

---

## Addendum DEC-081 deduplicacion (2026-11-23)

### `dbo.usp_validar_ejecutor_administrador_periodo_interno`
- **Propósito**: preámbulo común de los SP del receso académico, en este orden: correlación presente, ejecutor obligatorio (`GEN_002`, con el `@idUsuarioEjecutor` original) y ámbito `ADMINISTRADOR` de la institución (`usp_resolver_institucion_gestor_periodo_interno`), que deja la institución en `@idInstitucion`.
- **Invocado por**: `usp_crear_receso_academico`, `usp_retirar_receso_academico`.
- **Códigos de Catálogo Consumidos**: `GEN_002`, más los de `usp_validar_id_correlacion_esta_presente_interno` y `usp_resolver_institucion_gestor_periodo_interno` (`SEC_001`, `PER_005`).
- Sin transacción propia ni `TRY/CATCH`; migración 75.

## Addendum SKILLS-BD lote 2 (2026-11-25): núcleos `usp_internal_*` renombrados a `usp_*_interno`

Decisión D3 de John: los 16 núcleos con prefijo `usp_internal_` pasan a la convención `usp_<nombre>_interno`. La migración 89 (`89_skills_lote2_renombre_internos`; numerada 78 en la rama, renumerada al integrarse con develop) retira los nombres viejos; `deploy_schema.ps1` despliega los nuevos, los llamadores y los `DENY EXECUTE` del runtime. Ningún núcleo tiene `EXECUTE` para `rol_asistencias_runtime`.

| Nombre anterior | Nombre nuevo | Cambio en el lote 2 |
| :--- | :--- | :--- |
| `usp_internal_aplicar_festivos_grupo` | `usp_aplicar_festivos_grupo_interno` | solo nombre |
| `usp_internal_aplicar_festivos_grupos` | `usp_aplicar_festivos_grupos_interno` | triplete OUTPUT, sin cursor (WHILE por `MIN(id)`), lecturas por vistas, TRY/CATCH con `SYS_001` |
| `usp_internal_asegurar_estudiante_programa_grupo` | `usp_asegurar_estudiante_programa_grupo_interno` | salida única, TRY/CATCH con `SYS_001` (firma sin cambio) |
| `usp_internal_asociar_asignatura_plan` | `usp_asociar_asignatura_plan_interno` | sin `COALESCE`, catálogos por vistas, TRY/CATCH con `SYS_001` (firma sin cambio) |
| `usp_internal_cancelar_sesiones_receso` | `usp_cancelar_sesiones_receso_interno` | solo nombre |
| `usp_internal_cargar_dias_festivos` | `usp_cargar_dias_festivos_interno` | solo nombre |
| `usp_internal_cerrar_toma` | `usp_cerrar_toma_interno` | + triplete OUTPUT, catálogos por vistas, TRY/CATCH con `SYS_001` |
| `usp_internal_marcar_ausentes_toma` | `usp_marcar_ausentes_toma_interno` | + `@idCorrelacion` y triplete OUTPUT, catálogos por vistas, TRY/CATCH con `SYS_001` |
| `usp_internal_matricular_por_token` | `usp_matricular_por_token_interno` | nombre y llamadas a los núcleos renombrados (con triplete) |
| `usp_internal_radicar_solicitud_revision` | `usp_radicar_solicitud_revision_interno` | solo nombre |
| `usp_internal_reactivar_matricula_retirada` | `usp_reactivar_matricula_retirada_interno` | solo nombre |
| `usp_internal_resolver_token_asistencia` | `usp_resolver_token_asistencia_interno` | + `@idCorrelacion` (opcional) y triplete OUTPUT, TRY/CATCH (excepción E7: lee tablas) |
| `usp_internal_resolver_token_matricula` | `usp_resolver_token_matricula_interno` | + `@idCorrelacion` (opcional) y triplete OUTPUT, TRY/CATCH |
| `usp_internal_rotar_token_asistencia` | `usp_rotar_token_asistencia_interno` | PASO n, sesión por `uv_toma_asistencia`, TRY/CATCH con `SYS_001` |
| `usp_internal_rotar_token_matricula` | `usp_rotar_token_matricula_interno` | DECLARE en la cabecera, titularidad por `uv_grupo`/`uv_docente_identidad`, PASO n |
| `usp_internal_validar_plazo_justificacion` | `usp_validar_plazo_justificacion_interno` | solo nombre |

Contrato de error de los núcleos corregidos: un rechazo de negocio deja `@estadoResultado = 1` con el código en `@codigoRechazo` (resolvers) o `@estadoResultado = 0` con el mensaje del catálogo (resto, igual que antes). Un error no controlado devuelve `@estadoResultado = 0` con `SYS_001` y `ufn_obtener_detalle_error`; si dejó condenada la transacción del llamador (`XACT_STATE() = -1`), el CATCH relanza el error original, así que el llamador con `XACT_ABORT ON` ve el mismo error que antes del lote. Los llamadores revisan `@estadoInterno = 0` y lo relanzan a su CATCH con `THROW 52521..52532`. Los "solo nombre" se corrigen por completo en su lote de dominio.

Internos de identidad y contacto corregidos en el lote (mismo nombre): `usp_actualizar_nombres_usuario_interno`, `usp_registrar_auditoria_identidad_interno` (triplete OUTPUT opcional, TRY/CATCH) y `usp_consultar_contacto_notificacion_interno` (`@idCorrelacion` y triplete opcionales; lee `uv_usuario` con `estaActivoUsuario = 1`; mismo resultset).

## Addendum SKILLS-BD lote 3 (2026-11-25): parámetros, usuarios e identidad

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote3_caracterizacion.sql` (`SKL3_*`).

| Interno | Cambio en el lote 3 |
| :--- | :--- |
| `usp_actualizar_datos_usuario_interno` | `PASO n`; mensajes y `SYS_001` con `@idCorrelacionDefecto`. La unicidad del correo sigue leyendo `dbo.Usuario` con `UPDLOCK, HOLDLOCK` |
| `usp_cambiar_estado_usuario_interno` | `PASO n`; mensajes con `@idCorrelacionDefecto` |
| `usp_corregir_documento_usuario_interno` | `PASO n`; mensajes con `@idCorrelacionDefecto`. Las dos lecturas de `dbo.Usuario` son con bloqueo (se conservan en la tabla) |
| `usp_corregir_identidad_usuario_interno` | Respuesta inicial, `PASO n`, `IF` con `BEGIN/END`, correo actual desde `uv_usuario_autenticacion` y `TRY/CATCH` con `SYS_001`. Con una transacción abierta (`XACT_STATE() <> 0`) relanza el error original para que su dueño la revierta: el fallo de la auditoría sigue saliendo como `THROW 52531` |
| `usp_validar_id_correlacion_esta_presente_interno` | `DECLARE` e inicialización en la cabecera |
| `usp_validar_titularidad_jerarquica_interno` | Rama `INSTITUCION` por `uv_administrador` (antes, la tabla `Administrador`) |
| `usp_validar_perfil_existe_por_codigo_interno`, `usp_validar_tipo_identificacion_exista_por_id_interno`, `usp_validar_unicidad_usuario_interno`, `usp_validar_usuario_existe_por_id_interno` | Ya cumplían; el lote solo agrega su prueba directa (`SKL3_R04`) |
| `usp_obtener_mensaje_catalogo`, `usp_establecer_contexto_usuario_ejecutor` | Utilidades transversales: corregidas con la firma heredada (excepción E8). El primero gana `@estadoResultado` OUTPUT opcional al final |

## Addendum SKILLS-BD lote 4 (2026-11-25): decano, facultad, coordinador y programas

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote4_caracterizacion.sql` (`SKL4_*`).

| Interno | Cambio en el lote 4 |
| :--- | :--- |
| `usp_crear_decano_interno` | `DECLARE` en la cabecera; rol de decano por la vista nueva `uv_decano_rol` y tipo de documento por `uv_tipo_identificacion`; `IF` con `BEGIN/END`; `TRY/CATCH` con `SYS_001` que relanza si hay transacción abierta |
| `usp_crear_coordinador_interno` | Igual que el anterior, con el coordinador leído por `uv_coordinador_identidad` (la reactivación sigue escribiendo en `dbo.Coordinador`) |
| `usp_resolver_facultad_decano_interno`, `usp_resolver_institucion_administrador_interno`, `usp_resolver_programa_coordinador_interno` | Resolvers que rechazan con `THROW`: `DECLARE` en la cabecera, `PASO n`, `IF` con `BEGIN/END`, rol de decano por `uv_decano_rol` y `TRY/CATCH` que relanza (sin triplete, como antes) |
| `usp_validar_programa_en_facultad_interno` | Validador sin triplete: `DECLARE` en la cabecera, `PASO n` y `TRY/CATCH` que relanza; mismo `THROW` de `GEN_001` |
| `usp_validar_programa_academico_interno` | `PASO n`; coordinador actual por `uv_programa` (antes, la tabla); `TRY/CATCH`: dentro de una transacción relanza para que el llamador revierta, sin transacción devuelve `SYS_001`. Las lecturas con `UPDLOCK, HOLDLOCK` (`Coordinador`, `Programa`) siguen en la tabla |
| `usp_validar_coordinador_de_facultad_interno` | `PASO n` y `@idCorrelacionDefecto` en los mensajes |
| `usp_actualizar_facultad_interno`, `usp_cambiar_estado_facultad_interno`, `usp_insertar_programa_academico_interno`, `usp_actualizar_programa_academico_interno`, `usp_cambiar_estado_programa_academico_interno` | Solo comentarios `PASO n`; ya cumplían el resto |

## Addendum SKILLS-BD lote 5 (2026-11-26): docentes y grupos

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote5_caracterizacion.sql` (`SKL5_*`).

| Interno | Cambio en el lote 5 |
| :--- | :--- |
| `usp_validar_docente_vinculo_activo_programa_interno` | Vínculos por `uv_docente_programa.estaActivoVinculacion` (antes, `dbo.DocentePrograma`); `PASO n`; `TRY/CATCH`: dentro de una transacción relanza para que el llamador revierta, sin transacción devuelve `SYS_001` |
| `usp_vincular_docente_programa_interno` | `PASO n` y `TRY/CATCH` con el mismo criterio. La lectura con `UPDLOCK, HOLDLOCK` sobre `DocentePrograma` sigue en la tabla |
| `usp_validar_consulta_grupo_docente_titular_interno` | `DECLARE` en la cabecera, `PASO n`, `IF` con `BEGIN/END` y `TRY/CATCH` con el mismo criterio; mismas validaciones y códigos |
| `usp_sincronizar_docente_interno` | Unicidad del rol de docente por `uv_docente_identidad` (antes, `dbo.Docente`) |
| `usp_validar_cupo_disponible_grupo_interno` | `DECLARE` de `@cuposRestantes` en la cabecera |
| `usp_validar_docente_exista_por_id_interno` | Sin cambios: ya cumplía; queda cubierto por la prueba del lote |

## Addendum SKILLS-BD lote 6 (2026-11-26): asignaturas y planes de estudio

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote6_caracterizacion.sql` (`SKL6_*`).

| Interno | Cambio en el lote 6 |
| :--- | :--- |
| `usp_validar_asignatura_activa_interno` | `IF` con `BEGIN/END`; `TRY/CATCH`: dentro de una transacción relanza para que el llamador revierta, sin transacción devuelve `SYS_001`. La lectura con `UPDLOCK, HOLDLOCK` (`@bloquearFila = 1`) sigue en la tabla |
| `usp_validar_gestion_asignatura_coordinador_interno` | Asignatura, plan y vínculo por `uv_asignatura`, `uv_plan_estudio` y `uv_asignatura_plan_estudio` (antes, las tablas); `IF` con `BEGIN/END` y `PASO n`; mismos códigos (`GEN_002`, `VAL_002`, `PLA_002`, `SEC_002`, `ASI_004`, `ASI_006`) |

## Addendum SKILLS-BD lote 7 (2026-11-26): estudiantes y matrícula en grupo

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote7_caracterizacion.sql` (`SKL7_*`).

| Interno | Cambio en el lote 7 |
| :--- | :--- |
| `usp_validar_programa_comun_estudiante_grupo_interno` | Vínculos del estudiante por `uv_estudiante_programa` (antes, la tabla); `PASO n` e `IF` con `BEGIN/END`; mismos códigos (`EST_005`, `EST_006`, `EST_010`) |
| `usp_validar_estudiante_en_programa_interno` | `DECLARE` en la cabecera, `PASO n` y `TRY/CATCH` que relanza; mismo `THROW` y códigos |
| `usp_sincronizar_estudiante_interno` | Unicidad del rol por `uv_estudiante_identidad` (antes, la tabla) |
| `usp_registrar_estudiante_en_programa_interno` | Matrículas, estudiante y vínculo por `uv_estudiante_grupo`, `uv_estudiante_identidad` y la vista nueva `uv_estudiante_programa_semestre` (antes, las tablas) |
| `usp_registrar_estudiante_en_grupo_interno` | `DECLARE` en la cabecera (asignados con `SET` en su paso) e `IF` con `BEGIN/END` |
| `usp_reactivar_matricula_retirada_interno` | Búsqueda sin bloqueo por `uv_estudiante_grupo` (antes, la tabla) e `IF` con `BEGIN/END`. Las lecturas con `UPDLOCK, HOLDLOCK` siguen en la tabla |
| `usp_validar_estudiante_exista_por_id_interno`, `usp_validar_registro_estudiante_en_grupo_interno` | Sin cambio (ya cumplían); quedan cubiertos por la prueba del lote |

Vista nueva `uv_estudiante_programa_semestre` (`id`, `idEstudiante`, `idPrograma`, `semestreActual` de `EstudiantePrograma`): se creó porque
`uv_estudiante_programa` no expone `semestreActual` y la skill prohíbe cambiar la forma de una vista existente.

## Addendum SKILLS-BD lote 8 (2026-11-26): notificaciones

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote8_caracterizacion.sql` (`SKL8_*`).

| Interno | Cambio en el lote 8 |
| :--- | :--- |
| `usp_registrar_notificacion_saliente_interno`, `usp_marcar_notificacion_entregada_interno` | `DECLARE` en la cabecera (los de un paso se asignan con `SET` en ese paso) y `PASO n` |
| `usp_registrar_fallo_notificacion_interno` | Igual, y los intentos actuales por `uv_notificacion_saliente` (antes, la tabla); mismo backoff `MIN(base * 2^(intentos - 1), max)` |
| `usp_depurar_notificaciones_salientes_interno` | Igual, y las candidatas a borrar por `uv_notificacion_saliente`; el `DELETE` sigue sobre la tabla |
| `usp_reservar_notificaciones_salientes_interno` | Estados por `uv_estado_notificacion`; la reserva con `UPDLOCK, READPAST, ROWLOCK` sigue en la tabla. Su `CATCH` relanza el error con el detalle técnico (`51000`), como antes: es un comando con resultset (las filas reservadas) y no tiene triplete |
| `usp_validar_correo_institucional_personal_interno` | `PASO n`, `IF` con `BEGIN/END` y `TRY/CATCH` (con transacción abierta relanza; sin ella, `SYS_001`) |

Vistas nuevas, delgadas y sin cálculos: `uv_notificacion_saliente`, `uv_estado_notificacion` y `uv_aviso_falta_sesion` (las tablas del
outbox y de avisos de falta no tenían vista). Las escrituras y las lecturas con bloqueo siguen en las tablas.

## Addendum SKILLS-BD lote 9 (2026-11-26): periodos, festivos y recesos

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote9_caracterizacion.sql` (`SKL9_*`).

| Interno | Cambio en el lote 9 |
| :--- | :--- |
| `usp_resolver_institucion_gestor_periodo_interno` | `PASO n` e institución del administrador por `uv_administrador` (con `estaActivaInstitucion = 1`, el mismo filtro que antes) |
| `usp_validar_fechas_periodo_academico_interno`, `usp_validar_solape_periodo_academico_interno` | `PASO n`, `IF` con `BEGIN/END` y periodos/grupos por `uv_periodo_academico_fechas` y `uv_grupo_registro` (antes, las tablas) |
| `usp_validar_periodo_abierto_sesion_interno` | `PASO n`, sesión, grupo y periodo por `uv_sesion`, `uv_grupo_registro` y `uv_periodo_academico_fechas`, y `TRY/CATCH` (con transacción abierta relanza; sin ella, `SYS_001`) |
| `usp_validar_ejecutor_administrador_periodo_interno` | `PASO n`, `IF` con `BEGIN/END` y `TRY/CATCH` (con transacción abierta relanza; sin ella, `SYS_001`) |
| `usp_validar_receso_academico_interno` | `PASO n`, `IF` con `BEGIN/END` y lecturas por vistas |
| `usp_aplicar_festivos_grupo_interno`, `usp_cancelar_sesiones_receso_interno` | `PASO n` y lecturas laterales por `uv_receso_academico_registro`, `uv_grupo_registro`, `uv_asistencia_registro`, `uv_toma_asistencia_registro` y `uv_sesion_cancelacion`. El bloqueo de `dbo.Sesion` y las escrituras siguen en las tablas |
| `usp_cargar_dias_festivos_interno` | `PASO n` y `IIF` en lugar de `ISNULL` sobre variables; los `ISNULL` sobre `SUM`/conteos quedan (estaban permitidos como agregaciones; desde 2026-12-10 están prohibidos y se migran aparte) |

Vistas nuevas, delgadas y sin cálculos: `uv_periodo_academico_fechas` (`uv_periodo_academico` no expone `fechaCierreUtc`),
`uv_receso_academico_registro` (`uv_periodo_receso_academico` filtra los activos y agrega conteos), `uv_sesion_cancelacion`,
`uv_asistencia_registro`, `uv_toma_asistencia_registro`, `uv_grupo_registro` (`uv_grupo` calcula estadísticas por grupo),
`uv_estudiante_grupo_registro` y `uv_revision_cancelacion_registro` (las vistas existentes unen identidad y catálogos). La skill
prohíbe cambiar la forma de una vista existente, por eso se crearon vistas nuevas.

## Addendum SKILLS-BD lote 10 (2026-11-26): indicadores y consultas

Mismo nombre, misma firma y mismo comportamiento; prueba `test/test_skills_lote10_caracterizacion.sql` (`SKL10_*`).

| Interno | Cambio en el lote 10 |
| :--- | :--- |
| `usp_resolver_periodo_kpi_interno`, `usp_resolver_periodo_kpi_facultad_interno`, `usp_resolver_periodo_kpi_institucion_interno` | `DECLARE` en la cabecera, `PASO n` y `TRY/CATCH` que relanza el mismo error (el rechazo `PER_001` sigue saliendo como `THROW 51000`; no tienen triplete) |

Vista nueva, delgada y sin cálculos: `uv_evaluacion_alerta_grupo` (la tabla `EvaluacionAlertaGrupo` no tenía vista).


## Addendum SKILLS-BD lote 11 (2026-11-26): revisiones de cancelación y reclamos

Mismo nombre, misma firma y mismo comportamiento; pruebas de dominio de la toma y del reclamo (CULM-001 B.2, puntos de control,
SES-01, comandos de asistencia).

| Interno | Cambio en el lote 11 |
| :--- | :--- |
| `usp_sincronizar_asistencia_estudiante_interno` | La inicialización de las salidas pasa de entre `AS` y `BEGIN` al cuerpo (`PASO 0`, mismos valores), `IF` con `BEGIN/END`, `PASO` en el `CATCH` y lecturas sin bloqueo por vistas (`uv_sesion_registro`, `uv_estado_estudiante_grupo`, `uv_razon_causa`, `uv_docente_identidad`, `uv_grupo_registro`, `uv_modo_toma_asistencia`, `uv_estado_toma_asistencia`). Los `UPDLOCK`/`HOLDLOCK` (`EstudianteGrupo`, `TomaAsistencia`, `Asistencia`, `DetalleAsistencia`) y las escrituras siguen en las tablas |

Vistas nuevas, delgadas y sin cálculos (una tabla cada una, las mismas filas): `uv_solicitud_revision_asistencia_registro`,
`uv_sesion_registro` (`uv_sesion` une `uv_grupo`), `uv_detalle_asistencia_registro` y `uv_archivo_soporte_registro`.
`uv_revision_cancelacion_registro` (creada en el lote 9, aún sin publicar en `develop`) agrega al final el resto de columnas de
`dbo.RevisionCancelacion`; las columnas previas no cambian.

## Addendum SKILLS-BD lote 13 (2026-11-26): sesiones y horarios

Mismo nombre, misma firma y mismo comportamiento. Los cinco internos que no tenían prueba directa quedan fijados por
`test/test_skills_lote13_caracterizacion.sql` (corrida sobre el código previo antes del cambio); los demás siguen cubiertos por las
pruebas de dominio de sesiones (SES-01, SES-GEN-01, MRM, DEC-073, CULM-001 B.1, recesos y PRU-15).

| Interno | Cambio en el lote 13 |
| :--- | :--- |
| `usp_validar_sesion_exista_por_id_interno`, `usp_validar_estudiante_pertenece_a_grupo_de_sesion_interno`, `usp_guardar_horarios_grupo_interno` | La inicialización de las salidas pasa de entre `AS` y `BEGIN` al cuerpo (`PASO 0`, mismos valores) |
| `usp_validar_horarios_grupo_interno` | Igual; las franjas se leen por `uv_horario_registro` |
| `usp_validar_docente_titular_sesion_interno`, `usp_validar_sesion_mismo_dia_interno`, `usp_validar_rango_calendario_interno` | `DECLARE` en la cabecera (uno por variable), `PASO n`, `IF` con `BEGIN/END` y `TRY/CATCH` que relanza el error al llamador (antes no tenían `TRY`: mismo flujo, sin triplete propio) |
| `usp_validar_coordinador_sesion_interno` | `PASO 0` y la sesión se lee por `uv_sesion_registro` |
| `usp_validar_solape_sesion_interno` | `PASO 0`, `IF` con `BEGIN/END` y grupo por `uv_grupo_registro`. La lectura con `UPDLOCK, HOLDLOCK` de `dbo.Sesion` sigue en la tabla |
| `usp_validar_sesion_ventana_registro_interno` | `PASO 0`, `PASO n` enteros (antes 2.5, 2.6 y 2.7), `IF` con `BEGIN/END`, cancelación y solicitud por `uv_sesion_cancelacion`, `uv_solicitud_sesion_registro` y `uv_estado_solicitud_sesion`. Las lecturas con `HOLDLOCK` y `UPDLOCK, HOLDLOCK` de `dbo.Sesion` siguen en la tabla |
| `usp_precargar_sesiones_grupo_interno` | `PASO 0`, `PASO n`, `IF` con `BEGIN/END`, `IIF` en lugar de `COALESCE` y lecturas sin bloqueo por vistas (`uv_parametro`, `uv_grupo_registro`, `uv_periodo_academico_fechas`, `uv_horario_registro`, `uv_dia`, `uv_sesion_registro`, `uv_asistencia_registro`, `uv_toma_asistencia_registro`, `uv_sesion_procedencia_clasificacion_registro`). El correlativo con `UPDLOCK, HOLDLOCK` y las escrituras siguen en las tablas |

Vistas nuevas, delgadas y sin cálculos (una tabla cada una, las mismas filas): `uv_programa_registro`, `uv_facultad_registro`,
`uv_solicitud_sesion_registro`, `uv_horario_registro` y `uv_sesion_procedencia_clasificacion_registro`.

## Addendum SKILLS-BD lote 14 (2026-11-26): objetos congelados (decisión D5)

Mismo nombre, misma firma y mismo comportamiento. Son internos con hash en los manifiestos de `docs/contracts/`; el hash se
actualiza en el mismo commit (`freeze-manifest.ps1 -Mode GeneratePostFreeze` y `-Mode UpdateCulm001D`, `lb004d-manifest.ps1 -Mode
Generate`). `usp_validar_valor_parametro_externo_interno` y `usp_actualizar_sesion_interno` no tenían prueba directa y quedan fijados
por `test/test_skills_lote14_caracterizacion.sql` (corrida sobre el código previo antes del cambio).

| Interno | Cambio en el lote 14 |
| :--- | :--- |
| `usp_validar_valor_parametro_externo_interno` | `DECLARE` en la cabecera, `PASO 0` (salidas vacías), `PASO n`, `IF` con `BEGIN/END`, parámetro y reglas de edición por `uv_parametro_registro` y `uv_parametro_edicion_registro`, y `TRY/CATCH` que relanza (antes sin `TRY`: mismo flujo) |
| `usp_validar_plazo_justificacion_interno` | `DECLARE` en la cabecera (uno por variable), `PASO n`, fin de la sesión por `uv_sesion_registro` y `TRY/CATCH` que relanza (antes sin `TRY`: mismo flujo) |
| `usp_actualizar_sesion_interno`, `usp_crear_sesion_interno` | `PASO n`, `IF` con `BEGIN/END`, `DECLARE` del `CATCH` a la cabecera; sesión, grupo, periodo y zona horaria por `uv_sesion_registro`, `uv_grupo_registro`, `uv_periodo_academico_fechas` y `uv_parametro`, e `IIF` en lugar de `COALESCE` sobre variables (el `COALESCE(MAX(numero), 0)` del correlativo es sobre agregación, permitido). Los `UPDLOCK, HOLDLOCK` de `dbo.Sesion` y las escrituras siguen en las tablas |
| `usp_matricular_por_token_interno` | `DECLARE` del cuerpo a la cabecera, `PASO n`, `IF` con `BEGIN/END`, `IIF` en lugar de `COALESCE` y lecturas sin bloqueo por vistas (`uv_estudiante_identidad`, `uv_usuario`, `uv_estudiante_grupo_registro`, `uv_estudiante_programa_registro`, `uv_token_matricula_grupo_registro`). El token se sigue resolviendo en `usp_resolver_token_matricula_interno` (E7) y el `UPDATE` del contador sigue en la tabla |
| `usp_radicar_solicitud_revision_interno` | `DECLARE` de entre `BEGIN` y el cuerpo a la cabecera (entre `AS` y `BEGIN`), `PASO 0`, `IF` con `BEGIN/END` y lecturas sin bloqueo por vistas (estudiante, soportes, toma, sesión, matrícula, asistencia, estado, razón y categoría). Las lecturas con `UPDLOCK, HOLDLOCK` y las escrituras siguen en las tablas |

`usp_validar_sesion_operacion_interno` ya cumplía y no cambia (su hash tampoco).

Vistas nuevas, delgadas y sin cálculos (una tabla cada una, las mismas filas): `uv_administrador_registro`, `uv_asignatura_registro`, `uv_parametro_registro` (todas las filas de `CatalogoParametro`, sin el filtro de activos de `uv_parametro`), `uv_parametro_edicion_registro`, `uv_sincronizacion_parametro_externo_registro` (sin los valores), `uv_estudiante_programa_registro` y `uv_token_matricula_grupo_registro` (sin `tokenHash`, `tokenHashAnterior`, `pin` ni `pinAnterior`, excepción E7).

## Addendum PAG-SERVIDOR lote 6 (2026-12-07): validación compartida de las consultas paginadas de la sesión

### `dbo.usp_validar_consulta_sesion_docente_paginada_interno`
- **Propósito**: Validación compartida de las consultas paginadas del docente sobre una sesión suya (skill `procedimientos-internos-condiciones`, REC4 #2). Se extrajo para que el resumen y el detalle de la sesión no repitan el preámbulo (SonarCloud falla con más de 3 % de duplicación en código nuevo).
- **Parámetros de Entrada**: `@idSesion`, `@idUsuarioEjecutor`, `@idCorrelacion`, `@numeroPagina INT`, `@tamanoPagina INT`, `@busqueda NVARCHAR(100)`.
- **Parámetros de Salida**: `@patron NVARCHAR(220)` (búsqueda en mayúsculas con `\`, `%` y `_` escapados y envuelta en `%`; sin búsqueda queda `%%`, que acepta cualquier texto, así que el caller no compara contra NULL), `@offset INT` y el triplete estándar.
- **Códigos de Catálogo Consumidos**: los de `usp_validar_docente_titular_sesion_interno` (`GEN_002`, `SEC_001`, `SEC_002`), `PAG_001` (con la correlación en el mensaje técnico) y `SYS_001` en el CATCH.
- **Flujo de Ejecución**: PASO 1 titularidad del docente sobre la sesión; PASO 2 paginación; PASO 3 desplazamiento y patrón. El primer fallo gana y el caller hace `THROW 51000` con el mensaje técnico. Sin transacción (solo lectura). No recibe `GRANT` del runtime.
- **Callers**: `usp_consultar_resumen_tomas_sesion_paginado` y `usp_consultar_registros_sesion_paginado` (migración 111). Prueba: `PAG6_S10_VALIDAR_SESION_PAG`.
