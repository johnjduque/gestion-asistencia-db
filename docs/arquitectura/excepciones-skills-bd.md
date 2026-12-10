---
status: active
type: architecture
scope: database
owner: db-team
last-reviewed: 2026-11-26
---

# Excepciones justificadas a los skills de BD

Los skills de `.agents/skills/` recogen las reglas de organización del código de la BD acordadas con el asesor, y se modifican solo por decisión del equipo o por una auditoría documentada (la auditoría documental del 2026-12-08 y las decisiones del 2026-12-10 ya ajustaron algunas). El código las cumple. Este documento lista los únicos casos en que el código no puede cumplirlas sin romper el funcionamiento de la app o sin cambiar el backend. Para cada caso se da la razón técnica y la condición que lo acota.

Origen: auditoría y plan por lotes del 2026-11-25. Las decisiones son de John (2026-11-25, D1 a D7).

## E1. SP de sistema sin `@idUsuarioEjecutor`

**Regla afectada:** `modelo-jerarquico-rbac` §3 (validar `@idUsuarioEjecutor` con RBAC).

**Por qué:** estos SP no los ejecuta un usuario con perfil. Los ejecuta el backend por su cuenta (jobs programados), una integración o un visitante con un token. No hay ejecutor que validar, y exigirlo obligaría a cambiar el backend.

| Tipo | SP |
|---|---|
| Jobs programados | `usp_rotar_token_asistencia_automatico`, `usp_rotar_token_matricula_automatico`, `usp_cerrar_tomas_vencidas`, `usp_consultar_tomas_qr_por_rotar`, `usp_consultar_ventanas_matricula_por_rotar`, `usp_consultar_sesiones_pendientes_aviso_falta`, `usp_consultar_sesiones_pendientes_aviso_sin_toma`, `usp_consultar_destinatarios_aviso_sin_toma`, `usp_consultar_faltas_sesion_aviso`, `usp_registrar_aviso_falta_sesion`, `usp_registrar_aviso_sesion_sin_toma`, `usp_consultar_grupos_pendientes_evaluacion_alertas`, `usp_evaluar_alertas_inasistencia_grupo`, `usp_actualizar_resolutores_revisiones_cancelacion`, `usp_aplicar_festivos_automatico`, `usp_cargar_dias_festivos_automatico`, `usp_consultar_carga_festivos_anio`, `usp_recalcular_sesiones_futuras_zona` (UTC-ZONA-001) |
| Flujos públicos por token | `usp_registrar_estudiante_por_token_publico`, `usp_validar_token_matricula_publico`, `usp_matricular_estudiante_por_token` |
| Notificaciones y correo | `usp_registrar_notificacion_saliente`, `usp_reservar_notificaciones_salientes`, `usp_marcar_notificacion_entregada`, `usp_registrar_fallo_notificacion`, `usp_depurar_notificaciones_salientes`, `usp_consultar_contacto_notificacion`, `usp_emitir_token_verificacion_correo`, `usp_consultar_token_verificacion_correo`, `usp_confirmar_verificacion_correo` |
| Integraciones externas | `usp_vincular_identidad_externa`, `usp_revocar_identidad_externa`, `usp_sincronizar_parametro_catalogo_externo`, `usp_sincronizar_mensaje_usuario` |
| Utilidades | `usp_obtener_mensaje_catalogo`, `usp_establecer_contexto_usuario_ejecutor`, `usp_validar_carga_masiva_usuarios` |

**Condiciones:**
- exigen `@idCorrelacion`;
- ningún endpoint los expone recibiendo la identidad del usuario como parámetro libre;
- los públicos por token validan el token, su vigencia y su ámbito;
- su cabecera lleva la marca `SP_SISTEMA` con el motivo (se agrega al intervenirlos en su lote; el lote 12 la puso también en los de
  lotes anteriores que no la tenían; el lote 14 la puso en los congelados `usp_sincronizar_parametro_catalogo_externo` y
  `usp_validar_token_matricula_publico`).

## E2. Ejecutor recibido como `@idUsuario`

**Regla afectada:** convención de nombre `@idUsuarioEjecutor`.

