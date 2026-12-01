-- ============================================================================
-- MIGRACION UP 83: parametros de las correcciones E2E editables por el administrador.
-- E2E 2026-11-30 (migracion 83): los parametros de negocio de las correcciones E2E se editan desde el componente de Parametros del
--   administrador (HU168). Filas de la lista blanca dbo.CatalogoParametroEdicion:
--   SESION/DURACION_MAXIMA_HORAS (H-21) [1, 12] horas; MATRICULA_QR/PIN_MAX_FALLOS (H-41) [3, 10]; MATRICULA_QR/PIN_VENTANA_MINUTOS (H-41)
--   [5, 60] minutos; ASISTENCIA_QR/TOLERANCIA_SEGUNDOS (H-10) pasa de [0, 300] a [0, 30] y debe ser menor que ASISTENCIA_QR/ROTACION_SEGUNDOS
--   (esta fila sustituye la de schema/seed/53_culm001_d3_parametro_edicion.sql, que se siembra antes). No cambia ningun valor de CatalogoParametro.
--   Mismo resultado que schema/seed/83_e2e_parametros_edicion.sql. Idempotente. Down: 83_e2e_parametros_editables_down.sql.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 83 UP: parametros E2E editables';
GO
MERGE INTO [dbo].[CatalogoParametroEdicion] AS Target
USING (
    SELECT  p.id AS parametro, v.esEditable, v.valorMinimo, v.valorMaximo, m.id AS parametroDebeSerMenorQue,
            v.etiqueta, v.descripcion, v.unidad, v.categoriaVisual, v.orden
    FROM (VALUES
        ('SESION',        'DURACION_MAXIMA_HORAS', CONVERT(BIT, 1), CONVERT(DECIMAL(19,4), 1), CONVERT(DECIMAL(19,4), 12), NULL, NULL,
            N'Duración máxima de una sesión', N'Horas máximas que puede durar una sesión creada, solicitada o reprogramada a mano.', N'horas', N'Sesiones', CONVERT(SMALLINT, 10)),
        ('MATRICULA_QR',  'PIN_MAX_FALLOS',        1, 3,  10, NULL, NULL,
            N'Intentos fallidos de PIN de matrícula', N'Códigos de matrícula inválidos que puede ingresar un estudiante dentro de la ventana antes de quedar bloqueado.', N'intentos', N'Matrícula por QR', 70),
        ('MATRICULA_QR',  'PIN_VENTANA_MINUTOS',   1, 5,  60, NULL, NULL,
            N'Ventana y bloqueo de PIN de matrícula', N'Minutos en que se cuentan los intentos fallidos; también es la duración del bloqueo.', N'minutos', N'Matrícula por QR', 80),
        ('ASISTENCIA_QR', 'TOLERANCIA_SEGUNDOS',   1, 0,  30, 'ASISTENCIA_QR', 'ROTACION_SEGUNDOS',
            N'Tolerancia del código QR de asistencia', N'Segundos en que el código o PIN anterior sigue siendo válido tras rotar. Debe ser menor que la rotación.', N'segundos', N'Asistencia por QR', 30)
    ) AS v (grupo, clave, esEditable, valorMinimo, valorMaximo, grupoMenor, claveMenor, etiqueta, descripcion, unidad, categoriaVisual, orden)
    INNER JOIN [dbo].[CatalogoParametro] p ON p.grupo = v.grupo AND p.clave = v.clave
    LEFT JOIN [dbo].[CatalogoParametro] m ON m.grupo = v.grupoMenor AND m.clave = v.claveMenor
) AS Source
ON (Target.parametro = Source.parametro)
WHEN MATCHED THEN
    UPDATE SET Target.esEditable = Source.esEditable, Target.valorMinimo = Source.valorMinimo, Target.valorMaximo = Source.valorMaximo,
               Target.valoresPermitidos = NULL, Target.parametroDebeSerMenorQue = Source.parametroDebeSerMenorQue,
               Target.etiqueta = Source.etiqueta, Target.descripcion = Source.descripcion, Target.unidad = Source.unidad,
               Target.categoriaVisual = Source.categoriaVisual, Target.orden = Source.orden
WHEN NOT MATCHED THEN
    INSERT (parametro, esEditable, valorMinimo, valorMaximo, valoresPermitidos, parametroDebeSerMenorQue, etiqueta, descripcion, unidad, categoriaVisual, orden)
    VALUES (Source.parametro, Source.esEditable, Source.valorMinimo, Source.valorMaximo, NULL, Source.parametroDebeSerMenorQue,
            Source.etiqueta, Source.descripcion, Source.unidad, Source.categoriaVisual, Source.orden);
GO
