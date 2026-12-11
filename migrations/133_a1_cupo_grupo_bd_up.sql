-- ============================================================================
-- MIGRACION UP 133: El cupo de un grupo menor o igual que cero se rechaza tambien en la BD (A1)
--   usp_actualizar_grupo rechaza con ERR_CUPO_GRUPO_INVALIDO un cupo menor o igual que cero (antes se ignoraba). Requiere la 130 (mensaje). Down: 133_a1_cupo_grupo_bd_down.sql. Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 133 UP: El cupo de un grupo menor o igual que cero se rechaza tambien en la BD (A1)';
GO
-- >>> schema/stored-procedures/usp_actualizar_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- SKILLS-BD lote 5 (2026-11-26): IF de una sentencia con BEGIN/END; estado de matricula por uv_estado_estudiante_grupo. Lecturas con UPDLOCK siguen en tabla. Misma firma y codigos.
CREATE OR ALTER PROCEDURE [dbo].[usp_actualizar_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @codigo                  INT,
    @nombre                  NVARCHAR(50),
    @idDocente               UNIQUEIDENTIFIER,
    @cupoMaximo              INT,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto           UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDocenteDefecto         UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDocente, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDefecto            NVARCHAR(50)     = TRIM(@nombre);

    DECLARE @idAsigCurrent        UNIQUEIDENTIFIER;
    DECLARE @idPeriodoCurrent     UNIQUEIDENTIFIER;
    DECLARE @estudiantesActivos   INT;
    DECLARE @ejecutorEsCoordinador BIT = 0;   -- SES-GEN-01 H-06: salida de la validacion de ambito
    DECLARE @idDocenteTitular      UNIQUEIDENTIFIER;
    DECLARE @transaccionPropia     BIT = 0;           -- AUD-BD A-2: la transaccion la abre este SP solo si no habia una externa
    DECLARE @grupoBloqueado        UNIQUEIDENTIFIER;
    DECLARE @estadoMatriculaActiva UNIQUEIDENTIFIER;

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- AUD-BD A-2
    BEGIN TRY
        -- PASO 1: Validación de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno 
            @idCorrelacion = @idCorrelacionDefecto, 
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, 
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT, 
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 1.5: Validación de perfil RBAC del usuario ejecutor si es suministrado
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_002',
                @p_param1 = 'idUsuarioEjecutor',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'CD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2: Validar existencia del grupo en uv_grupo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 
                @idAsigCurrent = idAsignatura,
                @idPeriodoCurrent = idPeriodoAcademico
            FROM [dbo].[uv_grupo] 
            WHERE id = @idGrupoDefecto;

            IF @idAsigCurrent IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VAL_002',
                    @p_param1 = 'Grupo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2B (SES-GEN-01 H-06, cierra SECURITY_FINDING-GRP-001): el coordinador solo edita grupos de los programas que coordina (SEC_002).
        --          Antes el ambito solo lo validaba usp_guardar_horarios_grupo, y solo cuando llegaban franjas.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_gestion_grupo_coordinador_o_titular_interno
                @idGrupo = @idGrupoDefecto,
                @idUsuarioEjecutor = @idUsuarioEjecutor,
                @idCorrelacion = @idCorrelacionDefecto,
                @ejecutorEsCoordinador = @ejecutorEsCoordinador OUTPUT,
                @idDocenteTitular = @idDocenteTitular OUTPUT,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;

            -- Solo el coordinador edita grupos: un titular que no coordina el programa no pasa (el PASO 1.5 ya exige el perfil COORDINADOR)
            IF @estadoResultado = 1 AND @ejecutorEsCoordinador = 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SEC_002',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2C (AUD-BD A-2): desde aqui hasta el UPDATE todo ocurre en una transaccion con la fila del grupo y sus matriculas activas
        --          bloqueadas (UPDLOCK, HOLDLOCK): una matricula concurrente no puede dejar cupo < matriculados entre la validacion y el UPDATE.
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END

            SELECT @grupoBloqueado = g.id
            FROM dbo.Grupo g WITH (UPDLOCK, HOLDLOCK)
            WHERE g.id = @idGrupoDefecto;
        END

        -- PASO 3: Validar docente si se modifica (se usa el parámetro crudo: @idDocenteDefecto
        -- resuelve a un GUID centinela vía ufn_obtener_parametro_guid incluso cuando no se envía)
        IF @estadoResultado = 1 AND @idDocente IS NOT NULL
        BEGIN
            EXEC dbo.usp_validar_docente_exista_por_id_interno
                @idDocente = @idDocenteDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3B (HU093/D12): un titular NUEVO no puede tener su vinculo con el programa inactivado.
        -- Si el titular no cambia no se revalida (editar cupo u otros datos de un grupo ya asignado sigue permitido).
        IF @estadoResultado = 1 AND @idDocente IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM [dbo].[uv_grupo] WHERE id = @idGrupoDefecto AND idDocente = @idDocenteDefecto)
        BEGIN
            EXEC dbo.usp_validar_docente_vinculo_activo_programa_interno
                @idDocente = @idDocenteDefecto,
                @idAsignatura = @idAsigCurrent,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3C: un docente no puede tener dos grupos a la misma hora. Si el titular cambia, los horarios
        -- del grupo no pueden cruzarse con los de otro grupo del nuevo titular en el mismo período (HOR_002).
        IF @estadoResultado = 1 AND @idDocente IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM [dbo].[uv_grupo] WHERE id = @idGrupoDefecto AND idDocente = @idDocenteDefecto)
        BEGIN
            EXEC dbo.usp_validar_cruce_horario_docente_interno
                @idDocente = @idDocenteDefecto,
                @idGrupo = @idGrupoDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3B (DEC-073): el codigo del grupo es un entero mayor que cero (ERR_CODIGO_GRUPO_INVALIDO); 0 o negativo no se
        --          ignora en silencio.
        IF @estadoResultado = 1 AND @codigo IS NOT NULL AND @codigo <= 0
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ERR_CODIGO_GRUPO_INVALIDO',
                @p_param1 = @codigo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Validar conflicto de unicidad de código
        IF @estadoResultado = 1 AND @codigo IS NOT NULL AND @codigo > 0
        BEGIN
            IF EXISTS (
                SELECT 1 FROM [dbo].[uv_grupo]
                WHERE idAsignatura = @idAsigCurrent AND idPeriodoAcademico = @idPeriodoCurrent AND codigo = @codigo AND id <> @idGrupoDefecto
            )
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GRUP_004',
                    @p_param1 = 'Grupo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 4D (A1, migracion 133): el cupo es opcional, pero si llega debe ser mayor que cero (ERR_CUPO_GRUPO_INVALIDO); antes un cupo menor o
        --          igual que cero se ignoraba en silencio y solo lo rechazaba la peticion HTTP.
        IF @estadoResultado = 1 AND @cupoMaximo IS NOT NULL AND @cupoMaximo <= 0
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ERR_CUPO_GRUPO_INVALIDO',
                @p_param1 = @cupoMaximo,
                @p_param2 = @idGrupoDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: Validar que el nuevo cupo máximo no sea inferior a la ocupación actual del grupo
        IF @estadoResultado = 1 AND @cupoMaximo IS NOT NULL AND @cupoMaximo > 0
        BEGIN
            SELECT @estadoMatriculaActiva = e.id FROM dbo.uv_estado_estudiante_grupo e WHERE e.codigo = 'A';

            -- Lectura bloqueante en tablas base (la vista uv_estadistica_grupo no admite hints): rango de matriculas del grupo bajo UPDLOCK, HOLDLOCK
            SELECT @estudiantesActivos = COUNT(1)
            FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
            WHERE eg.grupo = @idGrupoDefecto AND eg.estado = @estadoMatriculaActiva;

            IF @estudiantesActivos IS NOT NULL AND @cupoMaximo < @estudiantesActivos
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ERR_CUPO_INFERIOR_OCUPACION',
                    @p_param1 = @idGrupoDefecto,
                    @p_param2 = @cupoMaximo,
                    @p_param3 = @estudiantesActivos,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 6: Actualización del Grupo
        IF @estadoResultado = 1
        BEGIN
            UPDATE dbo.Grupo
            SET codigo = CASE WHEN @codigo IS NOT NULL AND @codigo > 0 THEN @codigo ELSE codigo END,
                nombre = CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE nombre END,
                docente = CASE WHEN @idDocente IS NOT NULL THEN @idDocenteDefecto ELSE docente END,
                cantidadEstudiantes = CASE WHEN @cupoMaximo IS NOT NULL AND @cupoMaximo > 0 THEN @cupoMaximo ELSE cantidadEstudiantes END
            WHERE id = @idGrupoDefecto;

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_005',   -- BD-10: actualizacion (antes GEN_004 'registrado(a)' al EDITAR un grupo)
                @p_param1 = 'Grupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

        -- Cierre de la transaccion propia: confirma el UPDATE; las ramas de rechazo no escriben y solo liberan el bloqueo
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoResultado = 1
            BEGIN
                COMMIT TRANSACTION;
            END
            ELSE ROLLBACK TRANSACTION;
        END

    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 AND @transaccionPropia = 1
        BEGIN
            ROLLBACK TRANSACTION;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    -- BLOQUE FINAL: Retorno unificado de resultados
    SELECT 
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
GO
PRINT 'MIGRACION 133 UP: completada';
GO
