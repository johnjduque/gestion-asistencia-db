-- ============================================================================
-- MIGRACION DOWN 108: paginacion en servidor, lote 1 (Mis grupos del docente y Mis materias del estudiante)
--   Retira los objetos que crea la up (sin datos).
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 108 DOWN: paginacion en servidor, lote 1 (Mis grupos del docente y Mis materias del estudiante)';
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_materias_estudiante_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_grupos_docente_paginado];
GO
PRINT 'MIGRACION 108 DOWN: completada';
GO
