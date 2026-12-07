-- ============================================================================
-- MIGRACION DOWN 109: paginacion en servidor, lote 3 (facultades, decanos y areas)
--   Retira los SP que crea la up (sin datos). uv_decano_identidad y uv_decano se dejan con su definicion de
--   schema/ (la que usa el backend).
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 109 DOWN: paginacion en servidor, lote 3 (facultades, decanos y areas)';
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_areas_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_decanos_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_facultades_resumen_paginado];
GO
PRINT 'MIGRACION 109 DOWN: completada';
GO
