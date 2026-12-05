# DEUDA-001 P2 (BD): pruebas en rojo (fase 03)

Comando (contenedor desechable, laboratorio pausado y reanudado):
`powershell -NoProfile -ExecutionPolicy Bypass -Command "& 'C:\jtmp\gate-bd-deuda.ps1' -RepoDb <worktree> -Sufijo p2red -Archivos @('test/test_deuda001_p2_td115_rbac_codigo.sql','test/test_deuda001_p2_td115_periodo_estados.sql','test/test_deuda001_p2_td007_dbcode.sql', <cinco archivos de pruebas existentes>)"`
Salida de exito `TEST_PASS:<id>`; de fallo `TEST FAILED: <id> ...`. Registro: `test_suite.sql` (`:r`) y `test_summary.ps1` (`$criticalIds`).

## TD-115 (criterio 3.5: llamadas al validador RBAC por codigo; uv_periodo_academico sin estados literales)

Hallazgo: `Perfil.codigo` (AD, DE, CD, DO, ES) es el valor canonico; `Perfil.nombre` es descriptivo ('administrador', ...). El validador compara contra ambos sin distinguir mayusculas, por eso `'DOCENTE'` funciona hoy.
Criterio elegido: el mas fuerte que se puede medir sin prohibir los literales de catalogo (la propia `uv_usuario_perfil` usa `'AD'`, `'DE'`...): cada elemento de cada literal pasado a `@codigoPerfilRequerido` debe ser un `Perfil.codigo` con grafia exacta (collation binaria). Las llamadas por variable se cuentan y su origen se mide aparte (03). Exigir variables resueltas por parametro habria requerido un parametro `PERFIL/CODIGO_ADMINISTRADOR` inexistente y tocar los ~100 modulos con variables declaradas (mayor duplicacion para Sonar); se deja como decision del orquestador.

| Id | Archivo | Mide | Estado contra develop |
| --- | --- | --- | --- |
| `DEUDA001_P2_TD115_01_LLAMADAS_RBAC_SOLO_CODIGO_CANONICO` | `test_deuda001_p2_td115_rbac_codigo.sql` | recorre `sys.sql_modules` (excluye el validador y comentarios `--`), 103 literales y 5 variables | ROJO: `122 llamadas en 102 modulos pasan un valor que no es Perfil.codigo ... usp_abrir_qr_toma=DOCENTE; ...` |
| `..._02_VALIDADOR_ACEPTA_CODIGO` | idem | `DO` y `AD,DE,CD,DO` autorizan a un docente; `ES` rechaza con `DBCODE=SEC_001` | verde de entrada (guarda de regresion) |
| `..._03_PARAMETROS_PERFILES_CORRECCION_SON_CODIGOS` | idem | `IDENTIDAD/PERFILES_CORRECCION_ESTUDIANTE` y `_DECANO` (alimentan `@perfilRequerido` de `usp_corregir_identidad_usuario`) | ROJO: valores `COORDINADOR,ADMINISTRADOR` y `ADMINISTRADOR` |
| `..._04_PARAMETROS_ESTADO_PERIODO` | `test_deuda001_p2_td115_periodo_estados.sql` | existen `PERIODO/ESTADO_PLANEACION=PLANEACION`, `ESTADO_ACTIVO=ACTIVO`, `ESTADO_CERRADO=CERRADO` (contrato de nombres fijado por el tester) | ROJO: ninguno presente |
| `..._05_VISTA_SIN_ESTADOS_LITERALES` | idem | la definicion de `uv_periodo_academico` (sin comentarios) no contiene los tres literales | ROJO |
| `..._06_CONSUMIDORES_SIN_ESTADOS_LITERALES` | idem | ningun otro modulo que lea la vista contiene los literales | ROJO: usp_crear_grupo (PLANEACION, ACTIVO, CERRADO), usp_ejecutar_cierre_masivo_periodo, usp_previsualizar_horario_grupo, usp_toggle_estado_asignatura (CERRADO) |
| `..._07_VISTA_RESUELVE_ESTADO_POR_PARAMETRO` | idem | cambia los 3 parametros en transaccion revertida y exige que un periodo futuro/vigente/terminado salga con los valores nuevos | ROJO: faltan los parametros |
| `..._08_VALIDADOR_RECHAZA_NOMBRE` | `test_deuda001_p2_td115_rbac_codigo.sql` | `DOCENTE`, `docente`, `Docente` y `ES,DOCENTE` para un docente deben dar `estadoResultado=0` con `DBCODE=SEC_001` (decision del orquestador: solo `Perfil.codigo`) | ROJO: `se aceptaron: DOCENTE; docente; Docente; ES,DOCENTE` |

