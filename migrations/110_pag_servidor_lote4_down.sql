-- ============================================================================
-- MIGRACION DOWN 110: paginacion en servidor, lote 4 (periodos e historial de cierres masivos)
--   Retira los SP que crea la up (sin datos).
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 110 DOWN: paginacion en servidor, lote 4 (periodos e historial de cierres masivos)';
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_historial_cierres_masivos_paginado];
GO
DROP PROCEDURE IF EXISTS [dbo].[usp_consultar_periodos_academicos_consulta_paginado];
GO
PRINT 'MIGRACION 110 DOWN: completada';
GO
