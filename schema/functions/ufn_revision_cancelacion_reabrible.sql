USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- ufn_revision_cancelacion_reabrible (E2E H-19, 2026-12-03; migracion 94)
--
-- Inline TVF: una fila (idRevision, idEstadoActual, porcentajeReferencia) si la revision de cancelacion de la matricula puede reabrirse para el
-- docente; vacia en cualquier otro caso. Se puede reabrir cuando (a) la revision esta en un estado al que se llego por una decision del resolutor
-- que conserva la matricula (el rechazo del coordinador; no la decision MANTENER del docente, que no cambia), (b) el porcentaje de inasistencia
-- actual supera ESTRICTAMENTE el que tenia al rechazarla (porcentajeResolucion; si falta, el de la decision del docente y luego el de creacion) y
-- (c) el porcentaje actual sigue en el umbral de perdida (el del tipo de alerta que crea la revision). La matricula activa la garantiza el llamador.
-- Solo lee tablas base (las funciones se despliegan antes que las vistas). No escribe.
-- ============================================================================
CREATE OR ALTER FUNCTION [dbo].[ufn_revision_cancelacion_reabrible] (@idEstudianteGrupo UNIQUEIDENTIFIER, @porcentajeActual DECIMAL(5,2))
RETURNS TABLE
AS
RETURN
(
    SELECT  idRevision = r.id,
            idEstadoActual = r.estado,
            porcentajeReferencia = COALESCE(r.porcentajeResolucion, r.porcentajeDecisionDocente, r.porcentajeCreacion)
    FROM    dbo.RevisionCancelacion r
    INNER JOIN dbo.EstadoRevisionCancelacion e ON e.id = r.estado
    WHERE   r.estudianteGrupo = @idEstudianteGrupo
      AND   e.conservaMatricula = 1 AND e.esFinal = 0 AND e.requiereAccionDocente = 0 AND e.requiereAccionResolutor = 0
      AND   EXISTS (SELECT 1 FROM dbo.TransicionRevisionCancelacion t
                    WHERE t.estadoDestino = r.estado AND t.esDecisionResolutor = 1 AND t.codigoDecision = r.codigoDecisionResolucion)
      AND   @porcentajeActual > COALESCE(r.porcentajeResolucion, r.porcentajeDecisionDocente, r.porcentajeCreacion)
      AND   @porcentajeActual >= (SELECT TOP 1 dbo.ufn_umbral_alerta_inasistencia(t.id) FROM dbo.TipoAlertaInasistencia t WHERE t.creaRevisionCancelacion = 1 ORDER BY t.nivel)
);
GO
