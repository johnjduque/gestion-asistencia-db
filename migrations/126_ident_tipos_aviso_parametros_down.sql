-- ============================================================================
-- MIGRACION DOWN 126: V2B-126, tipos de aviso del enlace como parametros (cero datos quemados)
--   Restaura la funcion con los tipos de aviso fijos (version 124) y retira los dos parametros.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 126 DOWN: tipos de aviso del enlace como parametros';
GO
-- >>> schema/functions/ufn_obtener_ultimo_envio_enlace_usuario.sql (version 124)
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- V2B-126 (2026-12-10): ultimo momento (UTC) en que se pidio o se emitio un enlace de verificacion/activacion para el usuario.
-- Antes el reenvio solo miraba el token emitido, y el token se emite al ENTREGAR el aviso; dos "Reenviar enlace" seguidos, antes de que
-- la cola entregara el primero, pasaban los dos. Ahora cuenta tambien el aviso encolado (uv_notificacion_saliente) dirigido al usuario.
-- Devuelve NULL si nunca se envio uno. Los dos tipos de aviso son los que emite el backend (Notificacion.TIPO_VERIFICACION_CORREO y
-- TIPO_ACTIVACION_CUENTA); no son estados de negocio.
CREATE OR ALTER FUNCTION [dbo].[ufn_obtener_ultimo_envio_enlace_usuario] (
    @idUsuario UNIQUEIDENTIFIER
)
RETURNS DATETIME2(0)
AS
BEGIN
    DECLARE @ultimoEnvioUtc DATETIME2(0);

    SELECT @ultimoEnvioUtc = MAX(envios.fechaUtc)
    FROM (
        SELECT t.fechaEmisionUtc AS fechaUtc
        FROM dbo.uv_token_verificacion_correo t
        WHERE t.idUsuario = @idUsuario
        UNION ALL
        SELECT CAST(SWITCHOFFSET(n.creadoEn, 0) AS DATETIME2(0)) AS fechaUtc
        FROM dbo.uv_notificacion_saliente n
        WHERE n.tipo IN ('VERIFICACION_CORREO', 'ACTIVACION_CUENTA')
          AND EXISTS (
                SELECT 1
                FROM OPENJSON(n.destinatarios) WITH (idUsuario UNIQUEIDENTIFIER '$.idUsuario') d
                WHERE d.idUsuario = @idUsuario)
    ) envios;

    RETURN @ultimoEnvioUtc;
END
GO
GO
DELETE FROM [dbo].[CatalogoParametro] WHERE grupo = 'VERIFICACION_CORREO' AND clave IN ('TIPO_AVISO_VERIFICACION', 'TIPO_AVISO_ACTIVACION');
GO

PRINT 'MIGRACION 126 DOWN: completada';
GO