Notas:
- Valores de estado de periodo: la tabla `PeriodoAcademico` no guarda estado (columnas id, institucion, nombre, codigo, fechaInicio, fechaFin, anio, fechaCierreUtc); el estado lo calcula `uv_periodo_academico` con los literales `PLANEACION`, `ACTIVO` y `CERRADO`. Los valores de `PERIODO/ESTADO_*` fijados en 04 son exactamente esos tres (y los mismos comparan los cuatro consumidores).
- Los cinco archivos de prueba existentes que llamaban al validador con nombres se actualizaron al codigo canonico (ver DECISIONES.md). Corridos en el gate contra develop (los codigos ya se aceptan): `test_culm001_a_correcciones` (T01 a T14, T17 y rechazos THROW: todos TEST_PASS), `test_perf_estudiante_mis_materias` (PERF_MM_01 a 06 pass), `test_w1b_directorios` (W1B_RBAC_01 a 06, COO, NOM: pass), `test_consultas_transversales_hu112_hu157` (T-112-01 ... T-INT-01 pass). `test_usp_registrar_o_actualizar_plan_estudio`: PLAN_PUBLIC_METADATA ... TWO_ACTORS pass y el bucle de RBAC (el que usa `'CD'`) pasa, pero el archivo corrido SOLO falla en `PLAN_PUBLIC_INVALID_INPUT inp NULL no fue rechazado` y `#r ya existe`; la version SIN mis cambios (`git show HEAD:`) falla igual y con los mismos mensajes, asi que es un fallo previo del archivo corrido aislado (en la suite completa corre tras otros archivos), no del cambio de perfil.
- Esta prueba 01 no exige parametros por perfil: los literales de `Perfil.codigo` se aceptan (decision 4 del orquestador).
- Los consumidores de la vista deben resolver los estados con los mismos parametros (06).

## TD-007 lado BD (decision del orquestador: alcance a + b + c)

Archivo: `test/test_deuda001_p2_td007_dbcode.sql`.

| Id | Criterio | Resultado contra develop |
| --- | --- | --- |
| `DEUDA001_P2_TD007_01_RECHAZOS_SONDEADOS_CON_DBCODE` (a) | sonda dinamica sobre los SP publicos: columnas por `sys.dm_exec_describe_first_result_set_for_object`, dos ejecutores (inexistente y administrador real), transaccion revertida; todo `estadoResultado=0` y todo `THROW 51000` debe llevar `DBCODE=` | **VERDE de entrada = guarda de regresion.** `DBCODE_SCAN sp_con_tupla_medible=94 invocaciones=418 rechazos=158 violaciones=0 errores_no_51000=63`. Exige al menos 60 rechazos observados (hoy 158). Los 63 errores no 51000 (columnas no describibles, INSERT..EXEC anidado, errores nativos de entradas NULL) no cuentan como rechazo de negocio; los cubre (b). |
| `..._02_THROW_USUARIO_LITERAL_CON_DBCODE` (c) | estatica sobre `sys.sql_modules`: todo `THROW` con numero de 5 digitos y mensaje literal lleva `DBCODE=` (147 sitios, 137 con variable que toman su texto del catalogo y quedan fuera) | ROJO: 10 literales sin DBCODE (lista abajo) |
| `..._03_ERROR_NATIVO_COMANDO_PREFIJO_UNICO` (b) | PK duplicada (2627) real en `usp_crear_facultad_interno` (SP de comando; triplete por OUTPUT): `mensajeTecnicoResultado` empieza por `DBCODE=SYS_001|` y contiene `DBCODE=` una sola vez | ROJO: `[CORRELATION_ID=...][TYPE=ERROR][NUMBER=2627]...` sin prefijo |
| `..._04_ERROR_NATIVO_LECTURA_PREFIJO_UNICO` (b) | zona horaria invalida (error 9820, restaurada al final) en `usp_consultar_periodos_academicos_paginado` (publico, de lectura): el error que llega al llamador empieza por `DBCODE=SYS_001|` una vez | ROJO: llega `The time zone parameter 'Zona/Inexistente' ... is invalid.` |

