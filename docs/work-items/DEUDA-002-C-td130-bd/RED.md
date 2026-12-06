# DEUDA-002 C (TD-130, BD): prueba en rojo

Comando: `powershell -File C:\jtmp\gate-bd-deuda.ps1 -RepoDb <worktree> -Sufijo d2c -Archivos test/test_deuda002_c_td130_objeto_borrado.sql`
Resultado: ROJO. `TEST FAILED: DEUDA002_C_TD130_01 falta dbo.ArchivoSoporte.fechaBorradoObjetoUtc DATETIME2(7) NULL.` y `Msg 207` (columna inexistente) en el segundo lote.
Ids: `DEUDA002_C_TD130_01` a `_09` (registrados en `test_suite.sql` y `test_summary.ps1`). Hash en `TESTS_FROZEN.sha256`.
