-- ============================================================================
-- MIGRACION UP 126: V2B-126, tipos de aviso del enlace como parametros (cero datos quemados)
--   Siembra VERIFICACION_CORREO/TIPO_AVISO_VERIFICACION y TIPO_AVISO_ACTIVACION y hace que
--   ufn_obtener_ultimo_envio_enlace_usuario los lea en lugar de usar literales.
--   Down: 126_ident_tipos_aviso_parametros_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 126 UP: tipos de aviso del enlace como parametros';
GO
-- >>> schema/seed/27_parametros_ident001.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- IDENT-001: parametros del dominio institucional del estudiante y de la verificacion del correo (idempotente).
-- El dominio incluye el '@' y es la unica fuente de verdad (SP, backend y frontend la leen de aqui).
MERGE INTO [dbo].[CatalogoParametro] AS Target
USING (VALUES
    ('REGISTRO', 'DOMINIO_CORREO_ESTUDIANTE', N'@uco.edu.co', 'STRING', N'@uco.edu.co'),
    ('VERIFICACION_CORREO', 'TTL_HORAS', N'24', 'INT', N'24'),
    ('VERIFICACION_CORREO', 'REENVIO_ESPERA_MINUTOS', N'5', 'INT', N'5'),
    ('VERIFICACION_CORREO', 'TIPO_AVISO_VERIFICACION', N'VERIFICACION_CORREO', 'STRING', N'VERIFICACION_CORREO'),
    ('VERIFICACION_CORREO', 'TIPO_AVISO_ACTIVACION', N'ACTIVACION_CUENTA', 'STRING', N'ACTIVACION_CUENTA')
) AS Source (grupo, clave, valor, tipoDato, valorDefecto)
ON (Target.grupo = Source.grupo AND Target.clave = Source.clave)
WHEN MATCHED THEN
    UPDATE SET Target.tipoDato = Source.tipoDato, Target.valorDefecto = Source.valorDefecto, Target.fechaModificacion = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (grupo, clave, valor, tipoDato, valorDefecto, estaActivo, fechaCreacion, fechaModificacion)
    VALUES (Source.grupo, Source.clave, Source.valor, Source.tipoDato, Source.valorDefecto, 1, SYSUTCDATETIME(), SYSUTCDATETIME());
GO
GO
-- >>> schema/functions/ufn_obtener_ultimo_envio_enlace_usuario.sql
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
GO

PRINT 'MIGRACION 126 UP: completada';
GO
