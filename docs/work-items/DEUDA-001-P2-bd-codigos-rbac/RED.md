# DEUDA-001 P2 (BD): pruebas en rojo (fase 03)

Comando (contenedor desechable, laboratorio pausado y reanudado):
`powershell -NoProfile -ExecutionPolicy Bypass -Command "& 'C:\jtmp\gate-bd-deuda.ps1' -RepoDb <worktree> -Sufijo p2red -Archivos @('test/test_deuda001_p2_td115_rbac_codigo.sql','test/test_deuda001_p2_td115_periodo_estados.sql')"`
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

Notas para el implementador:
- Los 5 archivos de prueba existentes que llaman al validador con nombres (`test_consultas_transversales_hu112_hu157` via wrapper paginado, `test_culm001_a_correcciones`, `test_perf_estudiante_mis_materias`, `test_usp_registrar_o_actualizar_plan_estudio`, `test_w1b_directorios`) siguen funcionando mientras el validador acepte nombres; si P2 lo vuelve estricto hay que actualizarlos por el orquestador. Esta prueba NO exige que el validador rechace nombres (decision abierta).
- Los consumidores de la vista deben resolver los estados con los mismos parametros (06).

## TD-007 lado BD: inventario (sin prueba escrita; se detiene para decision)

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
