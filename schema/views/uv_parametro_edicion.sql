USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 D.3 (CONTRACT v2 §4.2, HU168): parametros activos con su regla de edicion y su ultimo cambio. Una fila por
-- parametro activo. esEditable es efectivo: fila de edicion con esEditable = 1 Y grupo fuera de PARAMETROS/GRUPOS_NO_EDITABLES
-- (un grupo protegido nunca es editable aunque la fila lo diga). Sin fila de edicion: etiqueta = clave, descripcion vacia,
-- categoriaVisual = grupo y esEditable = 0. Solo la leen los SP usp_consultar_parametros_paginado y usp_actualizar_parametro.
CREATE OR ALTER VIEW [dbo].[uv_parametro_edicion]
AS
SELECT  p.id,
        p.grupo,
        p.clave,
        p.valor,
        p.valorDefecto,
        p.tipoDato,
        esEditable = CAST(CASE WHEN CASE WHEN e.esEditable IS NULL THEN 0 ELSE e.esEditable END = 1 AND g.esGrupoProtegido = 0 THEN 1 ELSE 0 END AS BIT),
        e.valorMinimo,
        e.valorMaximo,
        e.valoresPermitidos,
        etiqueta = CASE WHEN e.etiqueta IS NULL THEN CAST(p.clave AS NVARCHAR(120)) ELSE e.etiqueta END,
        descripcion = CASE WHEN e.descripcion IS NULL THEN N'' ELSE e.descripcion END,
        e.unidad,
        categoriaVisual = CASE WHEN e.categoriaVisual IS NULL THEN CAST(p.grupo AS NVARCHAR(60)) ELSE e.categoriaVisual END,
        orden = CASE WHEN e.orden IS NULL THEN CAST(0 AS SMALLINT) ELSE e.orden END,
        p.fechaModificacion,
        fechaUltimoCambioUtc = c.fechaCambioUtc,
        nombreUltimoActor = c.nombreEjecutor,
        esGrupoProtegido = g.esGrupoProtegido,
        e.parametroDebeSerMenorQue
FROM    dbo.uv_parametro p
LEFT JOIN dbo.CatalogoParametroEdicion e
ON      e.parametro = p.id
CROSS APPLY (
        SELECT esGrupoProtegido = CAST(CASE WHEN EXISTS (SELECT 1 FROM STRING_SPLIT(dbo.ufn_obtener_parametro('PARAMETROS', 'GRUPOS_NO_EDITABLES'), ',') n
                                                   WHERE TRIM(n.value) = p.grupo) THEN 1 ELSE 0 END AS BIT)
) g
OUTER APPLY (
        SELECT TOP 1 cp.fechaCambioUtc, nombreEjecutor = u.nombreCompleto
        FROM    dbo.CambioParametro cp
        LEFT JOIN dbo.uv_usuario u
        ON      u.id = cp.idUsuarioEjecutor
        WHERE   cp.parametro = p.id
        ORDER BY cp.fechaCambioUtc DESC, cp.id
) c;
GO
