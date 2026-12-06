# DEUDA-002 C (TD-130, BD): decisiones

1. **Columna, no tabla aparte**: `ArchivoSoporte.fechaBorradoObjetoUtc DATETIME2(7) NULL`. El contrato LB-004D (ONE_TABLE) prohibe otras tablas `ArchivoSoporte*`. Con `CK_ArchivoSoporte_BorradoObjeto` solo un huerfano (`ORPHAN`) puede tener la marca.
2. **Efecto en contratos con hash**: `DB_BASELINE_CONTRACT.md` NO cambia (su `.sha256` intacto). Cambian `DB_LB004D_SUPPORT_BINDING_MANIFEST.sha256` (hash de `ArchivoSoporte.sql`, de la prueba `test_lb004d_support_binding.sql` y, por deriva previa de DEUDA-001 P2, de `usp_registrar_archivo_soporte.sql` y `usp_consultar_solicitudes_revision_docente.sql`) y `DB_CULM001_D_POST_FREEZE_MANIFEST.sha256` (hash de `migrar-marcadores.json`).
3. **Prueba LB004D**: `test_lb004d_support_binding.sql` exigia 13 columnas; ahora 14 (cambio formal de diseno, no se relajo ninguna otra asercion).
4. **Consulta lee la tabla**: `uv_archivo_soporte_registro` tiene su lista de columnas congelada por `test_skills_lote15_cobertura.sql`; no se amplio la vista.
5. **Mensaje nuevo ARC_008** (soporte no huerfano). ARC_001 se reutiliza para inexistente. Semilla 91 y migracion 105 (up/down, marcadores, encadenada en la prueba de la 90).
6. `usp_consultar_soportes_huerfanos_pendientes_borrado` agregado a las exclusiones de resultset canonico de `test_contract_closure.sql` (igual que el SP de D-04). El savepoint se llama `sp_marcar_objeto_borrado` (limite de 32 caracteres).
