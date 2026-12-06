# CONTRACT — PAG-SERVIDOR: todas las tablas paginan y filtran en el servidor

## Origen y decisión

- Pedido del equipo y del asesor (2026-12-06): todos los filtros y paginados se hacen en el backend/BD, no en el navegador.
- Auditoría: `informes/AUDITORIA_FILTROS_PAGINACION_UTC_2026-12-06.md` (carpeta del proyecto), tabla 2.2 con 23 pantallas.
- Decisión de John (2026-12-06): pasar **todas** las tablas al servidor, en lotes (una rama y un PR por repositorio y lote).
- Regla común: SP `*_paginado` con `@numeroPagina`/`@tamanoPagina` (validados por `usp_validar_consulta_paginada_interno`,
  `PAG_001`), filtros de la pantalla como parámetros, búsqueda sin tildes ni mayúsculas con comodines escapados, orden estable
  (desempate por id) y `totalRegistros` (`COUNT(*) OVER()`). Los SP de lista anteriores no cambian (otros consumidores).

## Lote 1 (migración 108)

| Pantalla | SP nuevo | Filtros |
|---|---|---|
| Docente → Mis grupos; Inicio docente | `usp_consultar_grupos_docente_paginado` | `@busqueda` (asignatura, grupo, códigos), `@idTipoPrograma`, `@idGrupo` (abrir un grupo propio por id) |
| Estudiante → Mis materias | `usp_consultar_materias_estudiante_paginado` | `@busqueda` (asignatura, código, grupo, docente) |

Detalle de columnas en `docs/arquitectura/DOCUMENTACION_PROCEDIMIENTOS_PUBLICOS.md` (addendum PAG-SERVIDOR lote 1).
Pruebas: `test/test_pag_servidor_lote1.sql` (paridad con la lista anterior, página y total, búsqueda sin tildes, nivel,
rechazos y permisos). Base de la rama: `feat/utc-zona-sesiones-futuras` (la 108 va después de la 107).
