-- SKILLS-BD (integracion 2026-12-02, SK-05): migracion 90 (recompilar objetos de los lotes 2 a 16) up -> down -> up. Lo ejecuta
-- test/test_skills_bd_migracion_90.ps1 con sqlcmd y la variable MIGDIR. Parte de una BD ya desplegada desde schema/ (deploy_schema.ps1).
-- Todo ocurre dentro de UNA transaccion que se revierte al final.
--   SKBD_MIG90_UP1_OK       el up (seguido de la 91, que schema/ ya incluye) sobre la base desplegada no cambia ninguna definicion (texto identico a schema/) y deja las 32 vistas
--                           internas con DENY SELECT (sin GRANT) para rol_asistencias_runtime
--   SKBD_MIG90_DOWN_OK      el down borra las 32 vistas, devuelve los SP a develop (resumen del estudiante por dbo.Estudiante), ningun modulo
--                           llama a un usp_internal_* ni depende de una vista borrada
--   SKBD_MIG90_UP2_OK       up -> up desde el down: mismas definiciones (por nombre) y mismos permisos del runtime que al principio
--   SKBD_MIG90_ROLLBACK_OK  la transaccion se revirtio
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT OFF;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID('tempdb..#vistas90') IS NOT NULL DROP TABLE #vistas90;
CREATE TABLE #vistas90 (nombre SYSNAME COLLATE DATABASE_DEFAULT PRIMARY KEY);
INSERT INTO #vistas90 (nombre) VALUES
    (N'uv_administrador_registro'), (N'uv_archivo_soporte_registro'), (N'uv_asignatura_registro'), (N'uv_asistencia_registro'),
    (N'uv_aviso_falta_sesion'), (N'uv_aviso_sesion_sin_toma'), (N'uv_decano_rol'), (N'uv_detalle_asistencia_registro'),
    (N'uv_estado_notificacion'), (N'uv_estudiante_grupo_registro'), (N'uv_estudiante_programa_registro'), (N'uv_estudiante_programa_semestre'),
    (N'uv_evaluacion_alerta_grupo'), (N'uv_facultad_registro'), (N'uv_grupo_registro'), (N'uv_horario_registro'),
    (N'uv_notificacion_saliente'), (N'uv_parametro_edicion_registro'), (N'uv_parametro_registro'), (N'uv_periodo_academico_fechas'),
    (N'uv_programa_registro'), (N'uv_receso_academico_registro'), (N'uv_revision_cancelacion_registro'), (N'uv_sesion_cancelacion'),
    (N'uv_sesion_procedencia_clasificacion_registro'), (N'uv_sesion_registro'), (N'uv_sincronizacion_parametro_externo_registro'),
    (N'uv_solicitud_revision_asistencia_registro'), (N'uv_solicitud_sesion_registro'), (N'uv_token_matricula_grupo_registro'),
    (N'uv_token_verificacion_correo'), (N'uv_toma_asistencia_registro');
