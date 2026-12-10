-- ============================================================================
-- MIGRACION UP 124: V2B-126, el reenvio del enlace de verificacion/activacion respeta la espera minima aunque el aviso aun no se entregue
--   Crea ufn_obtener_ultimo_envio_enlace_usuario (ultimo token emitido o aviso encolado del usuario) y la usan
--   usp_consultar_reenvio_verificacion_correo y usp_consultar_reenvio_activacion_cuenta (CREATE OR ALTER, misma firma).
--   Down: 124_ident_reenvio_espera_down.sql.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 124 UP: reenvio del enlace con espera minima sobre el aviso encolado';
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

-- >>> schema/stored-procedures/usp_consultar_reenvio_verificacion_correo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- IDENT-001: elegibilidad del reenvio del enlace de verificacion. Valida RBAC (DOCENTE o COORDINADOR), ambito
-- (docente titular del grupo o coordinador del programa del grupo), que el estudiante pertenezca al grupo, que su correo
-- no este verificado (VCE_005) y la espera minima desde la ultima emision (VCE_003, parametro REENVIO_ESPERA_MINUTOS).
-- Devuelve una fila con el usuario del estudiante; el backend registra entonces el aviso. Los rechazos se propagan con
-- THROW 51000 y mensaje "DBCODE=<codigo>|..." (como usp_consultar_detalle_solicitud_revision_docente).
-- READ_QUERY_RESULTSET: NON_GOLDEN_PATH_EXTENSION (ver test/test_contract_closure.sql).
-- SKILLS-BD lote 8 (2026-11-26): ambito, estudiante, usuario y tokens por uv_grupo, uv_docente_identidad, uv_grupo_programa, uv_programa, uv_coordinador_identidad, uv_estudiante_programa, uv_estudiante_identidad, uv_estudiante_grupo, uv_usuario y uv_token_verificacion_correo (antes, las tablas); IF con BEGIN/END y TRY/CATCH de lectura que relanza. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_reenvio_verificacion_correo]
(
    @idGrupo           UNIQUEIDENTIFIER,
    @idEstudiante      UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @enAmbito           BIT = 0;
    DECLARE @idUsuarioEstudiante UNIQUEIDENTIFIER;
    DECLARE @correoConfirmado    BIT;
    DECLARE @ultimaEmisionUtc    DATETIME2(0);
    DECLARE @esperaMinutos       INT;
    DECLARE @codigoRechazo       VARCHAR(20) = NULL;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: correlacion y ejecutor obligatorios
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idGrupo IS NULL OR @idEstudiante IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/idGrupo/idEstudiante',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: RBAC del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutor,
                @codigoPerfilRequerido = 'DO,CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3: ambito jerarquico (titular del grupo o coordinador del programa del grupo) y pertenencia del estudiante
        IF @estadoResultado = 1
        BEGIN
            IF EXISTS (
                SELECT 1
                FROM dbo.uv_grupo g
                INNER JOIN dbo.uv_docente_identidad d ON d.id = g.idDocente
                WHERE g.id = @idGrupo AND d.idUsuario = @idUsuarioEjecutor
            )
            OR EXISTS (
                SELECT 1
                FROM dbo.uv_grupo g
                INNER JOIN dbo.uv_grupo_programa gpx ON gpx.idGrupo = g.id   -- CULM-001 B2NM: vigencia S1
                INNER JOIN dbo.uv_programa pr ON pr.id = gpx.idPrograma
                INNER JOIN dbo.uv_coordinador_identidad c ON c.id = pr.idCoordinador
                WHERE g.id = @idGrupo AND c.idUsuario = @idUsuarioEjecutor
                  AND EXISTS (SELECT 1 FROM dbo.uv_estudiante_programa epx WHERE epx.idEstudiante = @idEstudiante AND epx.idPrograma = pr.id)
            )
            BEGIN
                SET @enAmbito = 1;
            END

            SELECT @idUsuarioEstudiante = e.idUsuario
            FROM dbo.uv_estudiante_identidad e
            INNER JOIN dbo.uv_estudiante_grupo eg ON eg.idEstudiante = e.id AND eg.idGrupo = @idGrupo
            WHERE e.id = @idEstudiante;

            IF @enAmbito = 0 OR @idUsuarioEstudiante IS NULL
            BEGIN
                SET @codigoRechazo = 'VCE_004';
            END
        END

        -- PASO 4: correo aun sin verificar y espera minima
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SELECT @correoConfirmado = u.correoConfirmado FROM dbo.uv_usuario u WHERE u.id = @idUsuarioEstudiante;

            IF @correoConfirmado = 1
            BEGIN
                SET @codigoRechazo = 'VCE_005';
            END
            ELSE
            BEGIN
                SET @esperaMinutos = dbo.ufn_obtener_parametro_int(NULL, 'VERIFICACION_CORREO', 'REENVIO_ESPERA_MINUTOS');
                SET @ultimaEmisionUtc = dbo.ufn_obtener_ultimo_envio_enlace_usuario(@idUsuarioEstudiante);
                IF @ultimaEmisionUtc IS NOT NULL AND @ultimaEmisionUtc > DATEADD(MINUTE, -@esperaMinutos, SYSUTCDATETIME())
                BEGIN
                    SET @codigoRechazo = 'VCE_003';
                END
            END
        END

        -- PASO 5: rechazo por codigo y THROW 51000 (DBCODE); si pasa, una fila con el usuario del estudiante
        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SELECT @idUsuarioEstudiante AS idUsuario;
    END TRY
    BEGIN CATCH
        -- PASO 6: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo de validacion,
        -- se propaga al llamador, que lo traduce a SYS_001 (sin triplete propio).
        THROW;
    END CATCH
END;
GO

-- >>> schema/stored-procedures/usp_consultar_reenvio_activacion_cuenta.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
-- ============================================================================
-- IDENT-002: elegibilidad del reenvio del enlace de activacion de una cuenta registrada por otra persona (decano,
-- coordinador, docente o estudiante). Valida RBAC (ADMINISTRADOR, DECANO o COORDINADOR), que el usuario destino exista,
-- que su correo no este verificado (ACT_002: la cuenta ya esta activa) y la espera minima desde la ultima emision
-- (VCE_003, parametro VERIFICACION_CORREO/REENVIO_ESPERA_MINUTOS). AUD-BD A-1: el alcance jerarquico (decano: su facultad;
-- coordinador: su programa; administrador: toda la institucion) se fuerza DENTRO del SP (SEC_002, antes de revelar si el
-- destino existe o esta activo), con las mismas reglas que InstitutionalScopePort.canGestionarCuenta de la aplicacion. Devuelve una fila con el usuario destino; el backend registra entonces el aviso.
-- Los rechazos se propagan con THROW 51000 y mensaje "DBCODE=<codigo>|..." (como usp_consultar_reenvio_verificacion_correo).
-- READ_QUERY_RESULTSET: NON_GOLDEN_PATH_EXTENSION (ver test/test_contract_closure.sql).
-- SKILLS-BD lote 3 (2026-11-25): lecturas desde uv_usuario_autenticacion y uv_token_verificacion_correo (antes, tablas base),
-- IF con BEGIN/END y TRY/CATCH (el rechazo sigue saliendo con THROW 51000); mismo comportamiento.
-- ============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_consultar_reenvio_activacion_cuenta]
(
    @idUsuario         UNIQUEIDENTIFIER,
    @idUsuarioEjecutor UNIQUEIDENTIFIER,
    @idCorrelacion     UNIQUEIDENTIFIER
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');

    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

    DECLARE @correoConfirmado BIT;
    DECLARE @ultimaEmisionUtc DATETIME2(0);
    DECLARE @esperaMinutos    INT;
    DECLARE @codigoRechazo    VARCHAR(20) = NULL;
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        -- PASO 1: correlacion y parametros obligatorios
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        IF @estadoResultado = 1 AND (@idUsuarioEjecutor IS NULL OR @idUsuario IS NULL)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002', @p_param1 = 'idUsuarioEjecutor/idUsuario',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2: RBAC del ejecutor (quien puede registrar cuentas de otras personas)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutor,
                @codigoPerfilRequerido = 'AD,DE,CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2B (AUD-BD A-1): alcance jerarquico del ejecutor sobre el usuario destino. El administrador gestiona cualquier cuenta; el
        --          decano las de coordinadores, docentes y estudiantes de su facultad; el coordinador las de docentes y estudiantes de su
        --          programa. Fuera del ambito el rechazo es SEC_002, igual para un destino inexistente (no revela existencia).
        IF @estadoResultado = 1
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_administrador a WHERE a.idUsuario = @idUsuarioEjecutor AND a.estaActivoUsuario = 1)
           AND NOT EXISTS (
                SELECT 1 FROM dbo.uv_decano d
                WHERE d.idUsuario = @idUsuarioEjecutor AND d.estaActivoDecano = 1 AND (
                    EXISTS (SELECT 1 FROM dbo.uv_coordinador c WHERE c.idUsuario = @idUsuario AND c.idFacultad = d.idFacultad)
                    OR EXISTS (SELECT 1 FROM dbo.uv_docente_programa dp WHERE dp.idUsuario = @idUsuario AND dp.idFacultad = d.idFacultad)
                    OR EXISTS (
                        SELECT 1 FROM dbo.uv_estudiante_programa ep
                        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = ep.idEstudiante
                        INNER JOIN dbo.uv_programa p ON p.id = ep.idPrograma
                        WHERE ei.idUsuario = @idUsuario AND p.idFacultad = d.idFacultad)))
           AND NOT EXISTS (
                SELECT 1 FROM dbo.uv_coordinador cc
                WHERE cc.idUsuario = @idUsuarioEjecutor AND cc.estaActivoCoordinador = 1 AND (
                    EXISTS (SELECT 1 FROM dbo.uv_docente_programa dp WHERE dp.idUsuario = @idUsuario AND dp.idPrograma = cc.idPrograma)
                    OR EXISTS (
                        SELECT 1 FROM dbo.uv_estudiante_programa ep
                        INNER JOIN dbo.uv_estudiante_identidad ei ON ei.id = ep.idEstudiante
                        WHERE ei.idUsuario = @idUsuario AND ep.idPrograma = cc.idPrograma)))
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'SEC_002',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 3: usuario destino existente y activo (VCE_007)
        IF @estadoResultado = 1
        BEGIN
            SELECT @correoConfirmado = u.correoConfirmado FROM dbo.uv_usuario_autenticacion u WHERE u.idUsuario = @idUsuario AND u.estaActivoUsuario = 1;
            IF @correoConfirmado IS NULL
            BEGIN
                SET @codigoRechazo = 'VCE_007';
            END
        END

        -- PASO 4: cuenta aun sin activar (ACT_002) y espera minima entre envios (VCE_003)
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            IF @correoConfirmado = 1
            BEGIN
                SET @codigoRechazo = 'ACT_002';
            END
            ELSE
            BEGIN
                SET @esperaMinutos = dbo.ufn_obtener_parametro_int(NULL, 'VERIFICACION_CORREO', 'REENVIO_ESPERA_MINUTOS');
                SET @ultimaEmisionUtc = dbo.ufn_obtener_ultimo_envio_enlace_usuario(@idUsuario);
                IF @ultimaEmisionUtc IS NOT NULL AND @ultimaEmisionUtc > DATEADD(MINUTE, -@esperaMinutos, SYSUTCDATETIME())
                BEGIN
                    SET @codigoRechazo = 'VCE_003';
                END
            END
        END

        -- PASO 5: traducir el rechazo a su mensaje de catalogo
        IF @estadoResultado = 1 AND @codigoRechazo IS NOT NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 6: rechazo => THROW 51000; exito => una fila con el usuario destino
        IF @estadoResultado = 0
        BEGIN
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        SELECT @idUsuario AS idUsuario;
    END TRY
    BEGIN CATCH
        -- PASO 7: consulta de lectura (READ_QUERY_RESULTSET): el error, incluido el rechazo del paso 6, se propaga al llamador
        THROW;
    END CATCH
END;
GO

PRINT 'MIGRACION 124 UP: completada';
GO
