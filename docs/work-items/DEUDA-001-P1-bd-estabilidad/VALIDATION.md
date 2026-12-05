# DEUDA-001 P1 (BD): validacion (fase 04, GREEN)

## Estado
Implementacion completa; el gate completo NO pudo cerrar en verde porque una prueba congelada es contradictoria (ver "Bloqueo").

## Verificado en contenedor desechable (sql_p1_dev, esquema desplegado desde cero con deploy_schema.ps1)
- `test_deuda001_p1_td085_estructura.sql`: TD085_01 y _02 OK. `test_deuda001_p1_td085_carga.sql`: TD085_03 OK (672 sesiones por grupo).
- `test_deuda001_p1_a01_retiro_estado_parametro.sql`: A01_01 OK.
- `test_deuda001_p1_d04_depuracion_soportes.sql`: D04_01 a D04_10 OK.
- `test_deuda001_p1_td046_contrato_vistas.ps1`: TD046_01 y _02 OK.
- Migraciones 97, 98, 99: up, down y up de nuevo sin error sobre el esquema desplegado.
- `scripts/freeze-manifest.ps1 -Mode Verify`: FREEZE_MANIFEST_OK (entries=10 superseded=5 post_freeze=11 culm001_d=126).
- `sha256sum -c TESTS_FROZEN.sha256`: 11 de 11 OK (ninguna prueba congelada se modifico).

## Gate (`C:\jtmp\gate-bd-deuda.ps1 -Sufijo p1`, log fuera del repo: `C:\jtmp\p1\gate.log`)
GATE_RESULTADO=1. `test_contract_closure.sql` falla con `PUBLIC_CANONICAL_RESULTSET usp_consultar_cambios_parametro_paginado canonical_columns=12`
y la suite se detiene ahi (171 de 1341 ejecutadas), por lo que las pruebas posteriores no corrieron. Ademas fallo
`SKBD_MIG90_UP_DOWN_UP` (no congelada): se corrigio encadenando 97 a 99 en `test/test_skills_bd_migracion_90.sql` (sin re-ejecutar el gate).

## Bloqueo: prueba congelada contradictoria (`test/test_contract_closure.sql`)
La prueba quito `usp_consultar_cambios_parametro_paginado`, `usp_consultar_parametros_paginado` y `usp_validar_carga_masiva_usuarios`
de las exclusiones de las TRES consultas de `PUBLIC_CANONICAL_RESULTSET`. Solo la primera (error de describe) debia perderlas:
las otras dos exigen 4 columnas canonicas a todo SP que describa, y estos dos son READ_QUERY_RESULTSET (12 y 20 columnas, que consume el backend).
Con TD-080 resuelto (describen sin error) fallan por `canonical_columns=12/20`. Igual ocurre con el SP nuevo del contrato D-04,
`usp_consultar_soportes_borrador_vencidos` (3 columnas), que no esta en ninguna exclusion. Correccion propuesta (no aplicada): en la
2.a y 3.a consulta, volver a excluir esos dos SP y agregar `usp_consultar_soportes_borrador_vencidos`; la 1.a (describe) queda como esta.

## Contrato y hashes
- `DB_BASELINE_CONTRACT.md` nuevo SHA-256: `384daa6a48c1722fa1d0fa6e19d5a4f1fbb38d37ac43ebff9544d7f6b34c361c` (antes `45e48c5a...`).
  `docs/contracts/DB_BASELINE_CONTRACT.sha256` actualizado. SINCRONIZAR las copias: backend `docs/contracts/external/db/DB_BASELINE_CONTRACT.md`
  e Infra `docs/contracts/db/` (md y sha256). Cambio: seccion nueva al final de Golden Path Read Projections con `uv_usuario` y `uv_estudiante_identidad`.
- `scripts/freeze-manifest.ps1`: el contrato entra en `$postFreezeSuperseded`; `DB_UTC_D06_POST_FREEZE_MANIFEST.sha256` registra su supersesion
  y el nuevo hash de `usp_generar_sesiones_grupo.sql` (`24a8e448...`, supersesion TD-085 autorizada). El texto del contrato B1 2.7.6 no vive en este repo
  (backend/Infra): el codigo ahora es `GEN-<numero>`; `test_golden_path_immutability.sql` solo fija la firma y no cambio.
- Migraciones nuevas: 97 (TD-085, A-01), 98 (D-04, seed 89), 99 (TD-080). Marcadores agregados a mano en `scripts/migrar-marcadores.json`.
- TD-066, TD-067, TD-111: sin cambio de codigo (verdes de entrada / no reproducible, ver RED.md).
