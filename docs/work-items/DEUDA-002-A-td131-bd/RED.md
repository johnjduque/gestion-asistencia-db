# DEUDA-002 A (TD-131, BD) - Fase 03 RED

Rama `fix/deuda-002-td131-bd`. Prueba `test/test_deuda002_a_td131_tipos_catalogo.sql`, incluida en `test_suite.sql` y exigida en `test_summary.ps1` (`DEUDA002_A_TD131_01_TIPOS_DEL_CATALOGO`, `DEUDA002_A_TD131_02_SEVERIDAD_SIN_CAMBIO`). Congelada en `TESTS_FROZEN.sha256`.

Resultado en rojo (gate local con `-Archivos`, BD desplegada desde cero sin la migracion 106 ni los cambios de seed):
`TEST FAILED: DEUDA002_A_TD131_01_TIPOS_DEL_CATALOGO tipos distintos de los publicados por el backend.` La 02 (severidad sin cambio) pasa: es guarda de regresion.
El `Msg 102 ... near ''` que aparece es el BOM que antepone `Get-Content -Raw` del runner en modo `-Archivos`; no ocurre con `:r`.
