-- ============================================================================
-- MIGRACION UP 100: parametros y mensajes de codigos estables y RBAC por codigo (DEUDA-001 P2: TD-115, TD-007)
--   Parametros PERIODO/ESTADO_*, perfiles de correccion de identidad como Perfil.codigo y mensajes CAT_001..CAT_009, SES_032 y SES_033.
--   El bloque de datos es copia literal de schema/seed/90_deuda001_p2_codigos_rbac.sql. Idempotente. Down: 100_deuda001_p2_semillas_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 100 UP: parametros y mensajes de codigos estables y RBAC por codigo (DEUDA-001 P2: TD-115, TD-007)';
GO
-- >>> schema/seed/90_deuda001_p2_codigos_rbac.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-001 P2 (migracion 100): parametros y mensajes de TD-115 y TD-007.
--   TD-115: PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO (los estados que calcula uv_periodo_academico y comparan sus
--           consumidores, antes literales) y IDENTIDAD/PERFILES_CORRECCION_ESTUDIANTE y _DECANO con Perfil.codigo (antes nombres:
--           COORDINADOR,ADMINISTRADOR y ADMINISTRADOR). La conversion es elemento a elemento (conserva el orden): lo que ya es codigo no cambia.
--   Los valores PLANEACION, ACTIVO y CERRADO son contrato de SALIDA (uv_periodo_academico.estado; el frontend los compara): no deben cambiarse.
--   Si un parametro falta o esta inactivo, los SP que los consumen fallan cerrado con CAT_009.
--   TD-007 (c): CAT_001 a CAT_009 (catalogo inconsistente en tomas, alertas, revisiones, solicitudes y estados de periodo) y SES_032 y SES_033 (sesion),
--           los codigos de los diez THROW 52xxx que antes llevaban texto libre sin DBCODE.
-- Idempotente (MERGE por clave natural; los parametros no pisan `valor` si el administrador ya lo cambio).
-- Mismo contenido que migrations/100_deuda001_p2_semillas_up.sql.
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('PERIODO',   'ESTADO_PLANEACION', N'PLANEACION', 'STRING', N'PLANEACION'),
    ('PERIODO',   'ESTADO_ACTIVO',     N'ACTIVO',     'STRING', N'ACTIVO'),
    ('PERIODO',   'ESTADO_CERRADO',    N'CERRADO',    'STRING', N'CERRADO')
) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

-- Conversion elemento a elemento (conserva el orden): cada nombre de perfil de la lista pasa a su Perfil.codigo; lo que ya es codigo no cambia.
UPDATE p
SET valor = x.nuevo, fechaModificacion = SYSUTCDATETIME()
FROM [dbo].[CatalogoParametro] p
CROSS APPLY (SELECT nuevo = STRING_AGG(CAST(COALESCE(pf.codigo, TRIM(s.value)) AS NVARCHAR(MAX)), N',') WITHIN GROUP (ORDER BY s.ordinal)
             FROM STRING_SPLIT(p.valor, N',', 1) s
             LEFT JOIN [dbo].[Perfil] pf ON UPPER(pf.nombre) = UPPER(TRIM(s.value))) x
WHERE p.grupo = 'IDENTIDAD' AND p.clave IN ('PERFILES_CORRECCION_ESTUDIANTE', 'PERFILES_CORRECCION_DECANO') AND x.nuevo <> p.valor;
UPDATE p
SET valorDefecto = x.nuevo, fechaModificacion = SYSUTCDATETIME()
FROM [dbo].[CatalogoParametro] p
CROSS APPLY (SELECT nuevo = STRING_AGG(CAST(COALESCE(pf.codigo, TRIM(s.value)) AS NVARCHAR(MAX)), N',') WITHIN GROUP (ORDER BY s.ordinal)
             FROM STRING_SPLIT(p.valorDefecto, N',', 1) s
             LEFT JOIN [dbo].[Perfil] pf ON UPPER(pf.nombre) = UPPER(TRIM(s.value))) x
WHERE p.grupo = 'IDENTIDAD' AND p.clave IN ('PERFILES_CORRECCION_ESTUDIANTE', 'PERFILES_CORRECCION_DECANO') AND x.nuevo <> p.valorDefecto;
GO

