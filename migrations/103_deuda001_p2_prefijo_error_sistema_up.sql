-- ============================================================================
-- MIGRACION UP 103: prefijo DBCODE=SYS_001 en errores nativos (DEUDA-001 P2: TD-007 b)
--   ufn_obtener_detalle_error antepone DBCODE=SYS_001| una sola vez al detalle de un error nativo capturado en un CATCH;
--   usp_obtener_mensaje_catalogo deja de anteponerlo por su cuenta. Sin reescribir los CATCH de los SP.
--   Los bloques de objetos son copia literal de schema/. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 103 UP: prefijo DBCODE=SYS_001 en errores nativos (DEUDA-001 P2: TD-007 b)';
GO
-- >>> schema/functions/ufn_obtener_detalle_error.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- DEUDA-001 P2 / TD-007 (b): el detalle de un error nativo capturado en un CATCH sale con el prefijo DBCODE=SYS_001| (una sola vez),
-- como todo rechazo del sistema, para que el backend lo clasifique por codigo y no por texto. Lo usan los CATCH de los SP de comando.
-- Auditoria P2 (I-1): si el error capturado ya lleva su propio codigo (THROW 52xxx / 51000 con DBCODE=<codigo>| lanzado dentro del TRY, o el
-- tecnico de un interno relanzado), se devuelve tal cual: un unico DBCODE al inicio y es el del origen; solo un error nativo sale como SYS_001.
CREATE OR ALTER  FUNCTION [dbo].[ufn_obtener_detalle_error] (@idCorrelacion UNIQUEIDENTIFIER) RETURNS NVARCHAR(MAX) AS
BEGIN     
	DECLARE @tipo AS NVARCHAR(50) = 'ERROR'
	DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION')
	DECLARE @mensajeError NVARCHAR(4000) = ERROR_MESSAGE()
	IF @mensajeError LIKE N'DBCODE=%' RETURN @mensajeError
	RETURN CONCAT('DBCODE=SYS_001|', [dbo].[ufn_obtener_mensaje_desde_plantilla](@idCorrelacionDefecto, @tipo, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(), ERROR_PROCEDURE(), ERROR_LINE(), @mensajeError))
END
GO
-- >>> schema/stored-procedures/usp_obtener_mensaje_catalogo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_obtener_mensaje_catalogo
--
-- Resuelve un codigo del catalogo en el mensaje de usuario y el tecnico ("DBCODE=<codigo>|<detalle>"), con hasta tres
-- parametros de plantilla, y devuelve el tipo y la severidad. Un codigo sin texto configurado devuelve los textos de reserva
-- ("... no configurado para el codigo: <codigo>"), tipo SYSTEM_ERROR y severidad ALTO (usuario) o CRITICO (tecnico).
-- Lo llaman casi todos los SP, por eso su firma no cambia: los parametros @p_* se conservan (excepcion E8 de
-- docs/arquitectura/excepciones-skills-bd.md) y el triplete se completa con @estadoResultado OUTPUT opcional al final.
-- SKILLS-BD lote 3 (2026-11-25): DECLARE en la cabecera, sin ISNULL, PASO n, TRY/CATCH y @estadoResultado; mismos textos.
-- SKILLS-BD lote 16 (2026-11-26): un codigo NULL vuelve a resolverse sin leer CatalogoParametro (DBCODE=DESCONOCIDO aunque falte
-- GENERAL/CADENA_VACIA), como antes del lote 3.
-- ============================================================================
-- SP_SISTEMA (excepcion E1, docs/arquitectura/excepciones-skills-bd.md): utilidad transversal sin ejecutor propio (la llaman otros SP).
CREATE OR ALTER PROCEDURE [dbo].[usp_obtener_mensaje_catalogo]
    @p_codigo                  VARCHAR(100),
    @p_param1                  NVARCHAR(500) = NULL,
    @p_param2                  NVARCHAR(500) = NULL,
    @p_param3                  NVARCHAR(500) = NULL,
    @mensajeUsuarioResultado   NVARCHAR(4000) OUTPUT,
    @mensajeTecnicoResultado   NVARCHAR(4000) OUTPUT,
    @tipoMensajeResultado      VARCHAR(50) = NULL OUTPUT,
    @severidadResultado        VARCHAR(20) = NULL OUTPUT,
    @estadoResultado           BIT = NULL OUTPUT
