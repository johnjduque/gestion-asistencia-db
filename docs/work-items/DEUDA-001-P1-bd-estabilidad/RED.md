# DEUDA-001 P1 (BD): pruebas en rojo (fase 03)

Entorno: contenedor desechable `sql_p1_red` (SQL Server 2022, `--tmpfs`), BD desplegada con `deploy_schema.ps1` desde `develop`.
Ejecutar un `.sql`: `/c/jtmp/runsql.sh test/<archivo>.sql` (copia a `/tmp` del contenedor y corre `sqlcmd -b`).
Salida de exito `TEST_PASS:<id>`; de fallo `THROW ... 'TEST FAILED <id>'`.

| TD | Estado | Archivos | Ids |
| --- | --- | --- | --- |
| TD-085 | ROJO (estructural determinista) + carga probabilistica | `test_deuda001_p1_td085_estructura.sql`, `test_deuda001_p1_td085_carga.sql` | `DEUDA001_P1_TD085_01_CODIGO_SIN_AZAR_NO_CONTROLADO`, `_02_INDICE_UNICO_VIGENTE`, `_03_CARGA_20_GRUPOS_SIN_COLISION` |
| TD-066 | verde de entrada (deuda de prueba) | `test_culm001_c.ps1`, `test_culm001_c_migraciones.sql` | `CULM001_C_MIG_19_DOWN_HASH_SP_RESTAURADOS` |
| TD-067 | verde de entrada (deuda de prueba) | `test_cdb50_cdb46_concurrencia.ps1` | `DEUDA001_P1_TD067_CDB50_MOTOR_PARALELO_SIN_DUPLICADOS`, `_CDB46_DOS_RESOLUTORES_UN_GANADOR`, `_FIXTURE_LIMPIO` |
| TD-080 | ROJO (resultset canonico); `TD080_01` verde de entrada | `test_contract_closure.sql` | `PUBLIC_CANONICAL_RESULTSET`, `DEUDA001_P1_TD080_01` |
| TD-046 | ROJO | `test_deuda001_p1_td046_contrato_vistas.ps1` | `DEUDA001_P1_TD046_01`, `_02` |
| TD-CULM001-A-01 | ROJO | `test_deuda001_p1_a01_retiro_estado_parametro.sql` | `DEUDA001_P1_A01_01_RETIRO_USA_PARAMETRO` |
| TD-CULM001-D-04 | ROJO | `test_deuda001_p1_d04_depuracion_soportes.sql` | `DEUDA001_P1_D04_01` a `_10` |
| TD-111 | no reproducible | (sin cambios) | `CULM001_D3_13`, `LB004D_W2_ATTACH_STATE_UTC` |

Registro: `test_suite.sql` (`:r` por nombre exacto tras `test_culm001_c_realtime_audiencias.sql`) y `test_summary.ps1` (`$criticalIds`, `$culm001CIds`, runners de TD-046 y TD-067).

## TD-085 codigo de sesion unico
- Estructura (determinista): analiza `OBJECT_DEFINITION` de `usp_generar_sesiones_grupo` y `usp_precargar_sesiones_grupo_interno`. Pasa si el codigo no se arma con `LEFT/REPLACE/NEWID` o si hay control `EXISTS`/`WHILE` contra `dbo.Sesion` que compara `codigo =`.
  Comando: `/c/jtmp/runsql.sh test/test_deuda001_p1_td085_estructura.sql`
  Fallo: `Msg 57601 ... TEST FAILED: DEUDA001_P1_TD085_01 usp_generar_sesiones_grupo arma el codigo de sesion solo con NEWID() sin control de colision`.
  Controles positivos: un `WHILE EXISTS` en generar y un codigo derivado de `numero` en precargar hacen pasar la prueba (restaurados despues).
- Carga (probabilistica): 20 grupos con generar y 20 con precargar (6 franjas/dia, periodo de 112 dias). Probabilidad teorica de colision ~24 % por corrida; en 6 corridas contra develop 3 fallaron (PRE reales=0, error 3915, PRE reales=0). Un verde aislado no prueba nada; la prueba determinista es la estructural.
  Comando: `/c/jtmp/runsql.sh test/test_deuda001_p1_td085_carga.sql`
  Caracterizacion: generar crea solo ~117 sesiones por grupo (el IDENTITY de `@HorariosOrdenados` no se reinicia); se exige >=112 en GEN y 672 exactas en PRE.

