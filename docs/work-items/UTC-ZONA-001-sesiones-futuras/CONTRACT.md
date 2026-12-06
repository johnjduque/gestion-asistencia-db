# UTC-ZONA-001: hora local y zona de las sesiones futuras

**Fecha:** 2026-12-06 · **Pedido por:** John (decisión en el hilo "Auditar filtros, paginación y UTC") · **Repos:** BD, backend y frontend.

## Origen

El asesor compartió un video sobre el manejo de la hora. Sus reglas:

1. Lo que **ya pasó** se guarda como un instante en UTC y cada usuario lo ve en su zona. La zona es presentación, no es el dato.
2. Hay que detectar las horas que se repiten o que no existen por el cambio de horario de verano.
3. Para un evento **futuro con lugar**, el instante UTC solo no basta: se guarda la **hora local** y el **nombre** de la zona
   (`America/Bogota`), no el desfase (`-05:00`), porque los gobiernos cambian las reglas y la base de reglas (tzdata) se
   actualiza varias veces al año.

La auditoría del 2026-12-06 (`informes/AUDITORIA_FILTROS_PAGINACION_UTC_2026-12-06.md` en la carpeta del proyecto) encontró
que las reglas 1 y 2 ya se cumplían, pero no la 3: las sesiones del semestre se precalculan a UTC al generarlas y
`dbo.Sesion` no guarda con qué hora local y zona se programaron.

## Decisión

- La zona de una sesión es la del **lugar**: la institución (`TIEMPO/ZONA_HORARIA_IANA` = `America/Bogota` y su nombre de
  SQL Server `TIEMPO/ZONA_HORARIA_SQLSERVER` = `SA Pacific Standard Time`).
- `dbo.Sesion` (congelada, DB-GP-001) **no se altera**. La hora local y la zona van en la tabla nueva `dbo.SesionHorarioLocal`
  (1 a 0..1 con `Sesion`).
- Un job diario del backend ejecuta `dbo.usp_recalcular_sesiones_futuras_zona`:
  1. captura la hora local de las sesiones futuras nuevas (o reprogramadas por otro flujo) con la zona vigente;
  2. vuelve a convertir esa hora local a UTC con las reglas actuales de la zona guardada y, si el instante cambió,
     actualiza `dbo.Sesion`.
- Solo se tocan sesiones futuras, con `procedenciaTemporal` en UTC (las v1 sin zona son ambiguas y se dejan igual),
  no canceladas y sin tomas ni asistencias. Si la hora local cae en un salto de reloj, la sesión no se mueve.
- No cambian los SP congelados de creación, actualización ni generación de sesiones. La captura la hace el job, así que una
  sesión creada hoy queda con su hora local a más tardar en la siguiente pasada (antes de cualquier cambio de reglas, que se
  anuncia con meses de anticipación).

## Análisis de impacto (skill `consistencia-tablas`)

| Aspecto | Impacto |
|---|---|
| Tablas | Tabla nueva `dbo.SesionHorarioLocal` con FK a `dbo.Sesion`. Ninguna tabla existente cambia. No hay SP que borre sesiones, así que la FK no bloquea ningún flujo. |
| Vistas | Vista interna nueva `dbo.uv_sesion_horario_local` (DENY SELECT al rol runtime). Ninguna vista existente cambia. |
| Procedimientos | SP nuevo `dbo.usp_recalcular_sesiones_futuras_zona`. Escribe `dbo.Sesion.fechaHoraInicio/fechaHoraFin` reafirmando `procedenciaTemporal` (lo exige `tr_Sesion_procedencia_temporal`). Ningún SP existente cambia. |
| Seguridad | EXECUTE del SP al rol runtime; DENY INSERT/UPDATE/DELETE sobre la tabla y DENY SELECT sobre la vista. |
| Semillas | Sin cambios: usa los parámetros `TIEMPO/ZONA_HORARIA_IANA` y `TIEMPO/ZONA_HORARIA_SQLSERVER` ya sembrados. Sin mensajes nuevos (`GEN_001` y `SYS_001` existentes). |
| Pruebas | `test/test_usp_recalcular_sesiones_futuras_zona.sql` (9 escenarios) y la lista de vistas internas de `test/test_skills_lote16_correcciones.sql`. |
| Backend | Job diario `RecalculoSesionesFuturasZonaScheduler` (rama `feat/utc-zona-sesiones-futuras`). |

## Migración

`migrations/107_utc_zona_sesiones_futuras_up.sql` / `_down.sql`, idempotentes. Marcadores en `scripts/migrar-marcadores.json`.
El down borra la tabla (se pierde la hora local capturada; `dbo.Sesion` conserva sus instantes UTC).

## Validación local (2026-12-06, misma secuencia que el CI: deploy, migrar Detectar/Baseline/Estado, fixture LB-004D, test_summary)

- `migrar.ps1 -Modo Detectar`: 107 detectadas, 0 ausentes, 0 parciales; `Estado`: pendientes=0, deriva=0.
- `test_summary.ps1`: 1380 pruebas; la única que falló (`SKBD_MIG90_UP_DOWN_UP`, la 107 debe ser copia literal de `schema/`)
  se corrigió y se repitió sola en verde.
- Pruebas de soporte ajustadas: `test_contract_closure.sql` (el job devuelve un resultset de datos, como los demás jobs E1),
  `test_skills_bd_migracion_90.sql` (aplica la 107 encima de la 105 y la revierte antes del down de la 90),
  `test_skills_lote16_correcciones.sql` (vista interna nueva) y el manifiesto `DB_CULM001_D_POST_FREEZE_MANIFEST.sha256`
  (hash de `scripts/migrar-marcadores.json`).
