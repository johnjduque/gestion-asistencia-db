# DEUDA-001 P2 (BD): validacion (fase 04, GREEN)

## Resultado
Gate completo en contenedor desechable (`C:\jtmp\gate-bd-deuda.ps1 -Sufijo p2`, log fuera del repo: `C:\jtmp\p2_full2.log`):
`GATE_RESULTADO=0`, `PASSED=1353 FAILED=0`, `TEST_SUMMARY_EXIT=0`. Incluye deploy desde cero, `migrar.ps1` Detectar
(`total=104 detectadas=104 ausentes=0 parciales=0 sin_marcadores=0`), Baseline y Estado (`pendientes=0 deriva=0`) y el fixture LB-004D.

Los 12 `DEUDA001_P2_*` pasan: TD115_01 a 08 y TD007_01 a 04.
- `RBAC_SCAN literales=103 variables=5 violaciones=0`
- `DBCODE_SCAN sp_con_tupla_medible=94 invocaciones=418 rechazos=158 violaciones=0 errores_no_51000=63`
- `THROW_SCAN sitios_con_numero_de_usuario=147 con_variable=137 literales_sin_DBCODE=0`

Primer gate completo: 2 fallos (`CULM001_D2_13_UP_DOWN_UP` y `_DOWN_SIN_CONFIRMACION`). Causa: la migracion 21 (historica) se vuelve a
ejecutar en esas pruebas y su SP radicar pasaba `ESTUDIANTE` / `ESTUDIANTE,DOCENTE` al validador, que ya solo acepta codigos. Se corrigio el
codigo de la migracion 21 (up y down: `ES`, `ES,DO`; equivalente con el validador anterior), no la prueba. Segundo gate completo: verde.

## Otras compuertas
- Migraciones 100 a 104 up -> down -> up: `test_skills_bd_migracion_90.ps1` (encadenadas tras 97 a 99; `SKBD_MIG90_UP_DOWN_UP` pasa, tanto
  suelto como dentro del gate).
- `sha256sum -c TESTS_FROZEN.sha256`: 8 de 8 OK (ninguna prueba congelada se modifico).
- `scripts/freeze-manifest.ps1 -Mode Verify`: `FREEZE_MANIFEST_OK entries=10 post_freeze_superseded=5 post_freeze_work_item=11 culm001_d=129`.

## Cambios
- TD-115: 97 SP pasan `Perfil.codigo`; el validador solo acepta codigo (sin distinguir mayusculas); `IDENTIDAD/PERFILES_CORRECCION_*` = `CD,AD` y `AD`
  (seed 54 y seed 90); `PERIODO/ESTADO_PLANEACION|ACTIVO|CERRADO` en seed 90; `uv_periodo_academico` y sus 4 consumidores leen el parametro.
  Variable `@perfilEjecutor` de `usp_resolver_revision_cancelacion`: venia de `ufn_revision_cancelacion_resolutores` con el NOMBRE (`COORDINADOR`,
  valor que se audita en `RevisionCancelacion`, no cambia); ahora se traduce a codigo con `uv_perfil` antes de validar.
- TD-007 (b): `ufn_obtener_detalle_error` antepone `DBCODE=SYS_001|` una vez; `usp_obtener_mensaje_catalogo` ya no lo antepone. Sin tocar los 180 CATCH.
- TD-007 (c): 10 THROW con `DBCODE=CAT_001..CAT_008`, `SES_032`, `SES_033`; mensajes de usuario y tecnico en el seed 90.
- Migraciones: 100 (semillas), 101 (estados de periodo), 102 (THROW con DBCODE), 103 (prefijo SYS_001), 104 (RBAC por codigo, 97 SP + validador).
  Un objeto va en la primera migracion que lo toca, en su forma final; ninguno se repite. Los down restauran la version de develop.
- Manifiestos: `DB_CULM001_D_POST_FREEZE_MANIFEST.sha256` (UpdateCulm001D) y `DB_UTC_D06_POST_FREEZE_MANIFEST.sha256` (GeneratePostFreeze; los 3 archivos
  que ya estaban en la lista `$postFreezeNew`).

## SonarCloud (duplicacion)
`sonar.inclusions=schema/**/*.sql,*.ps1`: las migraciones (`migrations/`), el seed 90 (`schema/seed/**` excluido) y las pruebas no se analizan, asi que
las copias literales de los SP en las migraciones no cuentan. En `schema/` los cambios son en sitio (una linea por SP, mas pocos DECLARE); no se
agrego ningun bloque nuevo copiado entre SP.

## Pendientes / notas
- El validador deja de aceptar nombres: otras migraciones historicas (< 100) llevan SP con nombres y no se corrigieron (solo la 21, que las pruebas
  vuelven a ejecutar). Si una prueba futura repite otra migracion antigua y luego llama a esos SP, fallara por SEC_001.
- El detalle de errores nativos cambia de formato (`DBCODE=SYS_001|[CORRELATION_ID=...]...`): el clasificador del backend (P3) no debe anclar a `[CORRELATION_ID`.

## Hallazgos de auditoria
Revision independiente de P2; pruebas primero en `test/test_deuda001_p2_auditoria.sql` (commit `test(db)` propio, demostradas en rojo con el gate `-Archivos`, log
`C:\jtmp\p2_rojo.log`) y despues la correccion. El archivo nuevo queda fuera de `TESTS_FROZEN.sha256` hasta que el orquestador lo revise.

