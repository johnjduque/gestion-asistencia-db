-- ============================================================================
-- MIGRACION DOWN 83: SESION/DURACION_MAXIMA_HORAS, MATRICULA_QR/PIN_MAX_FALLOS y PIN_VENTANA_MINUTOS dejan de tener fila en la lista
--   blanca (no editables, como antes de la 83); ASISTENCIA_QR/TOLERANCIA_SEGUNDOS vuelve a [0, 300] sin regla cruzada (seed 53).
--   No cambia valores de CatalogoParametro. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 83 DOWN: parametros E2E vuelven a no ser editables';
GO
DELETE e
FROM   dbo.CatalogoParametroEdicion e
INNER JOIN dbo.CatalogoParametro p ON p.id = e.parametro
WHERE  (p.grupo = 'SESION' AND p.clave = 'DURACION_MAXIMA_HORAS')
    OR (p.grupo = 'MATRICULA_QR' AND p.clave IN ('PIN_MAX_FALLOS', 'PIN_VENTANA_MINUTOS'));
GO
UPDATE e
SET    e.valorMaximo = 300, e.parametroDebeSerMenorQue = NULL,
       e.descripcion = N'Segundos en que el código anterior sigue siendo válido tras rotar.'
FROM   dbo.CatalogoParametroEdicion e
INNER JOIN dbo.CatalogoParametro p ON p.id = e.parametro
WHERE  p.grupo = 'ASISTENCIA_QR' AND p.clave = 'TOLERANCIA_SEGUNDOS';
GO
