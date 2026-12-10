USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
SET NOCOUNT ON;
SET XACT_ABORT OFF;

-- ============================================================================
-- Pruebas decision 10B (2026-12-10), parte 1: ISNULL, COALESCE e IIF prohibidos en la BD en todo caso (tambien en agregaciones)
--   D10B_P1_SIN_ISNULL_COALESCE_IIF   ningun SP, vista ni funcion de la lista de la parte 1 contiene ISNULL(, COALESCE( ni IIF(
--   D10B_P1_OBJETOS_EXISTEN           todos los objetos de la lista existen (evita una lista desactualizada que no compruebe nada)
--   D10B_P1_TRANCOUNT_ZERO
-- La parte 2 (objetos que cambian en los paquetes P1 a P4 de los hallazgos E2E) agrega sus nombres a la lista al reescribirlos.
-- Se revisa sys.sql_modules (la definicion completa, comentarios incluidos: no deben quedar menciones con parentesis).
-- ============================================================================
PRINT 'TEST START: test_10b_sin_isnull';

IF OBJECT_ID('tempdb..#d10bObjetos') IS NOT NULL DROP TABLE #d10bObjetos;
CREATE TABLE #d10bObjetos (nombre SYSNAME NOT NULL PRIMARY KEY);
INSERT INTO #d10bObjetos (nombre) VALUES
    (N'ufn_calcular_fecha_limite_justificacion_conjunto'), (N'ufn_es_cidr_valido'), (N'ufn_estudiantes_grupo_visibles'),
    (N'ufn_obtener_mensaje_desde_plantilla'), (N'ufn_obtener_parametro'), (N'ufn_programas_grupo'), (N'ufn_programas_grupo_responsable'),
    (N'ufn_revision_cancelacion_resolutores'), (N'ufn_sesion_inicio_ya_paso'), (N'ufn_sesion_tiene_asistencia'), (N'ufn_umbral_alerta_inasistencia'),
    (N'ufn_usuario_tiene_roles_activos'), (N'ufn_validar_valor_parametro'), (N'usp_abrir_qr_toma'), (N'usp_abrir_ventana_matricula_grupo'),
    (N'usp_actualizar_asignatura'), (N'usp_actualizar_coordinador'), (N'usp_actualizar_nombres_usuario_interno'), (N'usp_actualizar_parametro'),
    (N'usp_actualizar_resolutores_revisiones_cancelacion'), (N'usp_admitir_estudiante'), (N'usp_agregar_semestre_plan_estudio'),
    (N'usp_aplicar_festivos_automatico'), (N'usp_aplicar_festivos_grupo'), (N'usp_aplicar_festivos_grupo_interno'), (N'usp_aplicar_festivos_periodo'),
    (N'usp_aprobar_solicitud_sesion'), (N'usp_buscar_estudiante_por_documento_grupo'), (N'usp_cambiar_estado_coordinador'),
    (N'usp_cambiar_estado_decano'), (N'usp_cancelar_sesion'), (N'usp_cancelar_sesion_coordinador'), (N'usp_cancelar_sesiones_receso_interno'),
    (N'usp_cargar_dias_festivos'), (N'usp_cargar_dias_festivos_automatico'), (N'usp_cargar_dias_festivos_interno'), (N'usp_cerrar_qr_toma'),
    (N'usp_cerrar_toma_asistencia'), (N'usp_cerrar_toma_interno'), (N'usp_cerrar_tomas_vencidas'), (N'usp_consultar_areas_paginado'),
    (N'usp_consultar_asignaturas_asociables_paginado'), (N'usp_consultar_asignaturas_coordinador_paginado'),
    (N'usp_consultar_asignaturas_plan_paginado'), (N'usp_consultar_asistencias_grupo_ambito_paginado'),
    (N'usp_consultar_asistencias_sesion_paginado'), (N'usp_consultar_auditoria_eventos_paginado'), (N'usp_consultar_candidatos_docente_programa'),
    (N'usp_consultar_comparativa_facultades'), (N'usp_consultar_comparativa_programas_facultad'),
    (N'usp_consultar_consolidado_asistencia_grupos_paginado'), (N'usp_consultar_coordinadores_facultad_paginado'),
    (N'usp_consultar_decanos_paginado'), (N'usp_consultar_destinatarios_revision_cancelacion'), (N'usp_consultar_destinatarios_sesion_cancelada'),
    (N'usp_consultar_detalle_solicitud_revision_docente'), (N'usp_consultar_docentes_facultad_paginado'), (N'usp_consultar_docentes_programa'),
    (N'usp_consultar_estructura_facultad'), (N'usp_consultar_estudiantes_grupo_ambito_paginado'), (N'usp_consultar_facultades_resumen_paginado'),
    (N'usp_consultar_faltas_sesion_aviso'), (N'usp_consultar_grupos_docente_paginado'), (N'usp_consultar_grupos_facultad_paginado'),
    (N'usp_consultar_grupos_paginado'), (N'usp_consultar_grupos_pendientes_evaluacion_alertas'), (N'usp_consultar_historial_grupos_docente_programa'),
    (N'usp_consultar_horas_programadas_estudiante'), (N'usp_consultar_materias_estudiante'), (N'usp_consultar_materias_estudiante_paginado'),
    (N'usp_consultar_matriz_asistencia_grupo_docente_paginado'), (N'usp_consultar_parametros_paginado'), (N'usp_consultar_plan_estudio_estudiante'),
    (N'usp_consultar_planes_estudio_programa_paginado'), (N'usp_consultar_programas_creditos_facultad_paginado'), (N'usp_consultar_recesos_periodo'),
    (N'usp_consultar_resumen_asistencia_grupo_docente_paginado'), (N'usp_consultar_resumen_grupos_docente'),
    (N'usp_consultar_resumen_materias_estudiante'), (N'usp_consultar_resumen_tomas_sesion'), (N'usp_consultar_resumen_tomas_sesion_paginado'),
    (N'usp_consultar_sesiones_grupo_paginado'), (N'usp_consultar_solicitudes_revision_docente'), (N'usp_consultar_solicitudes_revision_estudiante'),
    (N'usp_consultar_solicitudes_sesion_coordinador_paginado'), (N'usp_consultar_solicitudes_sesion_docente_paginado'),
    (N'usp_consultar_soportes_borrador_vencidos'), (N'usp_consultar_tendencia_ausentismo'), (N'usp_consultar_tomas_qr_por_rotar'),
    (N'usp_consultar_tomas_sesion'), (N'usp_corregir_documento_usuario_interno'), (N'usp_corregir_identidad_usuario'),
    (N'usp_crear_coordinador_con_programa'), (N'usp_crear_decano'), (N'usp_crear_receso_academico'), (N'usp_desvincular_asignatura_plan'),
    (N'usp_ejecutar_cierre_masivo_periodo'), (N'usp_generar_sesiones_grupo_v2'), (N'usp_guardar_horarios_grupo'),
    (N'usp_marcar_asistencias_toma_masivo'), (N'usp_marcar_soporte_huerfano'), (N'usp_matricular_por_token_interno'),
    (N'usp_obtener_mensaje_catalogo'), (N'usp_precargar_sesiones_grupo_interno'), (N'usp_previsualizar_horario_grupo'),
    (N'usp_radicar_solicitud_revision_asistencia_v2'), (N'usp_radicar_solicitud_revision_asistencia_v4'), (N'usp_rechazar_solicitud_sesion'),
    (N'usp_registrar_archivo_soporte'), (N'usp_registrar_asistencia_por_token'), (N'usp_registrar_asistencias_toma'),
    (N'usp_registrar_aviso_falta_sesion'), (N'usp_registrar_aviso_sesion_sin_toma'), (N'usp_registrar_fallo_notificacion'),
    (N'usp_registrar_fallo_notificacion_interno'), (N'usp_registrar_notificacion_saliente'), (N'usp_registrar_o_actualizar_plan_estudio'),
    (N'usp_resolver_persona_alta_interno'), (N'usp_resolver_solicitud_revision_asistencia'), (N'usp_resolver_token_asistencia_interno'),
    (N'usp_resolver_token_matricula_interno'), (N'usp_revocar_identidad_externa'), (N'usp_rotar_token_asistencia_automatico'),
    (N'usp_rotar_token_asistencia_interno'), (N'usp_rotar_token_asistencia_toma'), (N'usp_rotar_token_matricula_interno'),
    (N'usp_sincronizar_asistencia_estudiante_interno'), (N'usp_sincronizar_mensaje_usuario'), (N'usp_sincronizar_parametro_catalogo_externo'),
    (N'usp_toggle_estado_asignatura'), (N'usp_validar_rango_calendario_interno'), (N'usp_validar_sesion_ventana_registro_interno'),
    (N'usp_validar_valor_parametro_externo_interno'), (N'usp_vincular_docente_programa'), (N'uv_administrador'), (N'uv_alerta_inasistencia'),
    (N'uv_area'), (N'uv_asignatura'), (N'uv_asistencia_sesion_horas'), (N'uv_asistencia_toma_estudiante'), (N'uv_asistencia_tramo'),
    (N'uv_auditoria_evento'), (N'uv_carga_dia_festivo'), (N'uv_coordinador'), (N'uv_cumplimiento_sesion_grupo'), (N'uv_decano'),
    (N'uv_detalle_asistencia_v2'), (N'uv_docente'), (N'uv_docente_programa'), (N'uv_estadistica_grupo'), (N'uv_estudiante'), (N'uv_facultad'),
    (N'uv_faltantes_toma'), (N'uv_grupo'), (N'uv_horario_estudiante'), (N'uv_institucion'), (N'uv_jornada'),
    (N'uv_marca_inasistencia_estudiante_grupo'), (N'uv_modalidad'), (N'uv_parametro_edicion'), (N'uv_periodo_receso_academico'), (N'uv_plan_estudio'),
    (N'uv_programa'), (N'uv_resumen_asistencia_estudiante_grupo'), (N'uv_sesion_calendario'), (N'uv_sesion_estado'),
    (N'uv_sesion_estudiante_reclamo'), (N'uv_sesion_manual'), (N'uv_solicitud_sesion'), (N'uv_tipo_programa'), (N'uv_token_asistencia_toma'),
    (N'uv_token_matricula_grupo'), (N'uv_toma_asistencia'), (N'uv_toma_punto_control'), (N'uv_usuario'), (N'uv_usuario_perfil');

DECLARE @existentes INT = (SELECT COUNT(*) FROM #d10bObjetos AS l
    INNER JOIN sys.objects AS o ON o.name = l.nombre AND o.schema_id = SCHEMA_ID(N'dbo') AND o.type IN (N'P', N'V', N'FN', N'IF', N'TF'));
DECLARE @listados INT = (SELECT COUNT(*) FROM #d10bObjetos);
IF @existentes <> @listados
BEGIN
    DECLARE @faltantes NVARCHAR(MAX) = (SELECT STRING_AGG(CAST(l.nombre AS NVARCHAR(MAX)), N', ') FROM #d10bObjetos AS l
        WHERE NOT EXISTS (SELECT 1 FROM sys.objects AS o WHERE o.name = l.nombre AND o.schema_id = SCHEMA_ID(N'dbo') AND o.type IN (N'P', N'V', N'FN', N'IF', N'TF')));
    DECLARE @mensajeFaltantes NVARCHAR(MAX) = CONCAT(N'TEST FAILED D10B_P1_OBJETOS_EXISTEN: objetos de la lista que no existen: ', @faltantes);
    THROW 56901, @mensajeFaltantes, 1;
END
PRINT 'TEST_PASS:D10B_P1_OBJETOS_EXISTEN';

DECLARE @infractores NVARCHAR(MAX) = (
    SELECT STRING_AGG(CAST(l.nombre AS NVARCHAR(MAX)), N', ') WITHIN GROUP (ORDER BY l.nombre)
    FROM #d10bObjetos AS l
    INNER JOIN sys.objects AS o ON o.name = l.nombre AND o.schema_id = SCHEMA_ID(N'dbo')
    INNER JOIN sys.sql_modules AS m ON m.object_id = o.object_id
    WHERE m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%ISNULL(%'
       OR m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%ISNULL (%'
       OR m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%COALESCE(%'
       OR m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%COALESCE (%'
       OR m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%IIF(%'
       OR m.definition COLLATE Latin1_General_100_CI_AI LIKE N'%IIF (%');
IF @infractores IS NOT NULL
BEGIN
    DECLARE @mensajeInfractores NVARCHAR(MAX) = CONCAT(N'TEST FAILED D10B_P1_SIN_ISNULL_COALESCE_IIF: usan ISNULL, COALESCE o IIF: ', @infractores);
    THROW 56902, @mensajeInfractores, 1;
END
PRINT 'TEST_PASS:D10B_P1_SIN_ISNULL_COALESCE_IIF';

IF @@TRANCOUNT <> 0
    THROW 56903, 'TEST FAILED D10B_P1_TRANCOUNT_ZERO: @@TRANCOUNT distinto de 0 al terminar.', 1;
PRINT 'TEST_PASS:D10B_P1_TRANCOUNT_ZERO';
PRINT 'TEST END: test_10b_sin_isnull';
GO
