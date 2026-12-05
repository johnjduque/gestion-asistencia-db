# DEUDA-001 P1: decisiones del orquestador

## 2026-12-05: corrección de `test/test_contract_closure.sql` (prueba congelada)

**Problema.** En la fase RED se retiró `usp_validar_carga_masiva_usuarios` de las exclusiones del bloque `PUBLIC_CANONICAL_RESULTSET`. En el mismo cambio se retiraron también `usp_consultar_cambios_parametro_paginado` y `usp_consultar_parametros_paginado`, y eso se hizo en las tres consultas del bloque.

**Por qué es un error de la prueba.** TD-080 pide que esos SP puedan describirse con `sp_describe_first_result_set`. Esa es la condición que verifica la primera consulta (`describe_error`), y ahí la retirada es correcta. Las consultas 2 y 3 verifican otra cosa: que el SP devuelva el resultset canónico de 4 columnas, que corresponde solo a los SP de comando. Los dos SP de parámetros son READ_QUERY_RESULTSET y el backend consume sus 12 y 20 columnas. Lo mismo vale para el SP nuevo `usp_consultar_soportes_borrador_vencidos` (D-04), que devuelve 3 columnas. Con la prueba tal como quedó, cualquier implementación correcta de TD-080 fallaba (`canonical_columns=12`).

**Ajuste.**
- En las consultas 2 y 3 se vuelven a excluir los dos SP de parámetros y se excluye el SP nuevo.
- La consulta 1 queda sin ellos, así que sigue exigiendo que se puedan describir, que es lo que TD-080 pide.
- `DEUDA001_P1_TD080_01` no cambia.
- No se relaja ninguna aserción sobre los SP de comando.
- Se actualizó la línea de `TESTS_FROZEN.sha256`.