**Por qué:** `usp_consultar_sesiones_calendario_docente`, `usp_consultar_sesiones_calendario_estudiante`, `usp_consultar_solicitudes_sesion_coordinador_paginado`, `usp_consultar_solicitudes_sesion_docente_paginado` y `usp_consultar_revisiones_cancelacion_docente_paginado` reciben el ejecutor como `@idUsuario`. Validan el perfil igual. Renombrar el parámetro cambiaría la firma que usa el backend. El código nuevo usa `@idUsuarioEjecutor`.

## E3. El backend lee vistas base `uv_*`

**Regla afectada:** `consulta-a-bd` §1 (consumo externo solo por `uv_auth_*`).

**Por qué:** el backend lee unas 59 vistas base mediante JPA (catálogos, identidades y entidades). Quitarle el permiso rompería la app.

**Condiciones:**
- la validación de rol y ámbito nunca depende de una vista base: se hace con `uv_auth_*`, en un SP público o en el PDP del componente de seguridad;
- el backend nunca lee tablas, salvo `AuditoriaEvento` (`SELECT, INSERT`, LB-008).
- las vistas finas que crearon los lotes 2 a 14 para que los SP no lean tablas (`uv_*_registro`, `uv_notificacion_saliente`,
  `uv_sesion_cancelacion` y demás, 32 en total, más `uv_sesion_horario_local` de UTC-ZONA-001) son de uso interno: `schema/security/zz_rol_asistencias_runtime_skills_bd_vistas_internas.sql`
  les pone `DENY SELECT` para `rol_asistencias_runtime` después del grant genérico de `uv_*` (lote 16). Sin eso, el SELECT de la vista
  pasaría por encima de los `DENY` de tabla (por ejemplo `dbo.ArchivoSoporte`). Los SP las siguen leyendo por encadenamiento de
  propiedad. Lo prueban `SKL16_S01` y `SKL16_S02` (`test/test_skills_lote16_correcciones.sql`). Una vista interna nueva se agrega a esa lista.

## E4. ADMINISTRADOR en lecturas transversales y en HU156

**Regla afectada:** `modelo-jerarquico-rbac` §2.A (el administrador no interviene en niveles inferiores).

**Por qué:** el negocio le pidió al administrador consultas institucionales: consolidados, comparativas, historial, búsqueda de estudiantes, y docentes y asignaturas del ámbito. HU156 le permite admitir un estudiante sin grupo (`usp_admitir_estudiante`).

**Condiciones:**
- solo en lectura y acotado a su institución;
- su única escritura sobre un estudiante es HU156;
- nunca escribe en grupos, sesiones, asistencia ni matrículas en grupo.

## E5. `XACT_ABORT ON` en el patrón de savepoint

**Regla afectada:** `procedimientos-externos-condiciones`, REC4 §4. Ya está alineada con las decisiones 11A y 12A: el patrón savepoint también lleva `SET XACT_ABORT ON`, y las únicas excepciones sin `XACT_ABORT` son las cuatro de la lista de abajo. Este caso se conserva como registro del porqué.

**Por qué:** 73 SP que escriben combinan `SAVE TRANSACTION` con `XACT_ABORT ON`, y la auditoría del 2026-11-22 (M-6) lo extendió a propósito. Quitarlo cambia cómo se comportan ante errores, con riesgo de dejar transacciones abiertas.

**Condiciones:**
- el backend los invoca sin transacción externa, así que siempre usan su transacción propia;
- en el CATCH revisan `XACT_STATE()`;
- los SP cuyo contrato exige preservar la transacción del llamador siguen sin `XACT_ABORT`: `usp_crear_decano`, `usp_crear_coordinador` y `usp_registrar_o_actualizar_plan_estudio`.
- `usp_reservar_notificaciones_salientes` (lote 8) sigue sin `XACT_ABORT` en la fachada: sus validaciones salen como `THROW 51000` y con `XACT_ABORT ON` condenarían la transacción del llamador (lo comprueba `test/test_usp_reservar_notificaciones_salientes.sql`); su interno, que es el que escribe, sí lo activa.

## E6. Objetos congelados

