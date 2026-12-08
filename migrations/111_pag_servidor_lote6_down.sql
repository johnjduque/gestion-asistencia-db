-- ============================================================================
-- MIGRACION DOWN 111: paginacion en servidor, lote 6 (toma de asistencia, resumen y detalle de la sesion)
--   Retira los SP que crea la up (sin datos; lo que la accion masiva registro queda como cualquier registro manual del docente).
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 111 DOWN: paginacion en servidor, lote 6 (toma de asistencia, resumen y detalle de la sesion)';
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_registros_sesion_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_resumen_tomas_sesion_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_marcar_asistencias_toma_masivo];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_asistencias_toma_filtrada_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_validar_consulta_sesion_docente_paginada_interno];
GO
PRINT 'MIGRACION 111 DOWN: completada';
GO