Desviaciones y limites:
- (b) comando: el brief pedia un SP publico de comando, pero un SP publico con `XACT_ABORT ON` no puede leerse con `INSERT ... EXEC` cuando falla (error 3930 al devolver la tupla dentro de la transaccion condenada; comprobado con `usp_crear_facultad` y `usp_retirar_estudiante_grupo`, que con `EXEC` simple devuelven la tupla con el detalle sin DBCODE). Se mide el `usp_crear_facultad_interno`, que tiene exactamente el mismo CATCH que los publicos (180 SP con `ufn_obtener_detalle_error`).
- Guia de implementacion: para los SP de comando basta un cambio centralizado en `ufn_obtener_detalle_error` (prefijar `DBCODE=SYS_001|`), cuidando que `usp_obtener_mensaje_catalogo` ya antepone `DBCODE=SYS_001|` en su CATCH (quitar ese prefijo o no duplicarlo: la prueba 03 exige una sola aparicion). Los SP de lectura relanzan con `THROW;` (229 archivos), por lo que el cambio central NO alcanza la prueba 04: hay que cambiar su CATCH (p. ej. `THROW 51000` con el mensaje prefijado) o decidir que la clasificacion de errores nativos de lectura queda en el backend; si se decide lo segundo, la prueba 04 debe retirarse por el orquestador con nota en DECISIONES.md.

Los 10 `THROW 52xxx` con texto literal (prueba 02) y el codigo nuevo propuesto (sembrar en el seed 90 en `CatalogoMensajeUsuario` y `CatalogoMensajeTecnico`; hoy ningun `CAT_*` existe en `schema/`, aunque el clasificador del backend ya conoce `CAT_001`):

| # | Objeto | Numero | Texto actual | Codigo propuesto |
| --- | --- | --- | --- | --- |
| 1 | `usp_abrir_toma_asistencia` | 52510 | CULM001_B2_CATALOGO_INCONSISTENTE: falta EstadoTomaAsistencia(estaAbierta = 1) o TOMA_ASISTENCIA/MAXIMO_TOMAS_POR_SESION | `CAT_001` |
| 2 | `usp_cerrar_toma_interno` | 52511 | CULM001_B2_CATALOGO_INCONSISTENTE: falta EstadoTomaAsistencia(estaAbierta = 0) | `CAT_002` |
| 3 | `usp_cerrar_tomas_vencidas` | 52512 | idem | `CAT_003` |
| 4 | `usp_marcar_ausentes_toma_interno` | 52520 | ASISTENCIA/CODIGO_RAZON_SIN_JUSTA_CAUSA o MATRICULA/ESTADO_INSCRITA no resuelven | `CAT_004` |
| 5 | `usp_sincronizar_asistencia_estudiante_interno` | 52501 | faltan ModoTomaAsistencia(usaCodigoQr = 0) o EstadoTomaAsistencia(estaAbierta = 0) | `CAT_005` |
| 6 | `usp_evaluar_alertas_inasistencia_grupo` | 52701 | CULM001_C_CATALOGO_INCONSISTENTE: faltan estados de alerta o de revision | `CAT_006` |
| 7 | `usp_resolver_revision_cancelacion` | 52702 | falta el estado de matricula cancelada por inasistencia | `CAT_007` |
| 8 | `usp_resolver_solicitud_revision_asistencia` | 52401 | SES04_CATALOGO_INCONSISTENTE: falta Estado A/R o RazonCausa EX | `CAT_008` |
| 9 | `usp_clasificar_procedencia_sesion` | 52111 | UTC_D06_CLASIFICACION_CONCURRENTE: la sesion cambio durante la clasificacion | `SES_032` (concurrencia, no catalogo) |
| 10 | `tr_Sesion_procedencia_temporal` | 52110 | UTC_D06_PROCEDENCIA_REQUERIDA: un UPDATE de fechaHoraInicio/fechaHoraFin debe reafirmar procedenciaTemporal | `SES_033` |