## TD-066 hash del SP restaurado por el down de la migracion 19
`test_culm001_c_migraciones.sql` emite `HASH_SP|nombre|hash` (SHA2_256 sin espacios/CR/LF/TAB desde `PROCEDURE[dbo].[nombre]`) para `usp_ejecutar_cierre_masivo_periodo` y `usp_consultar_resumen_asistencia_grupo_docente_paginado`; `test_culm001_c.ps1` lo compara con el literal del down (`Get-DownLiteral`). Falla con `C-DB-60-HASH`.
Comando: `powershell -File test/test_culm001_c.ps1 -ContainerName sql_p1_red -Password <clave>`.
Verde de entrada: el codigo actual coincide. Control negativo: tras el down, un ALTER con un comentario extra rompe el hash, y los `LIKE` antiguos no lo detectaban (la prueba queda mas estricta).

## TD-067 concurrencia C-DB-46 y C-DB-50
Dos procesos `docker exec sqlcmd` con barrera por instante UTC (+7 s), fixture committed y limpiado en `finally` (marcador `DEUDA001-CONC <tag>`).
Comando: `powershell -File test/test_cdb50_cdb46_concurrencia.ps1 -ContainerName sql_p1_red -Password <clave> [-Rondas 4]`.
Verde de entrada: 4/4 corridas. Limitacion: la semilla solo tiene un coordinador resolutor, los "dos resolutores" son dos sesiones del mismo coordinador.

## TD-080
`test_contract_closure.sql`: se quitaron `usp_consultar_cambios_parametro_paginado`, `usp_consultar_parametros_paginado` y `usp_validar_carga_masiva_usuarios` de las excepciones de `PUBLIC_CANONICAL_RESULTSET` (3 apariciones) y se agrego `DEUDA001_P1_TD080_01` (el SP no debe existir).
Comando: `/c/jtmp/runsql.sh test/test_contract_closure.sql`
Fallo: `Msg 52009 ... TEST FAILED: PUBLIC_CANONICAL_RESULTSET usp_consultar_cambios_parametro_paginado describe_error=11520: The metadata could not be determined because statement 'EXEC sys.sp_set_session_context ...`.
`TD080_01` verde de entrada: la migracion 44 ya retiro `usp_validar_carga_masiva_usuarios`.

## TD-046
Prueba de archivos (sin contenedor): `powershell -File test/test_deuda001_p1_td046_contrato_vistas.ps1`. Exige en `DB_BASELINE_CONTRACT.md` una linea `` `uv_x`: `` seguida de viñetas `` - `col` `` en el orden del SELECT de la vista.
Fallo: `TEST FAILED: DEUDA001_P1_TD046_01 el contrato no documenta la vista uv_usuario` y `..._02 ... uv_estudiante_identidad`.

## TD-CULM001-A-01
Cambia `MATRICULA/ESTADO_RETIRADA` a otro codigo (transaccion revertida) y llama a `usp_retirar_estudiante_grupo`.
Comando: `/c/jtmp/runsql.sh test/test_deuda001_p1_a01_retiro_estado_parametro.sql`
Fallo: `Msg 57899 ... TEST FAILED: DEUDA001_P1_A01_01 el retiro debe dejar la matricula en el estado del parametro MATRICULA/ESTADO_RETIRADA (no en el literal I)`.
Validado: con el SP parcheado en el contenedor la prueba pasa.

## TD-CULM001-D-04
Diez pruebas: parametros, SP sin literales DRAFT/ORPHAN, vencidos a 6/7/8 dias con referencia fija 2026-12-01T12:00:00, referencia NULL, `@maximoRegistros` 0/1001/-1 (THROW 51000 `DBCODE=GEN_002`), plazo por parametro, ARC_007, inexistente, marcar idempotente, marcar con referencia NULL.
Comando: `/c/jtmp/runsql.sh test/test_deuda001_p1_d04_depuracion_soportes.sql`
Fallo: `Msg 57901 ... TEST FAILED: DEUDA001_P1_D04_01 falta el parametro ARCHIVO/ESTADO_HUERFANO = ORPHAN (STRING)`.
Validado con una implementacion scratch: los 10 pasan.
Contrato: el rechazo se lee con `INSERT...EXEC`, asi que el SP no debe hacer ROLLBACK al rechazar; para inexistente se acepta ARC_001 o ARC_006; ARC_007 es codigo nuevo.

## TD-111 inestabilidad de CULM001_D3_13 y LB004D_W2_ATTACH_STATE_UTC
No reproducible: 40/40 en secuencial y 40/40 bajo carga de CPU (4 sesiones quemadoras). No se cambio nada.
- `LB004D_W2_ATTACH_STATE_UTC`: usa ventanas t0-2s y t1+2s con `SYSUTCDATETIME` capturado en la propia prueba; no compara contra un instante fijo. Causa posible externa: busca `@req2` por la justificacion `'Con soporte QA'`, sensible a residuos en una BD compartida.
- `CULM001_D3_13`: no compara relojes; `tamanoPagina = 100` con 19 editables y depende de metadatos del Catalogo (`TOLERANCIA_MINUTOS` unidad `minutos`, rango 0-60). Causa posible: datos del laboratorio o sincronizacion externa.
