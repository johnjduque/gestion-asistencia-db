# DEUDA-001 P2 (BD): decisiones del orquestador

Fecha: 2026-12-05. Origen: respuesta del orquestador al informe de la fase RED.

1. **TD-007, alcance (a) + (b) + (c).** Razon: el inventario mostro que los rechazos de negocio ya llevan DBCODE por construccion, y que la brecha esta en los errores de sistema (CATCH que sobrescribe SYS_001, `THROW;` crudos) y en 10 `THROW 52xxx` con texto literal; las tres pruebas cubren las tres brechas y la sonda dinamica queda como guarda de regresion.
   - (a) `DEUDA001_P2_TD007_01`: sonda dinamica con columnas por `sys.dm_exec_describe_first_result_set_for_object`.
   - (b) `DEUDA001_P2_TD007_03` (comando) y `_04` (lectura): prefijo `DBCODE=SYS_001|` exactamente una vez. Guia: cambio centralizado en `ufn_obtener_detalle_error` (cuidando que `usp_obtener_mensaje_catalogo` ya antepone `DBCODE=SYS_001|` en su propio CATCH: no duplicar). Los SP de lectura relanzan con `THROW;` y el cambio central no los alcanza: ver RED.md.
   - (c) `DEUDA001_P2_TD007_02`: estatica sobre `sys.sql_modules`; los THROW de `test/`, `schema/security` y `schema/tables` no cuentan.
2. **TD-115: el validador rechaza nombres de perfil (solo `Perfil.codigo`).** Razon: mientras acepte nombres, nada impide reintroducirlos; el codigo es la clave estable. Prueba `DEUDA001_P2_TD115_08`. Los literales de `Perfil.codigo` en las llamadas se aceptan (clave de catalogo); no se exigen parametros por perfil.
   Mantenimiento de pruebas existentes por el cambio de contrato (solo el valor del perfil; ninguna asercion cambia; los codigos ya se aceptan hoy):
   - `test/test_culm001_a_correcciones.sql` lineas 517 y 523: `'DECANO'` a `'DE'`.
   - `test/test_perf_estudiante_mis_materias.sql` linea 134: `'ESTUDIANTE'` a `'ES'`.
   - `test/test_usp_registrar_o_actualizar_plan_estudio.sql` linea 166: `'COORDINADOR'` a `'CD'`.
   - `test/test_w1b_directorios.sql` linea 72: `'DECANO'` a `'DE'`; linea 98: `'DOCENTE,'` a `'DO,'`; linea 103: `'COORDINADOR, decano ,ADMINISTRADOR'` a `'CD, de ,AD'`. Observacion: el mensaje de `W1B_RBAC_01` ("el nombre completo del perfil debe seguir siendo valido") y el de `W1B_RBAC_06` quedan desactualizados en texto; no se tocaron por la regla de no cambiar aserciones. `'de'` (codigo en minusculas), `'DECAN'`, `'ECANO'` y `'%'` no se cambian: siguen siendo casos negativos o de codigo.
   - `test/test_consultas_transversales_hu112_hu157.sql` lineas 304, 311, 317 y 323 (`usp_validar_consulta_paginada_interno`): `'ADMINISTRADOR'` a `'AD'`.
3. **Estados de periodo por parametro.** Se aceptan `PERIODO/ESTADO_PLANEACION`, `ESTADO_ACTIVO` y `ESTADO_CERRADO` con valores `PLANEACION`, `ACTIVO`, `CERRADO` (seed 90).

## 2026-12-05: TD007_04 pasa de "prefijo DBCODE en SP de lectura" a "número nativo intacto" (orquestador)

**Problema.** La versión original exigía que un error nativo en un SP de lectura llegara al llamador como `DBCODE=SYS_001|...`.

**Por qué se cambió.** Los SP de lectura relanzan con `THROW;` (229 archivos). Cumplir esa versión obligaba a reescribir el CATCH de todos ellos, sin ganar información: `THROW;` conserva el número de error de SQL Server (por ejemplo 9820), que ya es un código estable y legible por máquina. El backend lo clasifica por `SQLException.getErrorCode()`. Esa clasificación la verifica el lado backend de TD-007.

**Ajuste.**
- Se exige que el número nativo llegue intacto al llamador: no NULL, no 0 y no un número de usuario (50000 o mayor).
- La versión anterior pasaba por convención SYS_001 un error nativo no clasificado. La nueva la sustituye por un código estable más preciso; la parte (b) para los SP de comando (TD007_03) se mantiene.
- Es una decisión de alcance tomada antes del congelamiento, no un ajuste para que una implementación pase.

## 2026-12-05: edición de la migración histórica 21 (orquestador)

**Qué se cambió.** La migración 21 se editó (perfiles `ESTUDIANTE` y `ESTUDIANTE,DOCENTE` pasan a `ES` y `ES,DO`). La razón es que `CULM001_D2_13_UP_DOWN_UP` vuelve a ejecutarla y, con el validador por código, el SP radicar fallaría con SEC_001.

**Efecto en bases existentes.** En toda base que ya tenga la 21 registrada en `MigracionAplicada`, `migrar.ps1` mostrará `MIGRAR_DERIVA 21_...` y se negará a aplicar de la 100 a la 104. Por eso el laboratorio no se actualiza por migraciones en esta ola: se recarga desde cero con `infra.ps1 datos-prueba cargar -Yes` (P5, TD-122). No hay producción desplegada.

**Precedente.** La migración 21 ya se había editado después de creada (SKILLS-BD lote 16, commit 8cca3c7).

**Pendiente.** Si más adelante una base histórica necesita actualizarse por migraciones, hay que actualizar a mano el checksum de la 21 en `MigracionAplicada`, como indica `migrar.ps1`.