| Hallazgo | Prueba | Correccion |
| --- | --- | --- |
| I-1 prefijo DBCODE anidado | `AUD_I1_01` (CAT_004 real: razon SJC inexistente en `usp_marcar_ausentes_toma_interno`), `AUD_I1_02` (`usp_cerrar_toma_interno` relanza el tecnico del interno). Rojo: `DBCODE=SYS_001\|[...MESSAGE=DBCODE=CAT_004\|...` | `ufn_obtener_detalle_error` devuelve tal cual un mensaje que ya empieza por `DBCODE=` (se pierde la correlacion en ese caso, el formato `DBCODE=<codigo>\|...` se conserva); un error nativo sigue saliendo como `DBCODE=SYS_001\|[...]` (TD007_03 verde) |
| I-3 estados de periodo falla abierta | `AUD_I3_01` (vista = `ufn_obtener_parametro`, nunca NULL), `AUD_I3_02` (consumidor rechaza con CAT_009), `AUD_I3_03` (CAT_009 sembrado), `AUD_I3_04` (los 4 consumidores llevan CAT_009) | la vista usa `ufn_obtener_parametro` como los SP; `usp_crear_grupo`, `usp_ejecutar_cierre_masivo_periodo`, `usp_previsualizar_horario_grupo` y `usp_toggle_estado_asignatura` hacen `THROW 52801 'DBCODE=CAT_009\|...'` al inicio del TRY si algun estado queda vacio; CAT_009 y la nota "contrato de salida, no cambiar" (M-6) en el seed 90 |
| I-4 resolutor por nombre | `AUD_I4_01` (estatica: sin `uv_perfil` ni `pf.nombre`, con `CODIGO_COORDINADOR`) | `usp_resolver_revision_cancelacion` toma el codigo de `PERFIL/CODIGO_COORDINADOR` (la funcion de resolutores solo devuelve coordinadores) |
| M-1 | sin prueba | skill `modelo-jerarquico-rbac` y comentario de `usp_corregir_identidad_usuario` con codigos |
| M-2 | sin prueba | seed 90 y migracion 100 convierten `PERFILES_CORRECCION_*` elemento a elemento (STRING_SPLIT con ordinal + `Perfil.nombre` a `Perfil.codigo`, conserva el orden), para `valor` y `valorDefecto` |
| M-3 | sin prueba | down de la 100 restaura `valor` y `valorDefecto` por separado (y borra CAT_009) |
| M-4 | sin prueba | cabeceras de los down 101 y 102: solo en orden inverso estricto (tras el down de la 104) |

Notas: `AUD_I1_02` usa `usp_cerrar_toma_interno` (un SP de comando publico con XACT_ABORT ON no se lee con INSERT ... EXEC al fallar) y el escenario de abrir toma
exigiria un fixture completo; el mecanismo es el mismo `THROW 525xx, @mensajeErrorInterno`. `AUD_I3_02` usa `usp_previsualizar_horario_grupo` por la misma razon.

Resultados tras la correccion: gate completo `GATE_RESULTADO=0`, `PASSED=1360 FAILED=0` (log `C:\jtmp\p2_full3.log`), migraciones 100 a 104 up/down/up OK
(`SKBD_MIG90_UP_DOWN_UP`), `sha256sum -c TESTS_FROZEN.sha256` 8/8 OK, `freeze-manifest.ps1 -Mode Verify` OK.

## Refactor de duplicacion (SonarCloud, PR #188)
El gate de calidad fallaba solo por `new_duplicated_lines_density` 3.8 % (> 3 %): 7 lineas nuevas (el codigo de perfil) dentro de dos
preambulos ya duplicados. Se extrajeron a dos internos nuevos, sin cambiar codigos, mensajes ni orden de validacion:
- `usp_validar_docente_titular_toma_interno` (GEN_002, RBAC `DO`, TOM_001, titularidad SESION; OUTPUT `idSesion`/`idGrupo`; flags
  `@validarPerfil` y `@validarToma` para respetar el orden de las consultas paginadas, que validan la paginacion entre el perfil y la toma).
  Consumidores: `usp_registrar_asistencias_toma`, `usp_cerrar_toma_asistencia`, `usp_cerrar_qr_toma`, `usp_consultar_faltantes_toma_paginado`,
  `usp_consultar_asistencias_toma_paginado`.
- `usp_validar_decano_programa_interno` (GEN_002, RBAC `DE`, PROG_001, titularidad FACULTAD; OUTPUT `idFacultad`).
  Consumidores: `usp_cambiar_estado_programa_academico`, `usp_actualizar_programa_academico`.
Ambos operan sobre la tupla del llamador (solo validan mientras `@estadoResultado = 1`). Estan en la migracion 104 en su forma final (up los crea
antes de los llamadores; down restaura los llamadores y luego los elimina). Marcadores y manifiesto actualizados. Pruebas sin cambios.
Diferencia menor: las dos consultas paginadas ahora unen la toma con `uv_sesion_registro` (como las demas); la FK garantiza que la sesion existe.

Resultados del refactor: gate completo `GATE_RESULTADO=0`, `PASSED=1360 FAILED=0` (log `C:\jtmp\p2_full4.log`), `RBAC_SCAN literales=98 variables=5
violaciones=0`, `SKBD_MIG90_UP_DOWN_UP` OK (104 con los dos internos nuevos), `migrar` Detectar `104/104`, `sha256sum -c TESTS_FROZEN.sha256` 9 de 9 OK,
`freeze-manifest.ps1 -Mode Verify` OK (`culm001_d=138`).