MERGE INTO [dbo].[CatalogoMensajeUsuario] AS Target
USING (VALUES
    ('CAT_001', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de tomas de asistencia no está configurado correctamente. Contacta al administrador.'),
    ('CAT_002', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de tomas de asistencia no está configurado correctamente. Contacta al administrador.'),
    ('CAT_003', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de tomas de asistencia no está configurado correctamente. Contacta al administrador.'),
    ('CAT_004', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de asistencia o matrícula no está configurado correctamente. Contacta al administrador.'),
    ('CAT_005', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de tomas de asistencia no está configurado correctamente. Contacta al administrador.'),
    ('CAT_006', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de alertas de inasistencia no está configurado correctamente. Contacta al administrador.'),
    ('CAT_007', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de matrícula no está configurado correctamente. Contacta al administrador.'),
    ('CAT_008', 'SYSTEM_ERROR', 'ALTO',  N'El catálogo de solicitudes de revisión no está configurado correctamente. Contacta al administrador.'),
    ('CAT_009', 'SYSTEM_ERROR', 'ALTO',  N'Los estados de los periodos académicos no están configurados correctamente. Contacta al administrador.'),
    ('SES_032', 'BUSINESS_ERROR', 'MEDIO', N'La sesión cambió mientras se clasificaba su procedencia. Vuelve a intentarlo.'),
    ('SES_033', 'BUSINESS_ERROR', 'MEDIO', N'No se puede modificar el horario de la sesión sin indicar su procedencia temporal.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO

MERGE INTO [dbo].[CatalogoMensajeTecnico] AS Target
USING (VALUES
    ('CAT_001', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): falta EstadoTomaAsistencia(estaAbierta = 1) o el parametro TOMA_ASISTENCIA/MAXIMO_TOMAS_POR_SESION; usp_abrir_toma_asistencia no abre la toma.'),
    ('CAT_002', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): falta EstadoTomaAsistencia(estaAbierta = 0); usp_cerrar_toma_interno no puede cerrar la toma.'),
    ('CAT_003', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): falta EstadoTomaAsistencia(estaAbierta = 0); usp_cerrar_tomas_vencidas no puede cerrar las tomas vencidas.'),
    ('CAT_004', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): ASISTENCIA/CODIGO_RAZON_SIN_JUSTA_CAUSA o MATRICULA/ESTADO_INSCRITA no resuelven; usp_marcar_ausentes_toma_interno no marca ausentes.'),
    ('CAT_005', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): faltan ModoTomaAsistencia(usaCodigoQr = 0) o EstadoTomaAsistencia(estaAbierta = 0); usp_sincronizar_asistencia_estudiante_interno no sincroniza.'),
    ('CAT_006', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): faltan los estados de alerta o de revision; usp_evaluar_alertas_inasistencia_grupo no evalua el grupo.'),
    ('CAT_007', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): falta el estado de matricula cancelada por inasistencia; usp_resolver_revision_cancelacion no resuelve la revision.'),
    ('CAT_008', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (TD-007): falta el Estado A/R o la RazonCausa EX; usp_resolver_solicitud_revision_asistencia no resuelve la solicitud.'),
    ('CAT_009', 'SYSTEM_ERROR', 'CRITICO', N'Catalogo inconsistente (auditoria P2 I-3): faltan o estan inactivos los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO; la operacion se rechaza (falla cerrado) en usp_crear_grupo, usp_ejecutar_cierre_masivo_periodo, usp_previsualizar_horario_grupo y usp_toggle_estado_asignatura.'),
    ('SES_032', 'BUSINESS_ERROR', 'MEDIO', N'Regla UTC-D06 (TD-007): la sesion cambio durante la clasificacion de procedencia temporal (concurrencia) en usp_clasificar_procedencia_sesion; sin cambios.'),
    ('SES_033', 'BUSINESS_ERROR', 'MEDIO', N'Regla UTC-D06 (TD-007): un UPDATE de fechaHoraInicio o fechaHoraFin en dbo.Sesion debe reafirmar procedenciaTemporal en la misma sentencia (tr_Sesion_procedencia_temporal); sin cambios.')
) AS Source (codigo, tipoMensaje, severidad, contenido)
ON (Target.codigo = Source.codigo)
WHEN MATCHED THEN
    UPDATE SET Target.tipoMensaje = Source.tipoMensaje, Target.severidad = Source.severidad, Target.contenido = Source.contenido, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (codigo, tipoMensaje, severidad, contenido, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.codigo, Source.tipoMensaje, Source.severidad, Source.contenido, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
PRINT 'MIGRACION 100 UP: completada';
GO
