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
