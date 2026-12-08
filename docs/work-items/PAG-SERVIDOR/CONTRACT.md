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

## Lote 3 (migración 109)

| Pantalla | SP nuevo | Filtros | Perfiles |
|---|---|---|---|
| Admin → Facultades | `usp_consultar_facultades_resumen_paginado` | `@busqueda` (facultad, decano), `@estaActiva` | AD |
| Admin → Decanos; Inicio admin | `usp_consultar_decanos_paginado` | `@busqueda` (nombres, apellidos, facultad, documento), `@estaActivo` | AD |
| Decano → Áreas | `usp_consultar_areas_paginado` | `@busqueda` (código, nombre) | AD, DE, CD |

Mismas columnas y orden que las listas completas (`uv_facultad_resumen`, `uv_decano`, `uv_area`) más `totalRegistros`. Validan con
`usp_validar_consulta_paginada_sin_contexto_interno` (no leen `uv_auth_*`), por eso se pueden describir con
`sp_describe_first_result_set`. Pruebas: `test/test_pag_servidor_lote3.sql` (`PAG3_S01..S07`). Base de la rama: `develop` con la 108.

La migración 109 reaplica `uv_decano_identidad` y `uv_decano` con su definición vigente de `schema/views/`: las columnas de nombres
separados, `correo` y `TipoIdentificacion` se agregaron en `schema/` sin migración, y una BD creada solo con migraciones (prueba
`VAL_MDET_06`) no las tenía. La down no las revierte (es la definición que usa el backend).

## Lote 4 (migración 110)

| Pantalla | SP nuevo | Filtros | Perfiles |
|---|---|---|---|
| Admin, Decano y Coordinador → Períodos | `usp_consultar_periodos_academicos_consulta_paginado` | `@busqueda` (código, nombre), `@estado` (PLANEACION, ACTIVO, CERRADO) | AD, DE, CD |
| Admin → Cierre masivo (historial) | `usp_consultar_historial_cierres_masivos_paginado` | — | AD |

Períodos: mismas columnas que `uv_periodo_academico` más `totalRegistros`, de la más reciente a la más antigua (`fechaInicio DESC`, id).
Historial: los mismos eventos que leía el backend con SQL propio (`AuditoriaEvento`, acción `CIERRE_MASIVO_PERIODO`, resultado
`SUCCESS`, metadato `procesados`), con el período nombrado por `uv_periodo_academico`, del más reciente al más antiguo. Validan con
`usp_validar_consulta_paginada_sin_contexto_interno`. Pruebas: `test/test_pag_servidor_lote4.sql` (`PAG4_S01..S05`; el historial
se prueba dentro de una transacción revertida). Base de la rama: `feat/pag-servidor-lote3` (la 110 va después de la 109).

Fuera del lote: los festivos se paginan en la consulta del backend (`FESTIVOS/MAXIMO_POR_ANIO` filas por año) y la lista de
plantillas es un catálogo fijo de pocas filas.

## Lote 6 (migración 111)

Decisión de John (2026-12-07): la toma de asistencia del docente pagina en el servidor, con los filtros y las acciones también en el
servidor.

| Pantalla | SP nuevo | Filtros / parámetros | Perfiles |
|---|---|---|---|
| Docente → Toma de asistencia | `usp_consultar_asistencias_toma_filtrada_paginado` | `@filtroEstado` (TODOS, AN, SJC, EX, SIN, POR_VALIDAR), `@busqueda` (nombre) | DOCENTE titular |
| Docente → Toma de asistencia (acciones masivas) | `usp_marcar_asistencias_toma_masivo` | `@accion` (PRESENTES, FALTANTES) | DOCENTE titular |
| Docente → Resumen de la sesión (matriz estudiante × toma) | `usp_consultar_resumen_tomas_sesion_paginado` | `@busqueda` (nombre) | DOCENTE titular |
| Docente → Detalle de la sesión | `usp_consultar_registros_sesion_paginado` | `@busqueda` (nombre o documento) | DOCENTE titular |

Toma filtrada: matrículas activas con su detalle en la toma (mismas validaciones que `usp_consultar_asistencias_toma_paginado`), más
`esFaltante` (sin registro o SJC, la regla de `uv_faltantes_toma`) y `fueMarcadoAlCerrar`, y en cada fila los conteos de TODA la toma
(`totalEstudiantes`, `totalPresentes`, `totalAusentes`, `totalExcusas`, `totalSinRegistro`, `totalMarcadosAlCerrar`). Una página sin
filas devuelve una fila con `idEstudiante` NULL que solo lleva los conteos (`totalRegistros` = 0).
Acción masiva: comando con la tupla canónica + `idToma`, `idSesion`, `idGrupo`, `totalRegistros` (estudiantes cambiados), con las
reglas de `usp_registrar_asistencias_toma` (titularidad, ventana al escribir y al confirmar, registro manual, éxito `TOM_010`); los
estudiantes se eligen con la toma bloqueada. PRESENTES respeta las excusas; FALTANTES solo marca a quien no tiene registro.
Resumen: las columnas de `usp_consultar_resumen_tomas_sesion` más `estadosTomasJson` (`[{"idToma","codigo"}]` en orden de toma,
`codigo` NULL sin registro) y `totalRegistros`; los minutos nunca llegan en NULL (sin asistencia en la sesión: 0 minutos
clasificados, toda la sesión sin registro y `NO_DISPONIBLE`). Detalle: `idEstudiante`, `documento`, `nombreCompleto`, `codigoRazonCausa` (último
detalle de la sesión por `fechaRegistroUtc`) y `totalRegistros`.
Validación compartida del resumen y el detalle: `usp_validar_consulta_sesion_docente_paginada_interno` (titularidad, `PAG_001`,
desplazamiento y patrón de búsqueda; SonarCloud: duplicación en código nuevo <= 3 %).
Pruebas: `test/test_pag_servidor_lote6.sql` (`PAG6_S01..S10`; todo lo que escribe va en una transacción revertida). Base de la rama:
`feat/pag-servidor-lote4` (el lote 5 no tiene cambios de BD; la 111 va después de la 110).