AS
    DECLARE @codigoLimpio    VARCHAR(100) = IIF(@p_codigo IS NULL, '', TRIM(@p_codigo));
    DECLARE @rawUsuario      NVARCHAR(4000) = NULL;
    DECLARE @rawTecnico      NVARCHAR(4000) = NULL;
    DECLARE @tipoUsr         VARCHAR(50) = NULL;
    DECLARE @sevUsr          VARCHAR(20) = NULL;
    DECLARE @tipoTec         VARCHAR(50) = NULL;
    DECLARE @sevTec          VARCHAR(20) = NULL;
    DECLARE @codigoResultado VARCHAR(100) = IIF(@codigoLimpio = '', 'DESCONOCIDO', @codigoLimpio);
    DECLARE @detalleTecnico  NVARCHAR(3900) = NULL;
BEGIN
    SET NOCOUNT ON;

    -- PASO 1: respuesta inicial
    SET @estadoResultado = 1;

    BEGIN TRY
        -- PASO 2: textos del catalogo (solo vistas)
        SELECT
            @rawUsuario = contenido,
            @tipoUsr    = tipoMensaje,
            @sevUsr     = severidad
        FROM dbo.uv_mensaje_usuario
        WHERE codigo = @codigoLimpio;

        SELECT
            @rawTecnico = contenido,
            @tipoTec    = tipoMensaje,
            @sevTec     = severidad
        FROM dbo.uv_mensaje_tecnico
        WHERE codigo = @codigoLimpio;

        -- PASO 3: mensaje de usuario (texto de reserva si el codigo no esta configurado)
        IF @rawUsuario IS NULL
        BEGIN
            SET @mensajeUsuarioResultado = CONCAT('Mensaje de usuario no configurado para el código: ', @codigoLimpio);
            SET @tipoUsr = 'SYSTEM_ERROR';
            SET @sevUsr  = 'ALTO';
        END
        ELSE
        BEGIN
            SET @mensajeUsuarioResultado = dbo.ufn_reemplazar_plantilla_mensaje(@rawUsuario, @p_param1, @p_param2, @p_param3);
        END

        -- PASO 4: mensaje tecnico (texto de reserva si el codigo no esta configurado)
        IF @rawTecnico IS NULL
        BEGIN
            SET @detalleTecnico = CONCAT('Mensaje técnico no configurado para el código: ', @codigoResultado);
            SET @tipoTec = 'SYSTEM_ERROR';
            SET @sevTec  = 'CRITICO';
        END
        ELSE
        BEGIN
            SET @detalleTecnico = dbo.ufn_reemplazar_plantilla_mensaje(@rawTecnico, @p_param1, @p_param2, @p_param3);
        END

        SET @mensajeTecnicoResultado = CONCAT('DBCODE=', @codigoResultado, '|', @detalleTecnico);

        -- PASO 5: tipo y severidad sin nulos (primero los del mensaje de usuario, luego los del tecnico)
        SET @tipoMensajeResultado = @tipoUsr;
        IF @tipoMensajeResultado IS NULL
        BEGIN
            SET @tipoMensajeResultado = @tipoTec;
        END
        IF @tipoMensajeResultado IS NULL
        BEGIN
            SET @tipoMensajeResultado = 'BUSINESS_ERROR';
        END

        SET @severidadResultado = @sevUsr;
        IF @severidadResultado IS NULL
        BEGIN
            SET @severidadResultado = @sevTec;
        END
        IF @severidadResultado IS NULL
        BEGIN
            SET @severidadResultado = 'MEDIO';
        END
    END TRY
    BEGIN CATCH
        -- PASO 6: error. Este SP es el que resuelve SYS_001 para los demas, asi que no puede llamarse a si mismo:
        -- arma los textos de reserva con el detalle del error (excepcion E8); ufn_obtener_detalle_error ya antepone DBCODE=SYS_001|.
        SET @mensajeUsuarioResultado = CONCAT('Mensaje de usuario no configurado para el código: ', @codigoLimpio);
        SET @mensajeTecnicoResultado = LEFT(dbo.ufn_obtener_detalle_error(NULL), 4000);
        SET @tipoMensajeResultado = 'SYSTEM_ERROR';
        SET @severidadResultado = 'CRITICO';
        SET @estadoResultado = 0;
        -- Transaccion del llamador condenada: se relanza el error original a su CATCH
        IF XACT_STATE() = -1
        BEGIN
            THROW;
        END
    END CATCH
END;
GO
PRINT 'MIGRACION 103 UP: completada';
GO