**Regla afectada:** ninguna directamente. Los 38 SP con hash en `docs/contracts/*.sha256` o en `test_golden_path_immutability.sql` se corrigen en el lote 14 sin cambiar su firma ni su resultset, y se regeneran sus manifiestos. Hecho en el lote 14 (2026-11-26): 37 de los 38 SP corregidos (`usp_validar_sesion_operacion_interno` ya cumplía);
`usp_validar_carga_masiva_usuarios` ya estaba retirado; el manifiesto DB-GP-001C no se reescribe (las líneas `SUPERSEDES` de `DB_UTC_D06_POST_FREEZE_MANIFEST.sha256` siguen
nombrando su hash original) y los de UTC-D06, CULM-001 D y LB-004D se regeneraron en el mismo commit.

## E7. Búsqueda del token QR de asistencia en la tabla

**Regla afectada:** `consultas-a-vistas` (las lecturas van a vistas `uv_*`).

**Por qué:** `usp_resolver_token_asistencia_interno` busca el token por `tokenHash`/`tokenHashAnterior` (o PIN) en `dbo.TokenAsistenciaToma` y la toma y la sesión en `dbo.TomaAsistencia` y `dbo.Sesion`. Ninguna vista expone `tokenHash`, y no se debe publicar: el rol de runtime recibe `SELECT` sobre todas las `uv_%`, así que una vista con el hash lo dejaría legible desde el backend. Además `uv_toma_asistencia` y la vista del token calculan totales por grupo que harían más lento el registro QR concurrente (40 estudiantes a la vez).

**Condiciones:**
- solo lectura, sin `UPDLOCK` (`READ COMMITTED`), y solo de las columnas que identifican el token, la toma, la sesión y el grupo;
- el resultado sale por OUTPUT a su único llamador (`usp_registrar_asistencia_por_token`), que valida titularidad, ventana y RBAC como antes;
- cualquier token desconocido, cerrado o vencido devuelve el mismo `AQR_001` (no revela si existió).

Por el mismo motivo (lote 12), `usp_consultar_token_verificacion_correo` busca el token de verificación de correo por `tokenHash` en
`dbo.TokenVerificacionCorreo` (`uv_token_verificacion_correo` no expone el hash y no debe exponerlo); el usuario lo lee por `uv_usuario`.
Es solo lectura y devuelve 0 filas para cualquier token inválido.

Por el mismo motivo (lote 14), `uv_token_matricula_grupo_registro` no expone `tokenHash`, `tokenHashAnterior`, `pin` ni
`pinAnterior`: la ventana de matrícula se sigue resolviendo por hash o PIN en `usp_resolver_token_matricula_interno`.

En `usp_registrar_asistencia_por_token` (lote 12) las dos búsquedas de la fila propia (`dbo.Asistencia` y `dbo.DetalleAsistencia`
con `WITH (FORCESEEK)`) siguen en la tabla: la pista evita que, con pocas filas, el plan recorra la PK y espere las filas aún sin
confirmar de los demás estudiantes (registro QR concurrente). Una vista no garantiza que la pista llegue a la tabla base.

Las lecturas con bloqueo (`UPDLOCK, HOLDLOCK`) de las filas que se van a escribir dentro de la misma transacción (tomas, tokens de matrícula, matrículas) siguen en la tabla: es la excepción de lecturas con bloqueo que ya recogen los skills. En el mismo grupo queda el job `usp_cerrar_tomas_vencidas`: busca las tomas candidatas en `dbo.TomaAsistencia` con `READPAST` para saltar las que otra transacción tiene bloqueadas (una vista no admite esa pista sobre la tabla base de forma fiable).

## E8. Utilidades transversales con la firma heredada

**Reglas afectadas:** prefijo `id` / nombres de parámetros sin `p_`, triplete OUTPUT y `CATCH` con `SYS_001` por `usp_obtener_mensaje_catalogo`.

**Por qué:** `usp_obtener_mensaje_catalogo` (parámetros `@p_codigo`, `@p_param1..3`) lo llaman por nombre casi todos los SP, y `usp_establecer_contexto_usuario_ejecutor` (`@p_idUsuario`) lo llaman por nombre 12 consultas y las pruebas de RBAC. Renombrar sus parámetros obligaría a tocar cientos de SP a la vez, justo lo que el plan por lotes evita, sin cambiar nada de su comportamiento. Además `usp_obtener_mensaje_catalogo` es quien resuelve `SYS_001` para los demás: su `CATCH` no puede llamarse a sí mismo.

