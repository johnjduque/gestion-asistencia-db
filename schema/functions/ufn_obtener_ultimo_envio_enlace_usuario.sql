USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- V2B-126 (2026-12-10): ultimo momento (UTC) en que se pidio o se emitio un enlace de verificacion/activacion para el usuario.
-- Antes el reenvio solo miraba el token emitido, y el token se emite al ENTREGAR el aviso; dos "Reenviar enlace" seguidos, antes de que
-- la cola entregara el primero, pasaban los dos. Ahora cuenta tambien el aviso encolado (uv_notificacion_saliente) dirigido al usuario.
-- Devuelve NULL si nunca se envio uno. Los dos tipos de aviso que emite el backend se leen de los parametros
-- VERIFICACION_CORREO/TIPO_AVISO_VERIFICACION y TIPO_AVISO_ACTIVACION (migracion 126; sin literales en T-SQL).
CREATE OR ALTER FUNCTION [dbo].[ufn_obtener_ultimo_envio_enlace_usuario] (
    @idUsuario UNIQUEIDENTIFIER
)
RETURNS DATETIME2(0)
AS
BEGIN
    DECLARE @ultimoEnvioUtc DATETIME2(0);
    DECLARE @tipoVerificacion VARCHAR(60) = dbo.ufn_obtener_parametro_texto(NULL, 'VERIFICACION_CORREO', 'TIPO_AVISO_VERIFICACION');
    DECLARE @tipoActivacion VARCHAR(60) = dbo.ufn_obtener_parametro_texto(NULL, 'VERIFICACION_CORREO', 'TIPO_AVISO_ACTIVACION');

    SELECT @ultimoEnvioUtc = MAX(envios.fechaUtc)
    FROM (
        SELECT t.fechaEmisionUtc AS fechaUtc
        FROM dbo.uv_token_verificacion_correo t
        WHERE t.idUsuario = @idUsuario
        UNION ALL
        SELECT CAST(SWITCHOFFSET(n.creadoEn, 0) AS DATETIME2(0)) AS fechaUtc
        FROM dbo.uv_notificacion_saliente n
        WHERE n.tipo IN (@tipoVerificacion, @tipoActivacion)
          AND EXISTS (
                SELECT 1
                FROM OPENJSON(n.destinatarios) WITH (idUsuario UNIQUEIDENTIFIER '$.idUsuario') d
                WHERE d.idUsuario = @idUsuario)
    ) envios;

    RETURN @ultimoEnvioUtc;
END
GO