-- Huella por nombre (las vistas cambian de object_id al borrarse y recrearse) y permisos del rol de runtime por objeto.
IF OBJECT_ID('tempdb..#huella90') IS NOT NULL DROP TABLE #huella90;
SELECT nombre = o.name COLLATE DATABASE_DEFAULT, huella = HASHBYTES('SHA2_256', sm.definition)
INTO #huella90
FROM sys.sql_modules sm INNER JOIN sys.objects o ON o.object_id = sm.object_id
WHERE o.schema_id = SCHEMA_ID(N'dbo');
IF OBJECT_ID('tempdb..#permisos90') IS NOT NULL DROP TABLE #permisos90;
SELECT nombre = o.name COLLATE DATABASE_DEFAULT, permiso = p.permission_name COLLATE DATABASE_DEFAULT, estado = p.state_desc COLLATE DATABASE_DEFAULT
INTO #permisos90
FROM sys.database_permissions p INNER JOIN sys.objects o ON o.object_id = p.major_id
WHERE p.class = 1 AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime');
GO
IF (SELECT COUNT(*) FROM #vistas90 v WHERE OBJECT_ID(N'dbo.' + v.nombre, N'V') IS NOT NULL) <> 32
   OR (SELECT COUNT(*) FROM #permisos90 p INNER JOIN #vistas90 v ON v.nombre = p.nombre WHERE p.permiso = N'SELECT' AND p.estado = N'DENY') <> 32
    THROW 59900, 'TEST FAILED: SKBD_MIG90 la base inicial no es un despliegue de schema/ con las 32 vistas internas negadas al runtime.', 1;
GO
BEGIN TRANSACTION;
GO
:r $(MIGDIR)/90_skills_bd_recompilar_objetos_up.sql
GO
-- E2E H-47: schema/ ya incluye la 91 (plazo del reclamo); la 90 deja esos 6 objetos como estaban antes, asi que se aplica la 91 encima.
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_up.sql
GO
-- E2E H-32/H-33: schema/ tambien incluye la 92 (grupos con periodo y filtro por caracter); se aplica encima de la 91.
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_up.sql
GO
-- E2E Medias 2: schema/ ya incluye la 93 (alertas de perdida); la 90 deja usp_consultar_alertas_estudiante como antes, asi que se aplica la 93 encima.
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_up.sql
GO
-- E2E decisiones de negocio: schema/ tambien incluye la 94 (cancelados por inasistencia, materias con estado, reapertura de revisiones); se aplica encima de la 93.
:r $(MIGDIR)/94_e2e_decisiones_negocio_up.sql
GO
-- E2E texto INP (H-29): schema/ tambien incluye la 95 (mensajes del plan con 'INP (año de vigencia)'); se aplica encima de la 94.
:r $(MIGDIR)/95_e2e_texto_inp_up.sql
GO
-- TD-093: schema/ tambien incluye la 96 (unicidad de personas y roles en altas de decano y coordinador); se aplica encima de la 95.
:r $(MIGDIR)/96_td093_unicidad_altas_up.sql
GO
-- DEUDA-001 P1: schema/ tambien incluye la 97 (codigo de sesion y retiro), la 98 (depuracion de soportes) y la 99 (consultas describibles); se aplican encima de la 96.
:r $(MIGDIR)/97_deuda001_p1_codigo_sesion_retiro_up.sql
GO
:r $(MIGDIR)/98_deuda001_p1_depuracion_soportes_up.sql
GO
:r $(MIGDIR)/99_deuda001_p1_consultas_describibles_up.sql
GO
-- DEUDA-001 P2: schema/ tambien incluye la 100 (semillas), la 101 (estados de periodo), la 102 (THROW con DBCODE), la 103 (prefijo SYS_001) y la 104 (RBAC por codigo); se aplican encima de la 99.
:r $(MIGDIR)/100_deuda001_p2_semillas_up.sql
GO
:r $(MIGDIR)/101_deuda001_p2_estados_periodo_up.sql
GO
:r $(MIGDIR)/102_deuda001_p2_throw_con_dbcode_up.sql
GO
:r $(MIGDIR)/103_deuda001_p2_prefijo_error_sistema_up.sql
GO
:r $(MIGDIR)/104_deuda001_p2_rbac_por_codigo_up.sql
GO
-- DEUDA-002 C: schema/ tambien incluye la 105 (reintento por BD del borrado de objetos de soportes huerfanos); se aplica encima de la 104.
:r $(MIGDIR)/105_deuda002_c_td130_borrado_objeto_up.sql
GO
-- UTC-ZONA-001: schema/ tambien incluye la 107 (hora local y zona IANA de sesiones futuras); se aplica encima de la 105.
:r $(MIGDIR)/107_utc_zona_sesiones_futuras_up.sql
GO
-- PAG-SERVIDOR lote 1: schema/ tambien incluye la 108 (consultas paginadas); se aplica encima de la 107.
:r $(MIGDIR)/108_pag_servidor_lote1_up.sql
GO
-- PAG-SERVIDOR lote 3: schema/ tambien incluye la 109; se aplica encima de la 108.
:r $(MIGDIR)/109_pag_servidor_lote3_up.sql
GO
-- PAG-SERVIDOR lote 4: schema/ tambien incluye la 110; se aplica encima de la 109.
:r $(MIGDIR)/110_pag_servidor_lote4_up.sql
GO
-- PAG-SERVIDOR lote 6: schema/ tambien incluye la 111; se aplica encima de la 110.
:r $(MIGDIR)/111_pag_servidor_lote6_up.sql
GO
-- E2E P1: schema/ tambien incluye la 112 (integridad de administracion y decanatura) y la 113 (alternar plan); se aplican encima de la 111.
:r $(MIGDIR)/112_p1_e2e_integridad_up.sql
GO
:r $(MIGDIR)/113_p1_alternar_estado_plan_up.sql
GO
-- E2E P2: schema/ tambien incluye las 116 a 119 (sesiones, tomas, reclamos, revisiones y resumen); se aplican encima de la 111.
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_up.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_up.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_up.sql
GO
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_up.sql
GO
-- E2E P3: schema/ tambien incluye la 120 a la 123; se aplican encima de la 111.
:r $(MIGDIR)/120_e2e_p3_ambito_coordinador_retiro_up.sql
GO
:r $(MIGDIR)/121_e2e_p3_indicadores_nombres_aviso_up.sql
GO
:r $(MIGDIR)/122_e2e_p3_auditoria_periodos_censo_up.sql
GO
:r $(MIGDIR)/123_e2e_p3_facultades_decano_up.sql
GO
-- P4 (identidad): schema/ tambien incluye la 124, la 125 y la 126; se aplican encima de la 111.
:r $(MIGDIR)/124_ident_reenvio_espera_up.sql
GO
:r $(MIGDIR)/125_ident_token_idempotente_up.sql
GO
:r $(MIGDIR)/126_ident_tipos_aviso_parametros_up.sql
GO
-- Decision 10B parte 1: schema/ tambien incluye la 128 y la 129 (sin ISNULL, COALESCE ni IIF); se aplican encima de la 111.
:r $(MIGDIR)/128_sin_isnull_funciones_vistas_up.sql
GO
:r $(MIGDIR)/129_sin_isnull_procedimientos_up.sql
GO
-- A1 Reglas (130 a 134): schema/ las incluye; la 90 deja esos objetos como antes, asi que se aplican encima de la 129.
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_up.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_up.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_up.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_up.sql
GO
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_up.sql
GO
-- E2E A2: schema/ tambien incluye la 135 (estado del coordinador en el listado del decano); se aplica encima de la 129.
:r $(MIGDIR)/135_e2e_a2_estado_coordinador_up.sql
GO
-- TD-006: schema/ tambien incluye la 140 a 142 (numero de identificacion como texto); se aplican encima de la 129.
:r $(MIGDIR)/140_td006_identificacion_texto_up.sql
GO
:r $(MIGDIR)/141_td006_identificacion_texto_escrituras_up.sql
GO
:r $(MIGDIR)/142_td006_identificacion_texto_consultas_up.sql
GO
-- Decision 10B parte 2: schema/ tambien incluye la 143 y la 144 (sin ISNULL, COALESCE ni IIF); se aplican encima de la 135.
:r $(MIGDIR)/143_sin_isnull_vistas_parte2_up.sql
GO
:r $(MIGDIR)/144_sin_isnull_procedimientos_parte2_up.sql
GO
:r $(MIGDIR)/145_td006_identificacion_texto_directorio_decano_up.sql
GO
-- TD-006B: schema/ tambien incluye la 146 (numero de identificacion por tipo); se aplica encima de la 145.
:r $(MIGDIR)/146_td006b_identificacion_por_tipo_up.sql
GO
-- N-13: schema/ tambien incluye la 147 (documento del estudiante en revisiones); se aplica encima de la 146.
:r $(MIGDIR)/147_n13_revisiones_documento_estudiante_up.sql
GO
-- N-04: schema/ tambien incluye la 149 (grupos del docente solo del periodo vigente); se aplica encima de la 147.
:r $(MIGDIR)/149_n04_grupos_docente_periodo_vigente_up.sql
GO
-- TD-130: schema/ tambien incluye la 152 (permisos de la depuracion de soportes); la 98 y la 105 recrean esos SP sin permisos.
:r $(MIGDIR)/152_permisos_depuracion_soportes_up.sql
GO
IF EXISTS (SELECT 1 FROM #huella90 h
           FULL JOIN (SELECT nombre = o.name COLLATE DATABASE_DEFAULT, huella = HASHBYTES('SHA2_256', sm.definition)
                      FROM sys.sql_modules sm INNER JOIN sys.objects o ON o.object_id = sm.object_id WHERE o.schema_id = SCHEMA_ID(N'dbo')) a
             ON a.nombre = h.nombre
           WHERE h.nombre IS NULL OR a.nombre IS NULL OR a.huella <> h.huella)
    THROW 59901, 'TEST FAILED: SKBD_MIG90 el up sobre la base desplegada cambio alguna definicion (debe ser copia literal de schema/).', 1;
IF EXISTS (SELECT 1 FROM #vistas90 v
           WHERE NOT EXISTS (SELECT 1 FROM sys.database_permissions p
                             WHERE p.class = 1 AND p.major_id = OBJECT_ID(N'dbo.' + v.nombre) AND p.permission_name = N'SELECT'
                               AND p.state_desc = N'DENY' AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime'))
              OR EXISTS (SELECT 1 FROM sys.database_permissions p
                         WHERE p.class = 1 AND p.major_id = OBJECT_ID(N'dbo.' + v.nombre) AND p.state_desc LIKE N'GRANT%'
                           AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')))
    THROW 59902, 'TEST FAILED: SKBD_MIG90 el up no dejo DENY SELECT (sin GRANT) en las 32 vistas internas.', 1;
PRINT 'SKBD_MIG90_UP1_OK';
GO
-- N-04 (149): primero la 149.
:r $(MIGDIR)/149_n04_grupos_docente_periodo_vigente_down.sql
GO
-- N-13 (147): luego la 147.
:r $(MIGDIR)/147_n13_revisiones_documento_estudiante_down.sql
GO
-- TD-006B (146): primero la 146.
:r $(MIGDIR)/146_td006b_identificacion_por_tipo_down.sql
GO
-- TD-006 (145): primero la 145.
:r $(MIGDIR)/145_td006_identificacion_texto_directorio_decano_down.sql
GO
-- Decision 10B parte 2: primero la 144 y la 143.
:r $(MIGDIR)/144_sin_isnull_procedimientos_parte2_down.sql
GO
:r $(MIGDIR)/143_sin_isnull_vistas_parte2_down.sql
GO
-- TD-006: primero la 142, la 141 y la 140.
:r $(MIGDIR)/142_td006_identificacion_texto_consultas_down.sql
GO
:r $(MIGDIR)/141_td006_identificacion_texto_escrituras_down.sql
GO
:r $(MIGDIR)/140_td006_identificacion_texto_down.sql
GO
-- E2E A2: primero la 135.
:r $(MIGDIR)/135_e2e_a2_estado_coordinador_down.sql
GO
-- A1 Reglas: primero la 134 a la 130.
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_down.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_down.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_down.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_down.sql
GO
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_down.sql
GO
-- Decision 10B parte 1: primero la 129 y la 128.
:r $(MIGDIR)/129_sin_isnull_procedimientos_down.sql
GO
:r $(MIGDIR)/128_sin_isnull_funciones_vistas_down.sql
GO
-- P4 (identidad): primero la 126, la 125 y la 124 (sus objetos leen vistas que borra el down de la 90).
:r $(MIGDIR)/126_ident_tipos_aviso_parametros_down.sql
GO
:r $(MIGDIR)/125_ident_token_idempotente_down.sql
GO
:r $(MIGDIR)/124_ident_reenvio_espera_down.sql
GO
-- E2E P3: primero la 123, la 122, la 121 y la 120.
:r $(MIGDIR)/123_e2e_p3_facultades_decano_down.sql
GO
:r $(MIGDIR)/122_e2e_p3_auditoria_periodos_censo_down.sql
GO
:r $(MIGDIR)/121_e2e_p3_indicadores_nombres_aviso_down.sql
GO
:r $(MIGDIR)/120_e2e_p3_ambito_coordinador_retiro_down.sql
GO
-- E2E P2: primero las 119 a 116.
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_down.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_down.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_down.sql
GO
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_down.sql
GO
-- E2E P1: primero la 113 y la 112.
:r $(MIGDIR)/113_p1_alternar_estado_plan_down.sql
GO
:r $(MIGDIR)/112_p1_e2e_integridad_down.sql
GO
-- PAG-SERVIDOR lote 6: primero la 111.
:r $(MIGDIR)/111_pag_servidor_lote6_down.sql
GO
-- PAG-SERVIDOR lote 4: primero la 110.
:r $(MIGDIR)/110_pag_servidor_lote4_down.sql
GO
-- PAG-SERVIDOR lote 3: primero la 109.
:r $(MIGDIR)/109_pag_servidor_lote3_down.sql
GO
-- PAG-SERVIDOR lote 1: primero la 108.
:r $(MIGDIR)/108_pag_servidor_lote1_down.sql
GO
-- UTC-ZONA-001: primero la 107 (su SP lee vistas que borra el down de la 90).
:r $(MIGDIR)/107_utc_zona_sesiones_futuras_down.sql
GO
-- DEUDA-002 C: primero la 105.
:r $(MIGDIR)/105_deuda002_c_td130_borrado_objeto_down.sql
GO
-- DEUDA-001 P2: primero la 104, la 103, la 102, la 101 y la 100.
:r $(MIGDIR)/104_deuda001_p2_rbac_por_codigo_down.sql
GO
:r $(MIGDIR)/103_deuda001_p2_prefijo_error_sistema_down.sql
GO
:r $(MIGDIR)/102_deuda001_p2_throw_con_dbcode_down.sql
GO
:r $(MIGDIR)/101_deuda001_p2_estados_periodo_down.sql
GO
:r $(MIGDIR)/100_deuda001_p2_semillas_down.sql
GO
-- El down se aplica en orden inverso: primero la 99, la 98 y la 97 (DEUDA-001 P1), luego la 96, luego la 95, la 94, la 93, la 92, la 91 y al final la 90.
:r $(MIGDIR)/99_deuda001_p1_consultas_describibles_down.sql
GO
:r $(MIGDIR)/98_deuda001_p1_depuracion_soportes_down.sql
GO
:r $(MIGDIR)/97_deuda001_p1_codigo_sesion_retiro_down.sql
GO
:r $(MIGDIR)/96_td093_unicidad_altas_down.sql
GO
:r $(MIGDIR)/95_e2e_texto_inp_down.sql
GO
:r $(MIGDIR)/94_e2e_decisiones_negocio_down.sql
GO
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_down.sql
GO
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_down.sql
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_down.sql
GO
:r $(MIGDIR)/90_skills_bd_recompilar_objetos_down.sql
GO
IF EXISTS (SELECT 1 FROM #vistas90 v WHERE OBJECT_ID(N'dbo.' + v.nombre) IS NOT NULL)
    THROW 59903, 'TEST FAILED: SKBD_MIG90 el down no borro las vistas internas.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) NOT LIKE N'%INNER JOIN dbo.Estudiante e ON e.id = r.idEstudiante%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_consultar_resumen_asistencia_estudiante')) NOT LIKE N'%horasPeriodo                   = r.horasPeriodo%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_crear_asignatura')) LIKE N'%SKILLS-BD integracion (SK-06%'
   OR OBJECT_ID(N'dbo.usp_cerrar_toma_interno', N'P') IS NULL
    THROW 59904, 'TEST FAILED: SKBD_MIG90 el down no devolvio los SP de develop (con H-16 y los nombres de la 89).', 1;
-- Llamadas reales (dependencias), no texto: un comentario de develop parte un nombre viejo en dos lineas y la 89 tampoco lo toca.
IF EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d WHERE d.referenced_entity_name LIKE N'usp[_]internal[_]%')
    THROW 59905, 'TEST FAILED: SKBD_MIG90 tras el down hay modulos que llaman a nombres usp_internal_* retirados por la 89.', 1;
IF EXISTS (SELECT 1 FROM sys.sql_expression_dependencies d INNER JOIN #vistas90 v ON v.nombre = d.referenced_entity_name COLLATE DATABASE_DEFAULT)
    THROW 59906, 'TEST FAILED: SKBD_MIG90 tras el down hay modulos que dependen de una vista borrada.', 1;
PRINT 'SKBD_MIG90_DOWN_OK';
GO
:r $(MIGDIR)/90_skills_bd_recompilar_objetos_up.sql
GO
:r $(MIGDIR)/90_skills_bd_recompilar_objetos_up.sql
GO
:r $(MIGDIR)/91_e2e_h47_plazo_reclamo_up.sql
GO
-- E2E H-32/H-33: schema/ tambien incluye la 92 (grupos con periodo y filtro por caracter); se aplica encima de la 91.
:r $(MIGDIR)/92_e2e_h32_h33_grupos_periodo_caracter_up.sql
GO
-- E2E Medias 2: schema/ ya incluye la 93 (alertas de perdida); la 90 deja usp_consultar_alertas_estudiante como antes, asi que se aplica la 93 encima.
:r $(MIGDIR)/93_e2e_medias2_alertas_padron_up.sql
GO
-- E2E decisiones de negocio: schema/ tambien incluye la 94 (cancelados por inasistencia, materias con estado, reapertura de revisiones); se aplica encima de la 93.
:r $(MIGDIR)/94_e2e_decisiones_negocio_up.sql
GO
-- E2E texto INP (H-29): schema/ tambien incluye la 95 (mensajes del plan con 'INP (año de vigencia)'); se aplica encima de la 94.
:r $(MIGDIR)/95_e2e_texto_inp_up.sql
GO
-- TD-093: schema/ tambien incluye la 96 (unicidad de personas y roles en altas de decano y coordinador); se aplica encima de la 95.
:r $(MIGDIR)/96_td093_unicidad_altas_up.sql
GO
-- DEUDA-001 P1: schema/ tambien incluye la 97 (codigo de sesion y retiro), la 98 (depuracion de soportes) y la 99 (consultas describibles); se aplican encima de la 96.
:r $(MIGDIR)/97_deuda001_p1_codigo_sesion_retiro_up.sql
GO
:r $(MIGDIR)/98_deuda001_p1_depuracion_soportes_up.sql
GO
:r $(MIGDIR)/99_deuda001_p1_consultas_describibles_up.sql
GO
-- DEUDA-001 P2: schema/ tambien incluye la 100 (semillas), la 101 (estados de periodo), la 102 (THROW con DBCODE), la 103 (prefijo SYS_001) y la 104 (RBAC por codigo); se aplican encima de la 99.
:r $(MIGDIR)/100_deuda001_p2_semillas_up.sql
GO
:r $(MIGDIR)/101_deuda001_p2_estados_periodo_up.sql
GO
:r $(MIGDIR)/102_deuda001_p2_throw_con_dbcode_up.sql
GO
:r $(MIGDIR)/103_deuda001_p2_prefijo_error_sistema_up.sql
GO
:r $(MIGDIR)/104_deuda001_p2_rbac_por_codigo_up.sql
GO
-- DEUDA-002 C: schema/ tambien incluye la 105 (reintento por BD del borrado de objetos de soportes huerfanos); se aplica encima de la 104.
:r $(MIGDIR)/105_deuda002_c_td130_borrado_objeto_up.sql
GO
-- UTC-ZONA-001: schema/ tambien incluye la 107 (hora local y zona IANA de sesiones futuras); se aplica encima de la 105.
:r $(MIGDIR)/107_utc_zona_sesiones_futuras_up.sql
GO
-- PAG-SERVIDOR lote 1: schema/ tambien incluye la 108 (consultas paginadas); se aplica encima de la 107.
:r $(MIGDIR)/108_pag_servidor_lote1_up.sql
GO
-- PAG-SERVIDOR lote 3: schema/ tambien incluye la 109; se aplica encima de la 108.
:r $(MIGDIR)/109_pag_servidor_lote3_up.sql
GO
-- PAG-SERVIDOR lote 4: schema/ tambien incluye la 110; se aplica encima de la 109.
:r $(MIGDIR)/110_pag_servidor_lote4_up.sql
GO
-- PAG-SERVIDOR lote 6: schema/ tambien incluye la 111; se aplica encima de la 110.
:r $(MIGDIR)/111_pag_servidor_lote6_up.sql
GO
-- E2E P1: schema/ tambien incluye la 112 (integridad de administracion y decanatura) y la 113 (alternar plan); se aplican encima de la 111.
:r $(MIGDIR)/112_p1_e2e_integridad_up.sql
GO
:r $(MIGDIR)/113_p1_alternar_estado_plan_up.sql
GO
-- E2E P2: schema/ tambien incluye las 116 a 119 (sesiones, tomas, reclamos, revisiones y resumen); se aplican encima de la 111.
:r $(MIGDIR)/116_e2e_p2_sesiones_tomas_up.sql
GO
:r $(MIGDIR)/117_e2e_p2_reclamos_up.sql
GO
:r $(MIGDIR)/118_e2e_p2_revisiones_cancelacion_up.sql
GO
:r $(MIGDIR)/119_e2e_p2_resumen_festivo_up.sql
GO
-- E2E P3: schema/ tambien incluye la 120 a la 123; se aplican encima de la 111.
:r $(MIGDIR)/120_e2e_p3_ambito_coordinador_retiro_up.sql
GO
:r $(MIGDIR)/121_e2e_p3_indicadores_nombres_aviso_up.sql
GO
:r $(MIGDIR)/122_e2e_p3_auditoria_periodos_censo_up.sql
GO
:r $(MIGDIR)/123_e2e_p3_facultades_decano_up.sql
GO
-- P4 (identidad): schema/ tambien incluye la 124, la 125 y la 126; se aplican encima de la 111.
:r $(MIGDIR)/124_ident_reenvio_espera_up.sql
GO
:r $(MIGDIR)/125_ident_token_idempotente_up.sql
GO
:r $(MIGDIR)/126_ident_tipos_aviso_parametros_up.sql
GO
-- Decision 10B parte 1: schema/ tambien incluye la 128 y la 129 (sin ISNULL, COALESCE ni IIF); se aplican encima de la 111.
:r $(MIGDIR)/128_sin_isnull_funciones_vistas_up.sql
GO
:r $(MIGDIR)/129_sin_isnull_procedimientos_up.sql
GO
-- A1 Reglas (130 a 134): schema/ las incluye; la 90 deja esos objetos como antes, asi que se aplican encima de la 129.
:r $(MIGDIR)/130_a1_tipo_cancelacion_coordinador_up.sql
GO
:r $(MIGDIR)/131_a1_repropuestas_limite_up.sql
GO
:r $(MIGDIR)/132_a1_aviso_decano_cancelacion_up.sql
GO
:r $(MIGDIR)/133_a1_cupo_grupo_bd_up.sql
GO
:r $(MIGDIR)/134_a1_cierre_masivo_auditoria_rechazos_up.sql
GO
-- E2E A2: schema/ tambien incluye la 135 (estado del coordinador en el listado del decano); se aplica encima de la 129.
:r $(MIGDIR)/135_e2e_a2_estado_coordinador_up.sql
GO
-- TD-006: schema/ tambien incluye la 140 a 142 (numero de identificacion como texto); se aplican encima de la 129.
:r $(MIGDIR)/140_td006_identificacion_texto_up.sql
GO
:r $(MIGDIR)/141_td006_identificacion_texto_escrituras_up.sql
GO
:r $(MIGDIR)/142_td006_identificacion_texto_consultas_up.sql
GO
-- Decision 10B parte 2: schema/ tambien incluye la 143 y la 144 (sin ISNULL, COALESCE ni IIF); se aplican encima de la 135.
:r $(MIGDIR)/143_sin_isnull_vistas_parte2_up.sql
GO
:r $(MIGDIR)/144_sin_isnull_procedimientos_parte2_up.sql
GO
:r $(MIGDIR)/145_td006_identificacion_texto_directorio_decano_up.sql
GO
-- TD-006B: schema/ tambien incluye la 146 (numero de identificacion por tipo); se aplica encima de la 145.
:r $(MIGDIR)/146_td006b_identificacion_por_tipo_up.sql
GO
-- N-13: schema/ tambien incluye la 147 (documento del estudiante en revisiones); se aplica encima de la 146.
:r $(MIGDIR)/147_n13_revisiones_documento_estudiante_up.sql
GO
-- N-04: schema/ tambien incluye la 149 (grupos del docente solo del periodo vigente); se aplica encima de la 147.
:r $(MIGDIR)/149_n04_grupos_docente_periodo_vigente_up.sql
GO
-- TD-130: schema/ tambien incluye la 152 (permisos de la depuracion de soportes); la 98 y la 105 recrean esos SP sin permisos.
:r $(MIGDIR)/152_permisos_depuracion_soportes_up.sql
GO
IF EXISTS (SELECT 1 FROM #huella90 h
           FULL JOIN (SELECT nombre = o.name COLLATE DATABASE_DEFAULT, huella = HASHBYTES('SHA2_256', sm.definition)
                      FROM sys.sql_modules sm INNER JOIN sys.objects o ON o.object_id = sm.object_id WHERE o.schema_id = SCHEMA_ID(N'dbo')) a
             ON a.nombre = h.nombre
           WHERE h.nombre IS NULL OR a.nombre IS NULL OR a.huella <> h.huella)
    THROW 59907, 'TEST FAILED: SKBD_MIG90 down -> up -> up no reproduce las definiciones de schema/.', 1;
IF EXISTS (SELECT 1 FROM #permisos90 h
           FULL JOIN (SELECT nombre = o.name COLLATE DATABASE_DEFAULT, permiso = p.permission_name COLLATE DATABASE_DEFAULT, estado = p.state_desc COLLATE DATABASE_DEFAULT
                      FROM sys.database_permissions p INNER JOIN sys.objects o ON o.object_id = p.major_id
                      WHERE p.class = 1 AND p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime')) a
             ON a.nombre = h.nombre AND a.permiso = h.permiso
           WHERE h.nombre IS NULL OR a.nombre IS NULL OR a.estado <> h.estado)
    THROW 59908, 'TEST FAILED: SKBD_MIG90 down -> up -> up no reproduce los permisos del rol de runtime.', 1;
PRINT 'SKBD_MIG90_UP2_OK';
GO
ROLLBACK TRANSACTION;
GO
IF @@TRANCOUNT <> 0
   OR EXISTS (SELECT 1 FROM #huella90 h LEFT JOIN sys.objects o ON o.name = h.nombre AND o.schema_id = SCHEMA_ID(N'dbo')
              LEFT JOIN sys.sql_modules sm ON sm.object_id = o.object_id
              WHERE sm.object_id IS NULL OR HASHBYTES('SHA2_256', sm.definition) <> h.huella)
    THROW 59909, 'TEST FAILED: SKBD_MIG90 transaccion abierta o estado perdido tras el rollback.', 1;
PRINT 'SKBD_MIG90_ROLLBACK_OK';
GO