**Condiciones (lote 3, 2026-11-25):**
- los dos SP se corrigieron en todo lo demás: `DECLARE` en la cabecera, sin `ISNULL`, `PASO n`, `IF` con `BEGIN/END` y `TRY/CATCH`;
- `usp_obtener_mensaje_catalogo` completa el triplete con `@estadoResultado BIT = NULL OUTPUT` opcional al final (los llamadores no cambian); en su `CATCH` arma los textos de reserva con `DBCODE=SYS_001|` y `ufn_obtener_detalle_error`, deja `@estadoResultado = 0` y relanza si la transacción del llamador quedó condenada;
- `usp_establecer_contexto_usuario_ejecutor` no devuelve resultset ni triplete (es un helper de `SESSION_CONTEXT`): su `CATCH` relanza el error al llamador, que lo traduce a `SYS_001`;
- `test/test_skills_lote3_caracterizacion.sql` (`SKL3_N01_ESTRUCTURA`) falla si alguien cambia estas firmas.

## E9. `uv_auth_decano` muestra a los administradores los decanos sin facultad

**Regla afectada:** `vista-consulta-con-validaciones` (las `uv_auth_*` no usan `IS NULL OR` en el filtro de ámbito).

**Por qué:** la institución de un decano no se guarda en `dbo.Decano`: sale de la facultad que dirige (`uv_decano` une `uv_facultad`
por `idDecano`). La HU178 permite crear un decano sin facultad (`usp_crear_decano` sin `@idFacultad`), y un decano queda sin facultad
cuando la facultad se reasigna a otro (`usp_actualizar_facultad`). En los dos casos su `idInstitucion` es NULL. El administrador
necesita verlo en la vista para asignarle una facultad. Quitar `d.idInstitucion IS NULL OR` lo ocultaría y rompería ese flujo.
Decisión de John (2026-11-26): dejar la vista como está y documentar la excepción.

**Condiciones:**
- solo aplica a la rama del ADMINISTRADOR; el decano se sigue viendo solo a sí mismo y la vista sigue cerrada sin contexto (fail-closed);
- el decano sin facultad no tiene ámbito: `uv_auth_facultad` solo le muestra la facultad cuyo `idDecano` es el suyo, así que no ve
  facultades, programas ni grupos; el caso del administrador que gestiona a un decano sin facultad lo prueba
  `test/test_culm001_a_correcciones.sql` (F-A-S03);
- la institución es una sola en la UCO; si algún día hay varias, se necesitará guardar la institución del decano para cerrar este caso.

## E10. Rollback del CATCH condicionado a la transacción propia

**Regla afectada:** AGENTS.md §3.3 (`IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;` en el CATCH).

**Por qué:** `usp_crear_asignatura`, `usp_actualizar_asignatura`, `usp_desvincular_asignatura_plan` y `usp_asociar_asignatura_plan` abren
su transacción solo si no hay una (`IF @@TRANCOUNT = 0 BEGIN TRANSACTION; SET @transaccionPropia = 1;`), porque también corren dentro
de la transacción de un llamador (por ejemplo, la carga masiva o un `INSERT ... EXEC`). Un `ROLLBACK` incondicional revertiría la
transacción ajena y daría los errores 266 o 3915. Integración SKILLS-BD del 2026-12-02 (SK-06): el CATCH usa
`IF @@TRANCOUNT > 0 AND @transaccionPropia = 1 ROLLBACK TRANSACTION;` (antes `@transaccionPropia = 1 AND XACT_STATE() <> 0`, equivalente).

**Condiciones:**
- la guarda `@@TRANCOUNT > 0` va siempre; `@transaccionPropia` solo restringe el rollback a la transacción que abrió el SP;
- con transacción del llamador el SP no confirma ni revierte: devuelve `SYS_001` y el llamador decide;
- la migración 90 (`90_skills_bd_recompilar_objetos`) lleva estos cuerpos a las BD que se actualizan con `migrar.ps1`.

## Lo que ya no es excepción

- **Familia `usp_internal_*`:** renombrada a `usp_..._interno` en el lote 2 (decisión de John, D3). La migración 89 (numerada 78 en la rama) retira los nombres viejos.