(`CAT_001` a `CAT_008` se mapean a `ERR_DB_CATALOG_INCONSISTENT` en el backend; `SES_032` y `SES_033` son codigos de negocio nuevos.) Los 11 `THROW 525xx` con `@mensajeErrorInterno` y los de `@mensajeTecnicoFase2`/`@mensajeTecnico` toman su texto de `usp_obtener_mensaje_catalogo` y ya llevan DBCODE.

## Inventario TD-007 (informe anterior, se conserva)

Fuente: `schema/stored-procedures` (311 SP: 210 publicos, 101 `_interno`) y sonda dinamica en el contenedor desechable (script exploratorio no versionado).
- Todo rechazo que pasa por `usp_obtener_mensaje_catalogo` ya sale como `DBCODE=<codigo>|detalle` (lo arma el propio SP). Los 197 codigos literales `@p_codigo = '...'` existen todos en los seeds; 8 SP usan codigo por variable (`@codigoRechazo`, `@err`...). No hay asignaciones de `@mensajeTecnicoResultado` con texto libre.
- 278 SP asignan `@estadoResultado = 0`; 122 archivos tienen `THROW N` y 120 de ellos son `THROW 51000, @mensajeTecnicoResultado` (el mensaje ya trae DBCODE). Otros `THROW 52xxx` (CATALOGO_INCONSISTENTE, `@mensajeErrorInterno`): 10 sitios, texto sin DBCODE. 0 `RAISERROR`.
- Brecha real: 180 SP (publicos e internos) sobrescriben en el `CATCH` el DBCODE=SYS_001 con `ufn_obtener_detalle_error` (formato `[CORRELATION_ID=..][TYPE=ERROR]...`, sin DBCODE); 229 archivos relanzan con `THROW;` (errores nativos). Esos son fallos de sistema, no de negocio, pero son lo que hoy cae en `ERR_DB_UNCLASSIFIED` y en las 14 reglas heuristicas del clasificador.
- Sonda dinamica (209 SP publicos, entradas invalidas con ejecutor inexistente y con administrador real, transaccion revertida): 81 SP de lectura lanzan `THROW 51000` y los 81 llevan `DBCODE=` (100 %); 61 devuelven resultset vacio (sin rechazo); 67 SP de comando devuelven un resultset de mas de 4 columnas (error 213 al capturarlo con `INSERT..EXEC` de 4 columnas) y 1 no se puede anidar (8164): no medidos. La sonda por tupla requiere `sp_describe_first_result_set` por SP.
- Alcance: >60 SP afectados si el criterio incluye el CATCH (180) y no hay forma barata de medir los 67 de comando. Propuesta:
  (a) criterio de negocio: prueba dinamica ampliada (columnas via `sp_describe_first_result_set`, ejecutor inexistente y real) que exija `DBCODE=` en todo `estadoResultado=0` y en todo `THROW 51000`; hoy probablemente verde para los rechazos de negocio;
  (b) criterio de sistema: exigir `DBCODE=SYS_001|` como prefijo en el CATCH. Solucion de bajo costo: unico cambio en `ufn_obtener_detalle_error` (prefijar `DBCODE=SYS_001|`; ojo con `usp_obtener_mensaje_catalogo`, que ya lo antepone) en vez de tocar 180 SP; prueba: provocar un error nativo (p. ej. conversion) en un SP publico y exigir el prefijo;
  (c) codigos nuevos para los `THROW 52xxx` (10 sitios).
  Se requiere la decision del orquestador sobre (a), (b), (c).
