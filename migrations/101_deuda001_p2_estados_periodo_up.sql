-- ============================================================================
-- MIGRACION UP 101: estados de periodo por parametro (DEUDA-001 P2: TD-115)
--   uv_periodo_academico y sus cuatro consumidores (usp_crear_grupo, usp_ejecutar_cierre_masivo_periodo, usp_previsualizar_horario_grupo,
--   usp_toggle_estado_asignatura) resuelven PLANEACION, ACTIVO y CERRADO con PERIODO/ESTADO_* (migracion 100), sin literales.
--   Los bloques de objetos son copia literal de schema/ (CREATE OR ALTER: conserva los permisos). Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION 101 UP: estados de periodo por parametro (DEUDA-001 P2: TD-115)';
GO
-- >>> schema/views/uv_periodo_academico.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CIERRE-W2A (punto 4): `estado` resuelto en la base con la fecha local institucional (TIEMPO/ZONA_HORARIA_SQLSERVER), igual que
-- uv_grupo: aun no inicia, vigente hoy o ya termino. El cliente no deduce el estado con su reloj.
-- DEUDA-001 P2 / TD-115: los tres valores salen de CatalogoParametro (PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO y ESTADO_CERRADO;
-- seed 90), sin literales; los SP que comparan el estado leen los mismos parametros con la misma funcion (auditoria P2 I-3: sin
-- parametro la vista da cadena vacia, igual que ufn_obtener_parametro, y los consumidores fallan cerrado con CAT_009).
CREATE OR ALTER  VIEW [dbo].[uv_periodo_academico]
AS
SELECT		id = pa.id,
			idInstitucion = i.id,
			nombreInstitucion = i.nombre,
			nombre = pa.nombre,
			codigo = pa.codigo,
			fechaInicio = pa.fechaInicio,
			fechaFin = pa.fechaFin,
			anio = pa.anio,
			estado = CASE WHEN t.fechaLocalInstitucional < pa.fechaInicio THEN e.estadoPlaneacion
			              WHEN t.fechaLocalInstitucional > pa.fechaFin THEN e.estadoCerrado
			              ELSE e.estadoActivo END

FROM		PeriodoAcademico pa
INNER JOIN	uv_institucion i
ON			pa.institucion = i.id
CROSS APPLY (
    SELECT fechaLocalInstitucional = CAST(
        SYSUTCDATETIME() AT TIME ZONE 'UTC' AT TIME ZONE COALESCE(
            (SELECT TOP 1 valor
             FROM dbo.CatalogoParametro
             WHERE grupo = 'TIEMPO'
               AND clave = 'ZONA_HORARIA_SQLSERVER'
               AND estaActivo = 1),
            'SA Pacific Standard Time'
        ) AS DATE
    )
) t
CROSS APPLY (
    SELECT estadoPlaneacion = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20)),
           estadoActivo     = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20)),
           estadoCerrado    = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20))
) e
GO
-- >>> schema/stored-procedures/usp_crear_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- CULM-001 / DEC-065 (4): solo el COORDINADOR crea grupos; el DOCENTE recibe SEC_001 (perfil requerido COORDINADOR).
-- HU074 (migracion 58): una asignatura inactiva se rechaza con ASI_010 (usp_validar_asignatura_activa_interno). Desde el PASO 2B
-- hasta el INSERT todo ocurre en una transaccion con la fila de dbo.Asignatura bloqueada (UPDLOCK, HOLDLOCK): una inactivacion
-- simultanea (usp_toggle_estado_asignatura toma el mismo bloqueo) espera o se ve. Si el llamador ya tiene transaccion, se usa la suya.
-- DEC-076 + SES-GEN-01 DR-06 (2026-11-20): @idPeriodoAcademico NULL = pedido explicito del periodo en curso (ACTIVO con el inicio
-- mas reciente o, si no hay, el proximo en PLANEACION; si no hay ninguno: VAL_002); un id informado e inexistente se rechaza con
-- VAL_002 sin sustituirlo. El periodo resuelto o recibido debe estar vigente, no cerrado (fechaCierreUtc nula) y ser de la
-- institucion de los programas del coordinador (PASO 3B, uv_periodo_academico_cierre): si no, PER_010.
-- DEC-077 (2026-11-20): el grupo guarda su programa responsable: un programa de la asignatura que coordina el ejecutor
-- (@idProgramaResponsable, o el primero por nombre si viene NULL). Si el coordinador no coordina ningun programa de la
-- asignatura, o el programa indicado no es uno de ellos: SEC_002. SES-GEN-01 (migracion 64): la asignatura debe tener un vinculo
-- activo con un plan activo (ASI_014); no se exige custodiar todos sus programas: DEC-077 sustituye esa regla.
-- SKILLS-BD lote 5 (2026-11-26): IF de una sentencia con BEGIN/END; orden de programas por uv_programa. Misma firma, resultset y codigos.
CREATE OR ALTER PROCEDURE [dbo].[usp_crear_grupo]
(
    @idGrupo                 UNIQUEIDENTIFIER,
    @idAsignatura            UNIQUEIDENTIFIER,
    @idPeriodoAcademico      UNIQUEIDENTIFIER,
    @codigo                  INT,
    @nombre                  NVARCHAR(50),
    @idDocente               UNIQUEIDENTIFIER,
    @idCorrelacion           UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL,
    @idProgramaResponsable   UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto      UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idGrupoDefecto            UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idGrupo, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idAsignaturaDefecto       UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idAsignatura, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idPeriodoAcademicoDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idPeriodoAcademico, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idDocenteDefecto          UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idDocente, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @nombreDefecto             NVARCHAR(50)     = TRIM(@nombre);

    DECLARE @idPeriodoResolved         UNIQUEIDENTIFIER = @idPeriodoAcademicoDefecto;
    DECLARE @capacidadMaximaDefecto    INT;
    DECLARE @idProgramaResponsableResuelto UNIQUEIDENTIFIER;
    DECLARE @transaccionPropia         BIT = 0;
    DECLARE @nombrePeriodoRechazo      NVARCHAR(500);
    DECLARE @estadoPeriodoPlaneacion   VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_PLANEACION') AS VARCHAR(20));
    DECLARE @estadoPeriodoActivo       VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_ACTIVO') AS VARCHAR(20));
    DECLARE @estadoPeriodoCerrado      VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20));

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- Auditoria P2 (I-3): sin PERIODO/ESTADO_* la vista no distingue estados; se rechaza (falla cerrado) en vez de dejar pasar la operacion.
        IF @estadoPeriodoPlaneacion = '' OR @estadoPeriodoActivo = '' OR @estadoPeriodoCerrado = ''
        BEGIN
            THROW 52801, 'DBCODE=CAT_009|PERIODO_ESTADOS_NO_CONFIGURADOS: faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO.', 1;
        END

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

        -- PASO 1.6 (DEC-065 (4)): solo el COORDINADOR crea grupos (el docente ya no los crea; el PASO 1.5 lo rechaza con SEC_001)

        -- PASO 2: Validar asignatura en uv_asignatura
        IF @estadoResultado = 1
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM [dbo].[uv_asignatura] WHERE id = @idAsignaturaDefecto)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VAL_002',
                    @p_param1 = 'Asignatura',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 2B (HU074): una asignatura inactiva no se usa para crear grupos (ASI_010). Abre la transaccion (si el llamador no
        --          tiene una) y bloquea la fila de la asignatura hasta el INSERT del PASO 7.
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END

            EXEC dbo.usp_validar_asignatura_activa_interno
                @idAsignatura = @idAsignaturaDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT,
                @bloquearFila = 1;
        END

        -- PASO 2C (SES-GEN-01 B1): la asignatura debe tener un vinculo activo con un plan activo (ASI_014).
        IF @estadoResultado = 1
           AND NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                           WHERE v.idAsignatura = @idAsignaturaDefecto
                             AND v.estaActivoVinculo = 1 AND v.estaActivoPlan = 1 AND v.estaActivaAsignatura = 1)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ASI_014',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 2D (DEC-077): programa responsable = un programa de la asignatura con vinculo activo que coordina el ejecutor.
        --          usp_validar_gestion_asignatura_coordinador_interno da SEC_002 si no coordina ninguno.
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_gestion_asignatura_coordinador_interno
                @idAsignatura = @idAsignaturaDefecto,
                @idUsuarioEjecutor = @idUsuarioEjecutorDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        IF @estadoResultado = 1
        BEGIN
            SELECT TOP (1) @idProgramaResponsableResuelto = v.idPrograma
            FROM dbo.uv_asignatura_plan_estudio v
            INNER JOIN dbo.ufn_programas_coordinador(@idUsuarioEjecutorDefecto) cp ON cp.idPrograma = v.idPrograma
            INNER JOIN dbo.uv_programa p ON p.id = v.idPrograma
            WHERE v.idAsignatura = @idAsignaturaDefecto
              AND v.estaActivoVinculo = 1
              AND (@idProgramaResponsable IS NULL OR v.idPrograma = @idProgramaResponsable)
            ORDER BY p.nombrePrograma, p.id;

            IF @idProgramaResponsableResuelto IS NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'SEC_002',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 3 (DEC-076 + SES-GEN-01 DR-06): periodo NULL = periodo en curso (ACTIVO mas reciente o proximo PLANEACION); un id
        --          informado que no existe nunca se sustituye en silencio: VAL_002.
        IF @estadoResultado = 1
        BEGIN
            IF @idPeriodoAcademico IS NULL
            BEGIN
                SET @idPeriodoResolved = NULL;

                SELECT TOP (1) @idPeriodoResolved = id
                FROM [dbo].[uv_periodo_academico]
                WHERE estado = @estadoPeriodoActivo
                ORDER BY fechaInicio DESC, id;

                IF @idPeriodoResolved IS NULL
                BEGIN
                    SELECT TOP (1) @idPeriodoResolved = id
                    FROM [dbo].[uv_periodo_academico]
                    WHERE estado = @estadoPeriodoPlaneacion
                    ORDER BY fechaInicio ASC, id;
                END
            END

            IF @idPeriodoResolved IS NULL OR NOT EXISTS (SELECT 1 FROM [dbo].[uv_periodo_academico] WHERE id = @idPeriodoResolved)
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'VAL_002',
                    @p_param1 = 'PeriodoAcademico',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 3B (SES-GEN-01 B2): el periodo debe estar vigente, no cerrado y ser de la institucion del coordinador (PER_010).
        IF @estadoResultado = 1
           AND NOT EXISTS (SELECT 1
                           FROM dbo.uv_periodo_academico pa
                           INNER JOIN dbo.uv_periodo_academico_cierre pc ON pc.id = pa.id
                           WHERE pa.id = @idPeriodoResolved
                             AND pa.estado <> @estadoPeriodoCerrado
                             AND pc.fechaCierreUtc IS NULL
                             AND pa.idInstitucion IN (SELECT pr.idInstitucion FROM dbo.uv_programa pr
                                                      WHERE pr.id IN (SELECT cp.idPrograma
                                                                      FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutorDefecto) cp)))
        BEGIN
            SELECT TOP 1 @nombrePeriodoRechazo = pa.nombre
            FROM dbo.uv_periodo_academico pa
            WHERE pa.id = @idPeriodoResolved;

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'PER_010',
                @p_param1 = @nombrePeriodoRechazo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 4: Validar docente mediante procedimiento interno estandarizado
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_docente_exista_por_id_interno
                @idDocente = @idDocenteDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4B (HU093/D12): el titular no puede tener su vinculo con el programa inactivado
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_docente_vinculo_activo_programa_interno
                @idDocente = @idDocenteDefecto,
                @idAsignatura = @idAsignaturaDefecto,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4C (DEC-073): el codigo del grupo es un entero mayor que cero (ERR_CODIGO_GRUPO_INVALIDO); 0 o negativo no se
        --          ignora en silencio.
        IF @estadoResultado = 1 AND (@codigo IS NULL OR @codigo <= 0)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'ERR_CODIGO_GRUPO_INVALIDO',
                @p_param1 = @codigo,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            SET @estadoResultado = 0;
        END

        -- PASO 5: Validar unicidad de código de grupo en el período consultando uv_grupo
        IF @estadoResultado = 1
        BEGIN
            IF EXISTS (
                SELECT 1 FROM [dbo].[uv_grupo]
                WHERE idAsignatura = @idAsignaturaDefecto AND idPeriodoAcademico = @idPeriodoResolved AND codigo = @codigo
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

        -- PASO 6: Resolver capacidad máxima por defecto desde el catálogo de parámetros (GRUPO/CAPACIDAD_MAXIMA_DEFECTO)
        IF @estadoResultado = 1
        BEGIN
            SET @capacidadMaximaDefecto = dbo.ufn_obtener_parametro_int(NULL, 'GRUPO', 'CAPACIDAD_MAXIMA_DEFECTO');

            IF @capacidadMaximaDefecto IS NULL OR @capacidadMaximaDefecto <= 0
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'ERR_CAPACIDAD_GRUPO_INVALIDA',
                    @p_param1 = @capacidadMaximaDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
        END

        -- PASO 7: Inserción directa de Grupo con capacidad máxima proveniente del catálogo
        IF @estadoResultado = 1
        BEGIN
            INSERT INTO dbo.Grupo (
                id, asignatura, periodoAcademico, codigo, nombre,
                cantidadEstudiantes, cantidadEstudiantesFinalizaron,
                cantidadEstudiantesCancelaronVoluntadPropia,
                cantidadEstudiantesCancelaronAutomaticamente,
                docente, programaResponsable
            )
            VALUES (
                @idGrupoDefecto,
                @idAsignaturaDefecto,
                @idPeriodoResolved,
                @codigo,
                CASE WHEN @nombreDefecto IS NOT NULL AND @nombreDefecto <> '' THEN @nombreDefecto ELSE CONCAT('Grupo ', @codigo) END,
                @capacidadMaximaDefecto, 0, 0, 0,
                @idDocenteDefecto, @idProgramaResponsableResuelto
            );

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_004',
                @p_param1 = 'Grupo',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

        -- Cierre de la transaccion propia: confirma el INSERT; las ramas de rechazo no escriben y solo liberan el bloqueo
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
-- >>> schema/stored-procedures/usp_ejecutar_cierre_masivo_periodo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- ============================================================================
-- usp_ejecutar_cierre_masivo_periodo (HU174; CULM-001 C.1, CONTRACT §2.6, SUPUESTO-C-10, DEC-041 C-10, DEC-043, N-1, N-4)
--
-- Cierre masivo del periodo. Ya NO escribe CI por conteo de faltas: CI solo nace de una revision de cancelacion aprobada.
--   Motor activo (ALERTA_INASISTENCIA/HABILITADA = true y los dos umbrales validos): el SP NO ejecuta el motor (lo hace antes el
--   caso de uso del backend, N-1) y, dentro de su transaccion y con bloqueos, se bloquea con RCN_012 si hay revisiones que esperan
--   al docente o al resolutor, o perdidas por horas sin revision, de matriculas activas del periodo; sin crear revisiones.
--   Si no (o con el motor apagado / umbrales invalidos, que no bloquean y quedan auditados): matriculas A -> F (parametro
--   MATRICULA/ESTADO_FINALIZADA), contadores de Grupo (cantidadEstudiantesCancelaronAutomaticamente = matriculas en CI al cierre,
--   SUPUESTO-C-20) y AuditoriaEvento CIERRE_MASIVO_PERIODO con motorHabilitado, umbralesValidos, perdidasSinRevision y
--   revisionesPendientes. Devuelve SIEMPRE una sola fila (tupla canonica), tambien con INSERT ... EXEC.
-- FIX-CIERRE-001: el periodo se resuelve solo por @codigoPeriodo (nombre o codigo). Sin codigo -> GEN_002; codigo que no existe -> PER_001;
-- en ambos casos no se cierra nada (antes se cerraba el periodo mas reciente).
-- FIX-CIERRE-002: solo se cierra un periodo que ya termino (uv_periodo_academico.estado = CERRADO: fecha local institucional
-- estrictamente posterior a fechaFin; el dia de fechaFin aun cuenta como vigente). Un periodo vigente o en planeacion responde PER_007 con su
-- fecha de fin, antes de abrir la transaccion y sin cerrar ni auditar nada. El cierre sigue siendo manual (administrador).
-- VAL-pendientes-john PRU-15 (decision del responsable 2026-11-18): un cierre exitoso marca PeriodoAcademico.fechaCierreUtc (periodo
-- CERRADO: sus sesiones ya no admiten tomas, lotes ni reclamos, PER_008). Un segundo cierre del mismo periodo ya no es idempotente:
-- responde PER_009 con la fecha local del primer cierre, sin escribir ni auditar. Se comprueba dentro de la transaccion,
-- con la fila de PeriodoAcademico bloqueada (UPDLOCK, HOLDLOCK, primer bloqueo), para que dos cierres concurrentes no cierren dos
-- veces. Un cierre bloqueado por RCN_012 no marca el periodo.
-- Bloqueos (orden de §2.0): RevisionCancelacion -> EstudianteGrupo (UPDLOCK, HOLDLOCK) -> lectura de uv_resumen_* sin pistas ->
-- Grupo. Transaccion propia o savepoint si hay una externa.
-- ============================================================================
-- SKILLS-BD lote 9 (2026-11-26): lecturas sin bloqueo por vistas (las de UPDLOCK y los UPDATE siguen en las tablas), PASO numerados
-- y BEGIN/END en todos los IF.
CREATE OR ALTER PROCEDURE [dbo].[usp_ejecutar_cierre_masivo_periodo]
(
    @codigoPeriodo          NVARCHAR(50),
    @idActor                NVARCHAR(100),
    @idCorrelacion          UNIQUEIDENTIFIER,
    @idUsuarioEjecutor       UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto     UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @codigoPeriodoDefecto     NVARCHAR(50)     = TRIM(@codigoPeriodo);
    DECLARE @idActorDefecto           NVARCHAR(100)    = TRIM(@idActor);

    DECLARE @idPeriodoTarget               UNIQUEIDENTIFIER;
    DECLARE @estadoPeriodo                 VARCHAR(20);
    DECLARE @estadoPeriodoTerminado        VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20)); -- mismo valor que calcula uv_periodo_academico para un periodo ya terminado
    DECLARE @fechaFinPeriodo               DATE;
    DECLARE @fechaCierrePeriodoUtc         DATETIME2(7);
    DECLARE @zonaHorariaParametro          NVARCHAR(128)    = CAST(dbo.ufn_obtener_parametro_texto(NULL, 'TIEMPO', 'ZONA_HORARIA_SQLSERVER') AS NVARCHAR(128));
    DECLARE @zonaHoraria                   NVARCHAR(128)    = IIF(@zonaHorariaParametro IS NULL OR @zonaHorariaParametro = N'', N'SA Pacific Standard Time', @zonaHorariaParametro);
    DECLARE @idEstadoActivo                UNIQUEIDENTIFIER;
    DECLARE @idEstadoFinalizado            UNIQUEIDENTIFIER;
    DECLARE @idEstadoCanceladoInasistencia UNIQUEIDENTIFIER;
    DECLARE @codigoActiva                  NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));
    DECLARE @codigoFinalizada              NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_FINALIZADA') AS NVARCHAR(10));
    DECLARE @codigoCancelada               NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_CANCELADA_INASISTENCIA') AS NVARCHAR(10));
    DECLARE @motorHabilitado               BIT = IIF(LOWER(TRIM(CAST(dbo.ufn_obtener_parametro('ALERTA_INASISTENCIA', 'HABILITADA') AS NVARCHAR(20)))) = N'true', 1, 0);
    DECLARE @umbralesValidos               BIT = 1;
    DECLARE @umbralPerdida                 DECIMAL(5,2);
    DECLARE @motorActivo                   BIT = 0;
    DECLARE @totalEstudiantes              INT = 0;
    DECLARE @totalFinalizados              INT = 0;
    DECLARE @totalCancelados               INT = 0;
    DECLARE @totalMaterias                 INT = 0;
    DECLARE @revisionesPendientes          INT = 0;
    DECLARE @perdidasSinRevision           INT = 0;
    DECLARE @transaccionPropia             BIT = 0;
    DECLARE @savepointCreado               BIT = 0;
    DECLARE @estadoTransaccionCatch        INT;
    DECLARE @bloqueado                     BIT = 0;
    DECLARE @p1 NVARCHAR(500), @p2 NVARCHAR(500), @p3 NVARCHAR(500);
    DECLARE @mensajeDescartado NVARCHAR(4000);

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    -- REC3 (auditoria BD 2026-10-28): cualquier error o cancelacion del cliente revierte la transaccion completa.
    SET XACT_ABORT ON;
    BEGIN TRY
        -- Auditoria P2 (I-3): sin PERIODO/ESTADO_* la vista no distingue estados; se rechaza (falla cerrado) en vez de dejar pasar la operacion.
        IF @estadoPeriodoTerminado = ''
        BEGIN
            THROW 52801, 'DBCODE=CAT_009|PERIODO_ESTADOS_NO_CONFIGURADOS: faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO.', 1;
        END

        -- PASO 1: Validacion de correlacion
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Validar parametros obligatorios (idUsuarioEjecutor)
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

        -- PASO 3: Validar perfil ADMINISTRADOR del ejecutor
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto,
                @codigoPerfilRequerido = 'AD',
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 4: Buscar el periodo academico objetivo en uv_periodo_academico
        -- FIX-CIERRE-001: el periodo se resuelve SOLO por el codigo indicado (nombre o codigo numerico). Sin codigo (nulo o vacio) o con un
        -- codigo que no coincide con ningun periodo NO se cierra nada: antes caia al periodo mas reciente y lo cerraba (accion destructiva).
        IF @estadoResultado = 1
        BEGIN
            IF @codigoPeriodoDefecto IS NULL OR @codigoPeriodoDefecto = ''
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_002',
                    @p_param1 = 'codigoPeriodo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                SELECT TOP 1 @idPeriodoTarget = id, @estadoPeriodo = estado, @fechaFinPeriodo = fechaFin
                FROM [dbo].[uv_periodo_academico]
                WHERE nombre = @codigoPeriodoDefecto
                   OR CAST(codigo AS NVARCHAR(50)) = @codigoPeriodoDefecto
                ORDER BY anio DESC;

                IF @idPeriodoTarget IS NULL
                BEGIN
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'PER_001',
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo indicado: ', @codigoPeriodoDefecto, ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
                ELSE IF @estadoPeriodo IS NULL OR @estadoPeriodo <> @estadoPeriodoTerminado
                BEGIN
                    -- FIX-CIERRE-002: el periodo aun no termino (vigente o en planeacion): no se cierra ni se audita nada
                    SELECT @p1 = CONVERT(NVARCHAR(10), @fechaFinPeriodo, 103);
                    EXEC dbo.usp_obtener_mensaje_catalogo
                        @p_codigo = 'PER_007',
                        @p_param1 = @p1,
                        @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                        @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                    SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo: ', CONVERT(NVARCHAR(50), @idPeriodoTarget), ' Correlacion: ', @idCorrelacionDefecto);
                    SET @estadoResultado = 0;
                END
            END
        END

        -- PASO 5: Ejecucion transaccional del cierre masivo
        IF @estadoResultado = 1
        BEGIN
            SELECT TOP 1 @idEstadoActivo = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoActiva ORDER BY id ASC;
            SELECT TOP 1 @idEstadoFinalizado = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoFinalizada ORDER BY id ASC;
            SELECT TOP 1 @idEstadoCanceladoInasistencia = id FROM dbo.uv_estado_estudiante_grupo WHERE codigo = @codigoCancelada ORDER BY id ASC;

            -- Umbrales: el motor solo bloquea con los dos validos (O-3)
            IF EXISTS (SELECT 1 FROM dbo.uv_tipo_alerta_inasistencia t WHERE dbo.ufn_umbral_alerta_inasistencia(t.id) IS NULL)
            BEGIN
                SET @umbralesValidos = 0;
            END
            SELECT TOP 1 @umbralPerdida = dbo.ufn_umbral_alerta_inasistencia(t.id) FROM dbo.uv_tipo_alerta_inasistencia t WHERE t.creaRevisionCancelacion = 1;
            SET @motorActivo = IIF(@motorHabilitado = 1 AND @umbralesValidos = 1 AND @umbralPerdida IS NOT NULL, 1, 0);

            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END
            ELSE
            BEGIN
                SAVE TRANSACTION sp_cierre_masivo;
                SET @savepointCreado = 1;
            END

            -- (0) PRU-15: la fila del periodo es el primer bloqueo; un periodo ya cerrado (otro cierre lo cerro antes o en paralelo)
            --     responde PER_009 sin escribir.
            SELECT @fechaCierrePeriodoUtc = pa.fechaCierreUtc
            FROM dbo.PeriodoAcademico pa WITH (UPDLOCK, HOLDLOCK)
            WHERE pa.id = @idPeriodoTarget;

            -- (1) RevisionCancelacion y (2) EstudianteGrupo del periodo, en el orden de bloqueos de §2.0 (N-4)
            SELECT @revisionesPendientes = COUNT(1)
            FROM dbo.RevisionCancelacion r WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_estudiante_grupo_registro eg ON eg.id = r.estudianteGrupo
            INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo AND g.idPeriodoAcademico = @idPeriodoTarget
            INNER JOIN dbo.uv_estado_revision_cancelacion es ON es.id = r.estado AND (es.requiereAccionDocente = 1 OR es.requiereAccionResolutor = 1)
            WHERE eg.idEstado = @idEstadoActivo;

            SELECT @totalEstudiantes = COUNT(eg.id)
            FROM dbo.EstudianteGrupo eg WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN dbo.uv_grupo_registro g ON eg.grupo = g.id
            WHERE g.idPeriodoAcademico = @idPeriodoTarget;

            -- (3) Perdidas por horas sin revision (lectura sin pistas: bloqueos compartidos que no se retienen)
            IF @umbralPerdida IS NOT NULL
            BEGIN
                SELECT @perdidasSinRevision = COUNT(1)
                FROM dbo.uv_resumen_asistencia_estudiante_grupo rs
                WHERE rs.idPeriodoAcademico = @idPeriodoTarget AND rs.codigoEstadoEstudiante = @codigoActiva
                  AND rs.porcentajeInasistencia >= @umbralPerdida
                  AND NOT EXISTS (SELECT 1 FROM dbo.uv_revision_cancelacion_registro r WHERE r.idEstudianteGrupo = rs.idEstudianteGrupo);
            END

            IF @fechaCierrePeriodoUtc IS NOT NULL
            BEGIN
                SET @bloqueado = 1;
                SET @p1 = CONVERT(NVARCHAR(10), CAST((@fechaCierrePeriodoUtc AT TIME ZONE 'UTC') AT TIME ZONE @zonaHoraria AS DATE), 103);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'PER_009', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Periodo: ', CONVERT(NVARCHAR(50), @idPeriodoTarget), ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
                -- Sin escrituras: se libera con COMMIT (mismo motivo que RCN_012, C-DB-47).
                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END
            END
            ELSE IF @motorActivo = 1 AND (@revisionesPendientes + @perdidasSinRevision) > 0
            BEGIN
                SET @bloqueado = 1;
                SELECT @p1 = CONVERT(NVARCHAR(20), @revisionesPendientes + @perdidasSinRevision);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_012', @p_param1 = @p1,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT, @mensajeTecnicoResultado = @mensajeDescartado OUTPUT;
                SELECT @p1 = CONVERT(NVARCHAR(50), @idPeriodoTarget), @p2 = CONVERT(NVARCHAR(20), @revisionesPendientes), @p3 = CONVERT(NVARCHAR(20), @perdidasSinRevision);
                EXEC dbo.usp_obtener_mensaje_catalogo @p_codigo = 'RCN_012', @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                    @mensajeUsuarioResultado = @mensajeDescartado OUTPUT, @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
                SET @estadoResultado = 0;
                -- No se escribio nada (solo bloqueos y lecturas): se libera con COMMIT y no con ROLLBACK, porque este SP debe poder
                -- ejecutarse dentro de INSERT ... EXEC (C-DB-47) y SQL Server prohibe ROLLBACK en ese contexto.
                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END
            END
            ELSE
            BEGIN
                -- (4) A -> F (incluye MANTENIDA/RECHAZADA y, con el motor apagado, cualquier perdida)
                UPDATE eg
                SET eg.estado = @idEstadoFinalizado
                FROM dbo.EstudianteGrupo eg
                INNER JOIN dbo.uv_grupo_registro g ON eg.grupo = g.id
                WHERE g.idPeriodoAcademico = @idPeriodoTarget
                  AND eg.estado = @idEstadoActivo;
                SET @totalFinalizados = @@ROWCOUNT;

                -- Contadores de Grupo ("cancelaron automaticamente" = matriculas en CI al cierre, SUPUESTO-C-20)
                UPDATE g
                SET
                    cantidadEstudiantesFinalizaron = (
                        SELECT COUNT(1) FROM dbo.uv_estudiante_grupo_registro eg
                        WHERE eg.idGrupo = g.id AND eg.idEstado = @idEstadoFinalizado
                    ),
                    cantidadEstudiantesCancelaronAutomaticamente = (
                        SELECT COUNT(1) FROM dbo.uv_estudiante_grupo_registro eg
                        WHERE eg.idGrupo = g.id AND eg.idEstado = @idEstadoCanceladoInasistencia
                    )
                FROM dbo.Grupo g
                WHERE g.periodoAcademico = @idPeriodoTarget;

                SELECT @totalCancelados = COUNT(1)
                FROM dbo.uv_estudiante_grupo_registro eg INNER JOIN dbo.uv_grupo_registro g ON g.id = eg.idGrupo
                WHERE g.idPeriodoAcademico = @idPeriodoTarget AND eg.idEstado = @idEstadoCanceladoInasistencia;

                -- Materias consolidadas del acta (H-08): asignaturas distintas con al menos una matricula cerrada (F o CI) en el periodo
                SELECT @totalMaterias = COUNT(DISTINCT g.asignatura)
                FROM dbo.EstudianteGrupo eg INNER JOIN dbo.Grupo g ON g.id = eg.grupo
                WHERE g.periodoAcademico = @idPeriodoTarget AND eg.estado IN (@idEstadoFinalizado, @idEstadoCanceladoInasistencia);

                -- (4b) PRU-15: el periodo queda CERRADO (rechaza tomas, lotes y reclamos de sus sesiones y un segundo cierre)
                UPDATE dbo.PeriodoAcademico SET fechaCierreUtc = SYSUTCDATETIME() WHERE id = @idPeriodoTarget;

                -- (5) Auditoría de evento
                INSERT INTO dbo.AuditoriaEvento (
                    id, occurredAt, actorId, actorType, action,
                    resourceType, resourceId, result, correlationId,
                    httpMethod, path, httpStatus, metadata
                ) VALUES (
                    NEWID(),
                    SYSDATETIMEOFFSET(),
                    CASE WHEN @idActorDefecto IS NOT NULL AND @idActorDefecto <> '' THEN @idActorDefecto ELSE 'ADMIN_SISTEMA' END,
                    CASE WHEN @idActorDefecto IS NOT NULL AND @idActorDefecto <> '' THEN 'USER' ELSE 'SYSTEM' END,
                    'CIERRE_MASIVO_PERIODO',
                    'PeriodoAcademico',
                    CAST(@idPeriodoTarget AS NVARCHAR(50)),
                    'SUCCESS',
                    @idCorrelacionDefecto,
                    'POST',
                    '/api/v1/admin/cierre-masivo',
                    200,
                    (SELECT procesados = @totalEstudiantes, finalizados = @totalFinalizados, canceladosPorInasistencia = @totalCancelados, materiasAfectadas = @totalMaterias,
                            motorHabilitado = @motorHabilitado, umbralesValidos = @umbralesValidos,
                            perdidasSinRevision = @perdidasSinRevision, revisionesPendientes = @revisionesPendientes
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                );

                IF @transaccionPropia = 1
                BEGIN
                    IF XACT_STATE() = 1
                    BEGIN
                        COMMIT TRANSACTION;
                    END
                    ELSE IF XACT_STATE() = -1
                    BEGIN
                        ROLLBACK TRANSACTION;
                    END
                    SET @transaccionPropia = 0;
                END

                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = 'GEN_004',
                    @p_param1 = 'CierreMasivoPeriodo',
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

                SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
            END
        END

    END TRY
    BEGIN CATCH
        -- PASO 6: Manejo de errores
        SET @estadoTransaccionCatch = XACT_STATE();
        IF @transaccionPropia = 1
        BEGIN
            IF @estadoTransaccionCatch <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
        ELSE IF @savepointCreado = 1 AND @estadoTransaccionCatch = 1
        BEGIN
            ROLLBACK TRANSACTION sp_cierre_masivo;
        END

        -- Con una transaccion externa condenada (XACT_STATE = -1) solo el llamador puede revertirla
        IF @transaccionPropia = 0 AND @estadoTransaccionCatch = -1
        BEGIN
            THROW;
        END

        EXEC dbo.usp_obtener_mensaje_catalogo
            @p_codigo = 'SYS_001',
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

        SET @mensajeTecnicoResultado = dbo.ufn_obtener_detalle_error(@idCorrelacionDefecto);
        SET @estadoResultado = 0;
    END CATCH

    -- PASO 7: Retorno unificado de resultados (una sola fila, N-1)
    SELECT
        idCorrelacion           = @idCorrelacionDefecto,
        mensajeUsuarioResultado = @mensajeUsuarioResultado,
        mensajeTecnicoResultado = @mensajeTecnicoResultado,
        estadoResultado         = @estadoResultado;
END;
GO
-- >>> schema/stored-procedures/usp_previsualizar_horario_grupo.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- READ_QUERY_RESULTSET
-- SES-GEN-01: previsualizacion de solo lectura del horario propuesto de un grupo (nuevo o existente). No escribe ni abre transaccion.
-- Calcula, con la misma definicion de ranuras que usp_precargar_sesiones_grupo_interno (mismo dia de semana, mismo fuso institucional,
-- mismo festivo), las sesiones del periodo, las horas semanales y del periodo, el efecto de los festivos y del inicio tardio, y los
-- conflictos del horario con las reglas de usp_guardar_horarios_grupo (HOR_002, HOR_003, HOR_006, HOR_007, HOR_008, HOR_009) y la
-- advertencia de la materia sin horas (HOR_013). Los conflictos son DATOS (BLOQUEANTE / ADVERTENCIA / INFORMATIVO); un insumo invalido,
-- un recurso inexistente o fuera de ambito se rechazan con THROW 51000 (mismo contrato que las lecturas paginadas): VAL_001, VAL_002,
-- HOR_004, ASI_010, ASI_014, PER_010, SEC_001, SEC_002, GEN_001/DOC_*.
--
-- @idGrupo NULL = grupo nuevo (usa @idAsignatura, @idPeriodoAcademico y @idDocente). Con @idGrupo se toman del grupo; si se envia
-- @idAsignatura o @idPeriodoAcademico y difieren, VAL_001. @idDocente ausente con grupo = titular actual.
-- @horariosJSON: arreglo no vacio de {"codigoDia":"LU","horaInicio":"08:00","horaFin":"10:00"} (mismo formato que usp_guardar_horarios_grupo).
--
-- UN SOLO conjunto de resultados (filas discriminadas por tipoFila; los totales de tiempo van en MINUTOS enteros; las columnas no usadas
-- por un tipo van en NULL). Columnas fijas y en este orden:
--   tipoFila, orden, id1, id2, id3, texto1..texto5, fecha1, fecha2, instante1, instante2, entero1..entero18, bandera1, bandera2, entero19, entero20
-- RESUMEN (1 fila, orden 0):
--   id1 idGrupo (NULL si nuevo), id2 idAsignatura, id3 idPeriodo, texto1 codigoAsignatura, texto2 nombreAsignatura, texto3 nombrePeriodo,
--   texto4 estadoPeriodo (PLANEACION/ACTIVO/CERRADO), texto5 zonaHoraria IANA, fecha1 inicioPeriodo, fecha2 finPeriodo,
--   entero1 horasSemanalesMateria (NULL = sin cargar), entero2 minutosSemanales, entero3 franjasPorSemana, entero4 diasPeriodo,
--   entero5 sesionesCalendario, entero6 sesionesProgramadas, entero7 sesionesEnFestivo, entero8 sesionesNoProgramables,
--   entero9 minutosCalendario, entero10 minutosProgramados, entero11 minutosPerdidosFestivo, entero12 minutosNoProgramables,
--   entero13 minutosEsperadosMateria (NULL si la materia no tiene horas), entero14 sesionesConservadas, entero15 minutosConservados,
--   entero16 sesionesFuturasQueSeRetiran, entero17 sesionesFuturasQueSeCrean, entero18 sesionesFuturasQueSeConservan (grupo existente; NULL si nuevo),
--   bandera1 puedeConfirmar (sin conflictos BLOQUEANTE), bandera2 esGrupoExistente.
--   DEC-081 (agregadas AL FINAL, tras bandera2, para no mover las columnas existentes): entero19 sesionesEnReceso, entero20 minutosPerdidosReceso.
-- FRANJA (orden = secuencia): texto1 codigoDia, texto2 nombreDia, texto3 horaInicio HH:mm, texto4 horaFin HH:mm, entero1 minutos.
-- SESION (orden = numero): entero1 numero, entero2 numeroSemana, entero3 minutos, fecha1 fecha, texto3 horaInicio, texto4 horaFin,
--   instante1/instante2 inicio y fin UTC, texto1 estado (PROGRAMADA / CANCELADA_POR_FESTIVO / CANCELADA_POR_RECESO / NO_PROGRAMABLE_POR_FECHA),
--   texto2 nombreFestivo o, en CANCELADA_POR_RECESO, el motivo completo con el prefijo (RECESO/PREFIJO_MOTIVO_CANCELACION + motivo, max. 200).
--   Un festivo prima sobre un receso del mismo dia.
-- FESTIVO: fecha1 fecha, texto1 nombre, entero1 sesionesAfectadas.
-- RECESO (DEC-081): fecha1 fecha, texto1 motivo completo con prefijo, entero1 sesionesAfectadas (despues de FESTIVO y antes de CONFLICTO).
-- CONFLICTO (orden = secuencia): texto1 codigo, texto2 severidad, texto3 mensaje de usuario (catalogo), texto4 franja (puede ser NULL).
-- SKILLS-BD lote 2 (2026-11-25): IF con BEGIN/END, sin COALESCE y TRY/CATCH (relanza); mismo resultset y mismos rechazos.
-- =============================================================================
CREATE OR ALTER PROCEDURE [dbo].[usp_previsualizar_horario_grupo]
(
    @idGrupo             UNIQUEIDENTIFIER = NULL,
    @idAsignatura        UNIQUEIDENTIFIER = NULL,
    @idPeriodoAcademico  UNIQUEIDENTIFIER = NULL,
    @idDocente           UNIQUEIDENTIFIER = NULL,
    @horariosJSON        NVARCHAR(MAX),
    @idCorrelacion       UNIQUEIDENTIFIER,
    @idUsuarioEjecutor   UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idUsuarioEjecutorDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idUsuarioEjecutor, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;
    DECLARE @codigoRechazo           VARCHAR(20);
    DECLARE @paramRechazo            NVARCHAR(500);

    DECLARE @ahoraUtc                DATETIME2 = SYSUTCDATETIME();
    DECLARE @zonaSql                 SYSNAME;
    DECLARE @zonaIana                NVARCHAR(100) = CAST(dbo.ufn_obtener_parametro('TIEMPO', 'ZONA_HORARIA_IANA') AS NVARCHAR(100));
    DECLARE @fechaHoy                DATE;
    DECLARE @idAsignaturaRes         UNIQUEIDENTIFIER;
    DECLARE @idPeriodoRes            UNIQUEIDENTIFIER;
    DECLARE @idDocenteRes            UNIQUEIDENTIFIER;
    DECLARE @codigoAsignatura        NVARCHAR(50);
    DECLARE @nombreAsignatura        NVARCHAR(50);
    DECLARE @horasSemanalesMateria   INT;
    DECLARE @nombrePeriodo           NVARCHAR(50);
    DECLARE @estadoPeriodo           VARCHAR(20);
    DECLARE @estadoPeriodoCerrado    VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20));
    DECLARE @fechaInicioPeriodo      DATE;
    DECLARE @fechaFinPeriodo         DATE;
    DECLARE @diasPeriodo             INT;
    DECLARE @motivoInvalido          NVARCHAR(200);
    DECLARE @horaLocalInexistente    DATETIME2;

    DECLARE @duracionMinima          INT     = dbo.ufn_obtener_parametro_int(NULL, 'HORARIO', 'DURACION_MINIMA_MINUTOS');
    DECLARE @duracionMaxima          INT     = dbo.ufn_obtener_parametro_int(NULL, 'HORARIO', 'DURACION_MAXIMA_MINUTOS');
    DECLARE @ventanaInicio           TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_INICIO') AS TIME(0));
    DECLARE @ventanaFin              TIME(0) = TRY_CAST(dbo.ufn_obtener_parametro('HORARIO', 'VENTANA_FIN') AS TIME(0));
    DECLARE @codigoMatriculaActiva   NVARCHAR(10) = CAST(dbo.ufn_obtener_parametro('MATRICULA', 'ESTADO_INSCRITA') AS NVARCHAR(10));

    DECLARE @minutosSemanales        INT;
    DECLARE @franjasPorSemana        INT;
    DECLARE @minutosEsperados        INT;
    DECLARE @sesionesCalendario      INT;
    DECLARE @sesionesProgramadas     INT;
    DECLARE @sesionesEnFestivo       INT;
    DECLARE @sesionesNoProgramables  INT;
    DECLARE @sesionesEnReceso        INT;
    DECLARE @prefijoMotivoReceso     NVARCHAR(200) = dbo.ufn_obtener_parametro('RECESO', 'PREFIJO_MOTIVO_CANCELACION');
    DECLARE @minutosPerdidosReceso   INT;
    DECLARE @minutosCalendario       INT;
    DECLARE @minutosProgramados      INT;
    DECLARE @minutosPerdidosFestivo  INT;
    DECLARE @minutosNoProgramables   INT;
    DECLARE @sesionesConservadas     INT = NULL;
    DECLARE @minutosConservados      INT = NULL;
    DECLARE @minutosPrevistos        INT;
    DECLARE @sesionesQueSeRetiran    INT = NULL;
    DECLARE @sesionesQueSeCrean      INT = NULL;
    DECLARE @sesionesQueSeConservan  INT = NULL;
    DECLARE @puedeConfirmar          BIT;
    DECLARE @secuenciaConflicto      INT = 0;
    DECLARE @texto                   NVARCHAR(4000);
    DECLARE @textoTecnico            NVARCHAR(4000);
    DECLARE @p1                      NVARCHAR(500);
    DECLARE @p2                      NVARCHAR(500);
    DECLARE @p3                      NVARCHAR(500);
    DECLARE @filaPendiente           INT;

    DECLARE @franjas TABLE (
        secuencia  INT IDENTITY(1, 1) PRIMARY KEY,
        idDia      UNIQUEIDENTIFIER NULL,
        codigoDia  NVARCHAR(10)     NULL,
        nombreDia  NVARCHAR(50)     NULL,
        horaInicio TIME(0)          NULL,
        horaFin    TIME(0)          NULL
    );
    DECLARE @slots TABLE (
        fecha       DATE      NOT NULL,
        inicioLocal DATETIME2 NOT NULL,
        finLocal    DATETIME2 NOT NULL,
        inicioUtc   DATETIME2 NULL,
        finUtc      DATETIME2 NULL,
        minutos     INT       NULL,
        estado      VARCHAR(30) NULL,
        nombreFestivo NVARCHAR(200) NULL
    );
    DECLARE @conflictos TABLE (
        secuencia INT IDENTITY(1, 1) PRIMARY KEY,
        codigo    VARCHAR(20)   NOT NULL,
        severidad VARCHAR(15)   NOT NULL,
        param1    NVARCHAR(500) NULL,
        param2    NVARCHAR(500) NULL,
        param3    NVARCHAR(500) NULL,
        franja    NVARCHAR(100) NULL,
        mensaje   NVARCHAR(4000) NULL
    );
    DECLARE @existentes TABLE (
        id UNIQUEIDENTIFIER NOT NULL PRIMARY KEY,
        inicioUtc DATETIME2 NOT NULL,
        finUtc DATETIME2 NOT NULL,
        minutos INT NOT NULL,
        esFutura BIT NOT NULL,
        esGenerada BIT NOT NULL,
        esProtegida BIT NOT NULL,
        encaja BIT NOT NULL
    );
    DECLARE @salida TABLE (
        tipoFila VARCHAR(12) NOT NULL, orden INT NOT NULL,
        id1 UNIQUEIDENTIFIER NULL, id2 UNIQUEIDENTIFIER NULL, id3 UNIQUEIDENTIFIER NULL,
        texto1 NVARCHAR(200) NULL, texto2 NVARCHAR(200) NULL, texto3 NVARCHAR(4000) NULL, texto4 NVARCHAR(200) NULL, texto5 NVARCHAR(200) NULL,
        fecha1 DATE NULL, fecha2 DATE NULL, instante1 DATETIME2 NULL, instante2 DATETIME2 NULL,
        entero1 INT NULL, entero2 INT NULL, entero3 INT NULL, entero4 INT NULL, entero5 INT NULL, entero6 INT NULL,
        entero7 INT NULL, entero8 INT NULL, entero9 INT NULL, entero10 INT NULL, entero11 INT NULL, entero12 INT NULL,
        entero13 INT NULL, entero14 INT NULL, entero15 INT NULL, entero16 INT NULL, entero17 INT NULL, entero18 INT NULL,
        bandera1 BIT NULL, bandera2 BIT NULL, entero19 INT NULL, entero20 INT NULL
    );
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        -- Auditoria P2 (I-3): sin PERIODO/ESTADO_* la vista no distingue estados; se rechaza (falla cerrado) en vez de dejar pasar la operacion.
        IF @estadoPeriodoCerrado = ''
        BEGIN
            THROW 52801, 'DBCODE=CAT_009|PERIODO_ESTADOS_NO_CONFIGURADOS: faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO.', 1;
        END

        -- PASO 1: correlacion y ejecutor con perfil COORDINADOR (SEC_001)
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;
        IF @estadoResultado = 1 AND @idUsuarioEjecutor IS NULL
        BEGIN
            SET @codigoRechazo = 'GEN_002';
        END
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            EXEC dbo.usp_validar_permiso_rbac_usuario_interno
                @idUsuario = @idUsuarioEjecutorDefecto, @codigoPerfilRequerido = 'CD', @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 2: resolver grupo / asignatura / periodo / docente
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            IF @idGrupo IS NOT NULL
            BEGIN
                SELECT TOP 1 @idAsignaturaRes = g.idAsignatura, @idPeriodoRes = g.idPeriodoAcademico, @idDocenteRes = g.idDocente
                FROM dbo.uv_grupo g WHERE g.id = @idGrupo;

                IF @idAsignaturaRes IS NULL
                BEGIN
                    SELECT @codigoRechazo = 'VAL_002', @paramRechazo = N'Grupo';
                END
                ELSE IF (@idAsignatura IS NOT NULL AND @idAsignatura <> @idAsignaturaRes)
                     OR (@idPeriodoAcademico IS NOT NULL AND @idPeriodoAcademico <> @idPeriodoRes)
                BEGIN
                    SELECT @codigoRechazo = 'VAL_001';
                END
                ELSE IF @idDocente IS NOT NULL
                BEGIN
                    SET @idDocenteRes = @idDocente;
                END
            END
            ELSE
            BEGIN
                SELECT @idAsignaturaRes = @idAsignatura, @idPeriodoRes = @idPeriodoAcademico, @idDocenteRes = @idDocente;
                IF @idAsignaturaRes IS NULL OR @idPeriodoRes IS NULL OR @idDocenteRes IS NULL
                BEGIN
                    SET @codigoRechazo = 'VAL_001';
                END
            END
        END

        -- PASO 3: asignatura activa (VAL_002 / ASI_010); B1 (ASI_014: vinculo activo a plan activo); DEC-077 (SEC_002: coordina algun programa)
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SELECT @codigoAsignatura = a.codigo, @nombreAsignatura = a.nombre, @horasSemanalesMateria = a.horasSemanales
            FROM dbo.uv_asignatura a WHERE a.id = @idAsignaturaRes;

            IF @codigoAsignatura IS NULL
            BEGIN
                SELECT @codigoRechazo = 'VAL_002', @paramRechazo = N'Asignatura';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura a WHERE a.id = @idAsignaturaRes AND a.estaActivaAsignatura = 1)
            BEGIN
                SET @codigoRechazo = 'ASI_010';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                                WHERE v.idAsignatura = @idAsignaturaRes AND v.estaActivoVinculo = 1 AND v.estaActivoPlan = 1 AND v.estaActivaAsignatura = 1)
            BEGIN
                SET @codigoRechazo = 'ASI_014';
            END
            -- DEC-077 (BD-1): una asignatura compartida basta con que el ejecutor coordine ALGUN programa de la asignatura (igual que
            -- usp_crear_grupo, PASO 2D); si no coordina ninguno: SEC_002. Ya no se exige custodiar todos sus programas.
            ELSE IF NOT EXISTS (SELECT 1 FROM dbo.uv_asignatura_plan_estudio v
                                INNER JOIN dbo.ufn_programas_coordinador(@idUsuarioEjecutorDefecto) cp ON cp.idPrograma = v.idPrograma
                                WHERE v.idAsignatura = @idAsignaturaRes AND v.estaActivoVinculo = 1)
            BEGIN
                SET @codigoRechazo = 'SEC_002';
            END
        END

        -- PASO 4: periodo (VAL_002) de la institucion del coordinador, no terminado ni cerrado (PER_010)
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            SELECT @nombrePeriodo = pa.nombre, @estadoPeriodo = pa.estado, @fechaInicioPeriodo = pa.fechaInicio, @fechaFinPeriodo = pa.fechaFin
            FROM dbo.uv_periodo_academico pa WHERE pa.id = @idPeriodoRes;

            IF @nombrePeriodo IS NULL
            BEGIN
                SELECT @codigoRechazo = 'VAL_002', @paramRechazo = N'PeriodoAcademico';
            END
            ELSE IF @estadoPeriodo = @estadoPeriodoCerrado
                 OR EXISTS (SELECT 1 FROM dbo.uv_periodo_academico_cierre p WHERE p.id = @idPeriodoRes AND p.fechaCierreUtc IS NOT NULL)
                 OR NOT EXISTS (SELECT 1 FROM dbo.uv_periodo_academico pa
                                WHERE pa.id = @idPeriodoRes
                                  AND pa.idInstitucion IN (SELECT pr.idInstitucion FROM dbo.uv_programa pr
                                                           WHERE pr.id IN (SELECT cp.idPrograma FROM dbo.ufn_programas_coordinador(@idUsuarioEjecutorDefecto) cp)))
            BEGIN
                SELECT @codigoRechazo = 'PER_010', @paramRechazo = @nombrePeriodo;
            END
        END

        -- PASO 5: docente existente con vinculo activo con el programa (B3); sus rechazos llegan como excepcion con su propio codigo
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            EXEC dbo.usp_validar_docente_exista_por_id_interno
                @idDocente = @idDocenteRes, @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @estadoResultado = @estadoResultado OUTPUT;
            IF @estadoResultado = 1
            BEGIN
                EXEC dbo.usp_validar_docente_vinculo_activo_programa_interno
                    @idDocente = @idDocenteRes, @idAsignatura = @idAsignaturaRes, @idCorrelacion = @idCorrelacionDefecto,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                    @estadoResultado = @estadoResultado OUTPUT;
            END
        END

        -- PASO 6: formato del horario (HOR_004): arreglo no vacio, solo las 3 claves, dia existente y horaFin > horaInicio
        IF @estadoResultado = 1 AND @codigoRechazo IS NULL
        BEGIN
            IF @horariosJSON IS NULL OR ISJSON(@horariosJSON, ARRAY) <> 1 OR NOT EXISTS (SELECT 1 FROM OPENJSON(@horariosJSON))
            BEGIN
                SET @motivoInvalido = N'debe enviar al menos una franja';
            END
            ELSE IF EXISTS (
                SELECT 1 FROM OPENJSON(@horariosJSON) item
                WHERE item.[type] <> 5
                   OR EXISTS (SELECT 1 FROM OPENJSON(item.value) campo WHERE campo.[key] NOT IN ('codigoDia', 'horaInicio', 'horaFin')))
            BEGIN
                SET @motivoInvalido = N'cada franja lleva solo codigoDia, horaInicio y horaFin';
            END
            ELSE
            BEGIN
                INSERT INTO @franjas (idDia, codigoDia, nombreDia, horaInicio, horaFin)
                SELECT d.id, UPPER(TRIM(f.codigoDia)), d.nombre, TRY_CAST(f.horaInicio AS TIME(0)), TRY_CAST(f.horaFin AS TIME(0))
                FROM OPENJSON(@horariosJSON)
                    WITH (codigoDia NVARCHAR(10) '$.codigoDia', horaInicio NVARCHAR(20) '$.horaInicio', horaFin NVARCHAR(20) '$.horaFin') f
                LEFT JOIN dbo.uv_dia d ON d.codigo = UPPER(TRIM(f.codigoDia));

                SELECT TOP 1 @motivoInvalido =
                    CASE
                        WHEN idDia IS NULL THEN CONCAT(N'el dia "', codigoDia, N'" no existe')
                        WHEN horaInicio IS NULL OR horaFin IS NULL THEN N'las horas deben tener formato HH:mm'
                        ELSE CONCAT(N'en ', nombreDia, N' la hora de fin debe ser mayor que la de inicio')
                    END
                FROM @franjas
                WHERE idDia IS NULL OR horaInicio IS NULL OR horaFin IS NULL OR horaFin <= horaInicio
                ORDER BY secuencia;
            END

            IF @motivoInvalido IS NOT NULL
            BEGIN
                SELECT @codigoRechazo = 'HOR_004', @paramRechazo = @motivoInvalido;
            END
        END

        -- Rechazo de insumo, recurso o ambito: se informa con el codigo del catalogo (la capa HTTP lo clasifica) y no se calcula nada
        IF @estadoResultado = 0 OR @codigoRechazo IS NOT NULL
        BEGIN
            IF @codigoRechazo IS NOT NULL
            BEGIN
                EXEC dbo.usp_obtener_mensaje_catalogo
                    @p_codigo = @codigoRechazo, @p_param1 = @paramRechazo,
                    @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                    @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            END
            SET @mensajeTecnicoResultado = LEFT(CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto), 2000);
            THROW 51000, @mensajeTecnicoResultado, 1;
        END

        -- PASO 7: zona horaria institucional (GEN_001 si falta) y fecha local de hoy
        SELECT TOP 1 @zonaSql = CONVERT(SYSNAME, valor)
        FROM dbo.uv_parametro WHERE grupo = 'TIEMPO' AND clave = 'ZONA_HORARIA_SQLSERVER' AND estaActivo = 1;
        IF @zonaSql IS NULL OR NOT EXISTS (SELECT 1 FROM sys.time_zone_info WHERE [name] = @zonaSql)
        BEGIN
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = 'GEN_001', @p_param1 = 'TIEMPO/ZONA_HORARIA_SQLSERVER',
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            SET @mensajeTecnicoResultado = LEFT(CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto), 2000);
            THROW 51000, @mensajeTecnicoResultado, 1;
        END
        SET @fechaHoy = CAST(@ahoraUtc AT TIME ZONE 'UTC' AT TIME ZONE @zonaSql AS DATE);
        SET @diasPeriodo = DATEDIFF(DAY, @fechaInicioPeriodo, @fechaFinPeriodo) + 1;

        -- PASO 8: ranuras del periodo completo con el MISMO calculo de dia de semana de la precarga (1900-01-01 fue lunes)
        WITH fechas AS (
            SELECT fecha = @fechaInicioPeriodo WHERE @fechaInicioPeriodo <= @fechaFinPeriodo
            UNION ALL
            SELECT DATEADD(DAY, 1, fecha) FROM fechas WHERE fecha < @fechaFinPeriodo
        )
        INSERT INTO @slots (fecha, inicioLocal, finLocal)
        SELECT f.fecha,
               CAST(CONCAT(CONVERT(CHAR(10), f.fecha, 23), 'T', CONVERT(CHAR(8), h.horaInicio, 108)) AS DATETIME2),
               CAST(CONCAT(CONVERT(CHAR(10), f.fecha, 23), 'T', CONVERT(CHAR(8), h.horaFin, 108)) AS DATETIME2)
        FROM fechas f
        INNER JOIN @franjas h ON 1 = 1
        WHERE h.codigoDia = CASE DATEDIFF(DAY, '19000101', f.fecha) % 7
                                WHEN 0 THEN 'LU' WHEN 1 THEN 'MA' WHEN 2 THEN 'MI' WHEN 3 THEN 'JU'
                                WHEN 4 THEN 'VI' WHEN 5 THEN 'SA' ELSE 'DO' END
        OPTION (MAXRECURSION 0);

        -- Una hora local inexistente (salto de horario de verano) impide calcular la ranura: conflicto bloqueante SES_005
        SELECT TOP 1 @horaLocalInexistente = x.horaLocal
        FROM (SELECT horaLocal = inicioLocal FROM @slots UNION ALL SELECT finLocal FROM @slots) x
        WHERE CAST(x.horaLocal AT TIME ZONE @zonaSql AS DATETIME2) <> x.horaLocal
        ORDER BY x.horaLocal;
        IF @horaLocalInexistente IS NOT NULL
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2) VALUES ('SES_005', 'BLOQUEANTE', @zonaSql, CONVERT(NVARCHAR(30), @horaLocalInexistente, 120));
        END
        ELSE
        BEGIN
            UPDATE @slots
            SET inicioUtc = CAST(inicioLocal AT TIME ZONE @zonaSql AT TIME ZONE 'UTC' AS DATETIME2),
                finUtc = CAST(finLocal AT TIME ZONE @zonaSql AT TIME ZONE 'UTC' AS DATETIME2),
                minutos = DATEDIFF(MINUTE, inicioLocal, finLocal);

            UPDATE s
            SET estado = CASE WHEN s.inicioUtc <= @ahoraUtc THEN 'NO_PROGRAMABLE_POR_FECHA'
                              WHEN df.id IS NOT NULL THEN 'CANCELADA_POR_FESTIVO'
                              WHEN rc.id IS NOT NULL THEN 'CANCELADA_POR_RECESO'
                              ELSE 'PROGRAMADA' END,
                nombreFestivo = CASE WHEN s.inicioUtc <= @ahoraUtc THEN NULL
                                     WHEN df.id IS NOT NULL THEN df.nombre
                                     WHEN rc.id IS NOT NULL THEN LEFT(CONCAT(@prefijoMotivoReceso, rc.motivo), 200)
                                     ELSE NULL END
            FROM @slots s
            LEFT JOIN dbo.uv_dia_festivo df ON df.estaActivo = 1 AND df.fecha = s.fecha
            LEFT JOIN dbo.uv_periodo_receso_academico rc ON rc.idPeriodoAcademico = @idPeriodoRes AND rc.fecha = s.fecha;
        END

        -- PASO 9: totales
        SELECT @minutosSemanales = SUM(DATEDIFF(MINUTE, horaInicio, horaFin)), @franjasPorSemana = COUNT(*) FROM @franjas;
        SELECT @sesionesCalendario = COUNT(*), @minutosCalendario = SUM(minutos),
               @sesionesProgramadas = SUM(IIF(estado = 'PROGRAMADA', 1, 0)),
               @minutosProgramados = SUM(IIF(estado = 'PROGRAMADA', minutos, 0)),
               @sesionesEnFestivo = SUM(IIF(estado = 'CANCELADA_POR_FESTIVO', 1, 0)),
               @minutosPerdidosFestivo = SUM(IIF(estado = 'CANCELADA_POR_FESTIVO', minutos, 0)),
               @sesionesEnReceso = SUM(IIF(estado = 'CANCELADA_POR_RECESO', 1, 0)),
               @minutosPerdidosReceso = SUM(IIF(estado = 'CANCELADA_POR_RECESO', minutos, 0)),
               @sesionesNoProgramables = SUM(IIF(estado = 'NO_PROGRAMABLE_POR_FECHA', 1, 0)),
               @minutosNoProgramables = SUM(IIF(estado = 'NO_PROGRAMABLE_POR_FECHA', minutos, 0))
        FROM @slots;
        -- Sin ranuras (o sin minutos calculados) los totales son 0
        SELECT @minutosCalendario      = IIF(@minutosCalendario IS NULL, 0, @minutosCalendario),
               @sesionesProgramadas    = IIF(@sesionesProgramadas IS NULL, 0, @sesionesProgramadas),
               @minutosProgramados     = IIF(@minutosProgramados IS NULL, 0, @minutosProgramados),
               @sesionesEnFestivo      = IIF(@sesionesEnFestivo IS NULL, 0, @sesionesEnFestivo),
               @minutosPerdidosFestivo = IIF(@minutosPerdidosFestivo IS NULL, 0, @minutosPerdidosFestivo),
               @sesionesEnReceso       = IIF(@sesionesEnReceso IS NULL, 0, @sesionesEnReceso),
               @minutosPerdidosReceso  = IIF(@minutosPerdidosReceso IS NULL, 0, @minutosPerdidosReceso),
               @sesionesNoProgramables = IIF(@sesionesNoProgramables IS NULL, 0, @sesionesNoProgramables),
               @minutosNoProgramables  = IIF(@minutosNoProgramables IS NULL, 0, @minutosNoProgramables);
        IF @horasSemanalesMateria IS NOT NULL
        BEGIN
            SET @minutosEsperados = CAST(ROUND(@horasSemanalesMateria * 60.0 * @diasPeriodo / 7.0, 0) AS INT);
        END

        -- PASO 10: efecto sobre un grupo existente (B10): lo ya dictado, con asistencia, toma o clasificacion, y lo creado a mano se conserva
        IF @idGrupo IS NOT NULL
        BEGIN
            INSERT INTO @existentes (id, inicioUtc, finUtc, minutos, esFutura, esGenerada, esProtegida, encaja)
            SELECT s.id, s.fechaHoraInicio, s.fechaHoraFin, DATEDIFF(MINUTE, s.fechaHoraInicio, s.fechaHoraFin),
                   CAST(IIF(s.fechaHoraInicio > @ahoraUtc, 1, 0) AS BIT),
                   CAST(IIF(s.procedenciaTemporal = N'UTC_GENERADOR', 1, 0) AS BIT),
                   CAST(IIF(s.procedenciaTemporal = N'UTC_OWNER'
                            OR EXISTS (SELECT 1 FROM dbo.uv_asistencia a WHERE a.idSesion = s.id)
                            OR EXISTS (SELECT 1 FROM dbo.uv_toma_asistencia t WHERE t.idSesion = s.id), 1, 0) AS BIT),
                   CAST(IIF(EXISTS (SELECT 1 FROM @slots x WHERE x.inicioUtc = s.fechaHoraInicio AND x.finUtc = s.fechaHoraFin), 1, 0) AS BIT)
            FROM dbo.uv_sesion_v2 s WHERE s.idGrupo = @idGrupo;

            SELECT @sesionesConservadas = COUNT(*), @minutosConservados = SUM(minutos)
            FROM @existentes WHERE esFutura = 0 OR esGenerada = 0 OR esProtegida = 1;
            SET @minutosConservados = IIF(@minutosConservados IS NULL, 0, @minutosConservados);

            SELECT @sesionesQueSeRetiran = COUNT(*) FROM @existentes WHERE esFutura = 1 AND esGenerada = 1 AND esProtegida = 0 AND encaja = 0;
            SELECT @sesionesQueSeConservan = COUNT(*) FROM @existentes WHERE esFutura = 1 AND encaja = 1;
            SELECT @sesionesQueSeCrean = COUNT(*)
            FROM @slots x
            WHERE x.estado IN ('PROGRAMADA', 'CANCELADA_POR_FESTIVO', 'CANCELADA_POR_RECESO')
              AND NOT EXISTS (SELECT 1 FROM @existentes e WHERE e.inicioUtc = x.inicioUtc AND e.finUtc = x.finUtc);
        END

        -- Minutos que el grupo tendria: los programados mas los conservados de un grupo existente
        SET @minutosPrevistos = @minutosProgramados + IIF(@minutosConservados IS NULL, 0, @minutosConservados);

        -- PASO 11: conflictos del horario (mismas reglas que usp_guardar_horarios_grupo, como datos)
        -- HOR_003: franjas traslapadas del propio horario (las contiguas se permiten)
        INSERT INTO @conflictos (codigo, severidad, param1, param2, franja)
        SELECT TOP 1 'HOR_003', 'BLOQUEANTE',
               CONCAT(a.nombreDia, ' ', CONVERT(CHAR(5), a.horaInicio, 108), '-', CONVERT(CHAR(5), a.horaFin, 108)),
               CONCAT(b.nombreDia, ' ', CONVERT(CHAR(5), b.horaInicio, 108), '-', CONVERT(CHAR(5), b.horaFin, 108)),
               CONCAT(a.nombreDia, ' ', CONVERT(CHAR(5), a.horaInicio, 108), '-', CONVERT(CHAR(5), a.horaFin, 108))
        FROM @franjas a INNER JOIN @franjas b ON b.idDia = a.idDia AND b.secuencia > a.secuencia
        WHERE a.horaInicio < b.horaFin AND a.horaFin > b.horaInicio
        ORDER BY a.secuencia, b.secuencia;

        -- HOR_007 / HOR_008: duracion de cada franja y ventana horaria (parametro ausente omite la regla)
        INSERT INTO @conflictos (codigo, severidad, param1, param2, param3, franja)
        SELECT 'HOR_007', 'BLOQUEANTE',
               CONCAT(nombreDia, ' ', CONVERT(CHAR(5), horaInicio, 108), '-', CONVERT(CHAR(5), horaFin, 108)),
               CAST(@duracionMinima AS NVARCHAR(20)), CAST(@duracionMaxima AS NVARCHAR(20)),
               CONCAT(nombreDia, ' ', CONVERT(CHAR(5), horaInicio, 108), '-', CONVERT(CHAR(5), horaFin, 108))
        FROM @franjas
        WHERE (@duracionMinima IS NOT NULL AND DATEDIFF(MINUTE, horaInicio, horaFin) < @duracionMinima)
           OR (@duracionMaxima IS NOT NULL AND DATEDIFF(MINUTE, horaInicio, horaFin) > @duracionMaxima)
        ORDER BY secuencia;

        INSERT INTO @conflictos (codigo, severidad, param1, param2, franja)
        SELECT 'HOR_008', 'BLOQUEANTE',
               CONCAT(nombreDia, ' ', CONVERT(CHAR(5), horaInicio, 108), '-', CONVERT(CHAR(5), horaFin, 108)),
               CONCAT(CONVERT(CHAR(5), @ventanaInicio, 108), '-', CONVERT(CHAR(5), @ventanaFin, 108)),
               CONCAT(nombreDia, ' ', CONVERT(CHAR(5), horaInicio, 108), '-', CONVERT(CHAR(5), horaFin, 108))
        FROM @franjas
        WHERE @ventanaInicio IS NOT NULL AND @ventanaFin IS NOT NULL AND (horaInicio < @ventanaInicio OR horaFin > @ventanaFin)
        ORDER BY secuencia;

        -- HOR_006 (B5): las horas semanales de las franjas igualan, exacto, las de la materia
        IF @horasSemanalesMateria IS NOT NULL AND @minutosSemanales <> @horasSemanalesMateria * 60
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('HOR_006', 'BLOQUEANTE',
                    IIF(@minutosSemanales % 60 = 0, CAST(@minutosSemanales / 60 AS NVARCHAR(20)), CAST(CAST(@minutosSemanales / 60.0 AS DECIMAL(6, 2)) AS NVARCHAR(20))),
                    CAST(@horasSemanalesMateria AS NVARCHAR(20)));
        END

        -- HOR_002: el docente no tiene otro grupo a la misma hora en el periodo
        INSERT INTO @conflictos (codigo, severidad, param1, param2, franja)
        SELECT TOP 1 'HOR_002', 'BLOQUEANTE', hx.nombreGrupo,
               CONCAT(hx.nombreDia, ' ', CONVERT(CHAR(5), hx.horaInicio, 108), '-', CONVERT(CHAR(5), hx.horaFin, 108)),
               CONCAT(f.nombreDia, ' ', CONVERT(CHAR(5), f.horaInicio, 108), '-', CONVERT(CHAR(5), f.horaFin, 108))
        FROM @franjas f
        INNER JOIN dbo.uv_horario hx ON hx.idDia = f.idDia AND hx.idPeriodoAcademico = @idPeriodoRes
             AND (@idGrupo IS NULL OR hx.idGrupo <> @idGrupo)
        INNER JOIN dbo.uv_grupo gx ON gx.id = hx.idGrupo AND gx.idDocente = @idDocenteRes
        WHERE f.horaInicio < hx.horaFin AND f.horaFin > hx.horaInicio
        ORDER BY f.secuencia;

        -- HOR_009 (B9): el horario nuevo no cruza con otros grupos de los estudiantes ya inscritos (solo grupo existente)
        IF @idGrupo IS NOT NULL
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2, franja)
            SELECT 'HOR_009', 'BLOQUEANTE', CAST(COUNT(DISTINCT egNuevo.idEstudiante) AS NVARCHAR(20)),
                   MIN(CONCAT(f.nombreDia, ' ', CONVERT(CHAR(5), f.horaInicio, 108), '-', CONVERT(CHAR(5), f.horaFin, 108))),
                   MIN(CONCAT(f.nombreDia, ' ', CONVERT(CHAR(5), f.horaInicio, 108), '-', CONVERT(CHAR(5), f.horaFin, 108)))
            FROM @franjas f
            INNER JOIN dbo.uv_horario hx ON hx.idDia = f.idDia AND hx.idPeriodoAcademico = @idPeriodoRes AND hx.idGrupo <> @idGrupo
            INNER JOIN dbo.uv_estudiante_grupo egOtro ON egOtro.idGrupo = hx.idGrupo AND egOtro.codigoEstadoEstudiante = @codigoMatriculaActiva
            INNER JOIN dbo.uv_estudiante_grupo egNuevo ON egNuevo.idGrupo = @idGrupo AND egNuevo.codigoEstadoEstudiante = @codigoMatriculaActiva
                 AND egNuevo.idEstudiante = egOtro.idEstudiante
            WHERE f.horaInicio < hx.horaFin AND f.horaFin > hx.horaInicio
            HAVING COUNT(*) > 0;
        END

        -- Informativos y advertencias (no bloquean)
        IF @horasSemanalesMateria IS NULL
        BEGIN
            INSERT INTO @conflictos (codigo, severidad) VALUES ('HOR_013', 'ADVERTENCIA');
        END
        ELSE IF @minutosPrevistos < @minutosEsperados
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('HOR_010', 'INFORMATIVO',
                    IIF(@minutosPrevistos % 60 = 0,
                        CAST(@minutosPrevistos / 60 AS NVARCHAR(20)),
                        CAST(CAST(@minutosPrevistos / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))),
                    IIF(@minutosEsperados % 60 = 0, CAST(@minutosEsperados / 60 AS NVARCHAR(20)), CAST(CAST(@minutosEsperados / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))));
        END
        IF @sesionesEnFestivo > 0
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('HOR_011', 'INFORMATIVO',
                    IIF(@minutosPerdidosFestivo % 60 = 0, CAST(@minutosPerdidosFestivo / 60 AS NVARCHAR(20)), CAST(CAST(@minutosPerdidosFestivo / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))),
                    CAST(@sesionesEnFestivo AS NVARCHAR(20)));
        END
        IF @sesionesEnReceso > 0
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('REC_011', 'INFORMATIVO',
                    IIF(@minutosPerdidosReceso % 60 = 0, CAST(@minutosPerdidosReceso / 60 AS NVARCHAR(20)), CAST(CAST(@minutosPerdidosReceso / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))),
                    CAST(@sesionesEnReceso AS NVARCHAR(20)));
        END
        IF @sesionesNoProgramables > 0
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('HOR_012', 'INFORMATIVO',
                    IIF(@minutosNoProgramables % 60 = 0, CAST(@minutosNoProgramables / 60 AS NVARCHAR(20)), CAST(CAST(@minutosNoProgramables / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))),
                    CONVERT(NVARCHAR(10), @fechaHoy, 23));
        END
        IF @idGrupo IS NOT NULL AND @sesionesConservadas > 0
        BEGIN
            INSERT INTO @conflictos (codigo, severidad, param1, param2)
            VALUES ('HOR_014', 'INFORMATIVO', CAST(@sesionesConservadas AS NVARCHAR(20)),
                    IIF(@minutosConservados % 60 = 0, CAST(@minutosConservados / 60 AS NVARCHAR(20)), CAST(CAST(@minutosConservados / 60.0 AS DECIMAL(10, 2)) AS NVARCHAR(20))));
        END

        -- Mensajes de usuario desde el catalogo (ningun texto vive en el codigo)
        SELECT @filaPendiente = MIN(secuencia) FROM @conflictos;
        WHILE @filaPendiente IS NOT NULL
        BEGIN
            SELECT @p1 = param1, @p2 = param2, @p3 = param3,
                   @texto = (SELECT codigo FROM @conflictos WHERE secuencia = @filaPendiente)
            FROM @conflictos WHERE secuencia = @filaPendiente;
            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @texto, @p_param1 = @p1, @p_param2 = @p2, @p_param3 = @p3,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;
            UPDATE @conflictos SET mensaje = @mensajeUsuarioResultado WHERE secuencia = @filaPendiente;
            SELECT @filaPendiente = MIN(secuencia) FROM @conflictos WHERE secuencia > @filaPendiente;
        END

        SET @puedeConfirmar = IIF(EXISTS (SELECT 1 FROM @conflictos WHERE severidad = 'BLOQUEANTE'), 0, 1);

        -- PASO 12: filas de salida
        INSERT INTO @salida (tipoFila, orden, id1, id2, id3, texto1, texto2, texto3, texto4, texto5, fecha1, fecha2,
                             entero1, entero2, entero3, entero4, entero5, entero6, entero7, entero8, entero9, entero10, entero11, entero12,
                             entero13, entero14, entero15, entero16, entero17, entero18, bandera1, bandera2, entero19, entero20)
        VALUES ('RESUMEN', 0, @idGrupo, @idAsignaturaRes, @idPeriodoRes, @codigoAsignatura, @nombreAsignatura, @nombrePeriodo, @estadoPeriodo, @zonaIana,
                @fechaInicioPeriodo, @fechaFinPeriodo,
                @horasSemanalesMateria, @minutosSemanales, @franjasPorSemana, @diasPeriodo,
                @sesionesCalendario, @sesionesProgramadas, @sesionesEnFestivo, @sesionesNoProgramables,
                @minutosCalendario, @minutosProgramados, @minutosPerdidosFestivo, @minutosNoProgramables,
                @minutosEsperados, @sesionesConservadas, @minutosConservados, @sesionesQueSeRetiran, @sesionesQueSeCrean, @sesionesQueSeConservan,
                @puedeConfirmar, CAST(IIF(@idGrupo IS NULL, 0, 1) AS BIT), @sesionesEnReceso, @minutosPerdidosReceso);

        INSERT INTO @salida (tipoFila, orden, texto1, texto2, texto3, texto4, entero1)
        SELECT 'FRANJA', secuencia, codigoDia, nombreDia, CONVERT(CHAR(5), horaInicio, 108), CONVERT(CHAR(5), horaFin, 108), DATEDIFF(MINUTE, horaInicio, horaFin)
        FROM @franjas;

        INSERT INTO @salida (tipoFila, orden, entero1, entero2, entero3, fecha1, texto3, texto4, instante1, instante2, texto1, texto2)
        SELECT 'SESION', ROW_NUMBER() OVER (ORDER BY inicioUtc), ROW_NUMBER() OVER (ORDER BY inicioUtc),
               DATEDIFF(DAY, @fechaInicioPeriodo, fecha) / 7 + 1, minutos, fecha,
               CONVERT(CHAR(5), inicioLocal, 108), CONVERT(CHAR(5), finLocal, 108), inicioUtc, finUtc, estado, nombreFestivo
        FROM @slots WHERE inicioUtc IS NOT NULL;

        INSERT INTO @salida (tipoFila, orden, fecha1, texto1, entero1)
        SELECT 'FESTIVO', ROW_NUMBER() OVER (ORDER BY fecha), fecha, MIN(nombreFestivo), COUNT(*)
        FROM @slots WHERE estado = 'CANCELADA_POR_FESTIVO' GROUP BY fecha;

        INSERT INTO @salida (tipoFila, orden, fecha1, texto1, entero1)
        SELECT 'RECESO', ROW_NUMBER() OVER (ORDER BY fecha), fecha, MIN(nombreFestivo), COUNT(*)
        FROM @slots WHERE estado = 'CANCELADA_POR_RECESO' GROUP BY fecha;

        INSERT INTO @salida (tipoFila, orden, texto1, texto2, texto3, texto4)
        SELECT 'CONFLICTO', secuencia, codigo, severidad, mensaje, franja FROM @conflictos;

        SELECT tipoFila, orden, id1, id2, id3, texto1, texto2, texto3, texto4, texto5, fecha1, fecha2, instante1, instante2,
               entero1, entero2, entero3, entero4, entero5, entero6, entero7, entero8, entero9, entero10, entero11, entero12,
               entero13, entero14, entero15, entero16, entero17, entero18, bandera1, bandera2, entero19, entero20
        FROM @salida
        ORDER BY CASE tipoFila WHEN 'RESUMEN' THEN 0 WHEN 'FRANJA' THEN 1 WHEN 'SESION' THEN 2 WHEN 'FESTIVO' THEN 3 WHEN 'RECESO' THEN 4 ELSE 5 END, orden;
    END TRY
    BEGIN CATCH
        -- PASO 13: consulta de solo lectura: el rechazo (51000) y cualquier error llegan tal cual al llamador
        THROW;
    END CATCH
END;
GO
-- >>> schema/stored-procedures/usp_toggle_estado_asignatura.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- =============================================================================
-- Procedimiento: [dbo].[usp_toggle_estado_asignatura]
-- Alterna Asignatura.estado (activa <-> inactiva). RBAC COORDINADOR que coordine TODOS los programas con vinculo activo de la
-- asignatura (usp_validar_gestion_asignatura_coordinador_interno con @exigirTodosLosProgramas = 1; si no, SEC_002 / ASI_006).
-- HU074 (migracion 58):
--   * Inactivar (1 -> 0) se rechaza con ASI_009 si la asignatura tiene grupos en un periodo academico vigente o futuro, en
--     cualquier programa: uv_periodo_academico.estado distinto de CERRADO (fecha local institucional, TIEMPO/ZONA_HORARIA_SQLSERVER;
--     misma regla que ASI_005 en usp_desvincular_asignatura_plan: fechaFin >= hoy). Grupo no tiene baja logica: cuentan todos.
--   * Reactivar (0 -> 1) siempre se permite tras las validaciones anteriores.
--   * Exito: ASI_011 (quedo activa) o ASI_012 (quedo inactiva). Resultset canonico sin cambios.
--   * @estaActivaDeseada (aditivo, opcional): NULL alterna el estado leido; 1 / 0 fija ese estado. Si la asignatura ya esta en el
--     estado pedido responde exito sin cambios (ASI_011 / ASI_012) y no evalua la regla de grupos (idempotente ante reintentos).
--   * Concurrencia: la fila de dbo.Asignatura se lee con UPDLOCK, HOLDLOCK dentro de la transaccion, antes de buscar grupos, y el
--     UPDATE ocurre en la misma transaccion. usp_crear_grupo toma el mismo bloqueo antes de validar ASI_010 e insertar: una
--     inactivacion y una creacion de grupo simultaneas sobre la misma asignatura se serializan.
-- =============================================================================
-- SKILLS-BD lote 6 (2026-11-26): sin COALESCE (IIF equivalente), IF con BEGIN/END y PASO n. La lectura con UPDLOCK,
-- HOLDLOCK sigue en la tabla. Mismo resultado.
CREATE OR ALTER PROCEDURE [dbo].[usp_toggle_estado_asignatura]
(
    @idAsignatura   UNIQUEIDENTIFIER,
    @idCorrelacion  UNIQUEIDENTIFIER,
    -- REC2 (auditoria BD 2026-10-28): ejecutor obligatorio (GEN_002 si llega NULL). El DEFAULT solo conserva la
    -- compatibilidad de firma; RBAC COORDINADOR + titularidad del PROGRAMA se validan en usp_validar_gestion_asignatura_coordinador_interno.
    @idUsuarioEjecutor UNIQUEIDENTIFIER = NULL,
    -- HU074: estado deseado (1 activa, 0 inactiva). NULL conserva el comportamiento de alternar.
    @estaActivaDeseada BIT = NULL
)
AS
    DECLARE @idCorrelacionDefecto UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idCorrelacion, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @idAsignaturaDefecto  UNIQUEIDENTIFIER = dbo.ufn_obtener_parametro_guid(@idAsignatura, 'GENERAL', 'GUID_DEFECTO_CORRELACION');
    DECLARE @estaActivaActual     BIT;
    DECLARE @estaActivaNueva      BIT;
    DECLARE @codigoResultado      NVARCHAR(10);
    DECLARE @transaccionPropia    BIT = 0;
    DECLARE @estadoPeriodoCerrado VARCHAR(20) = CAST(dbo.ufn_obtener_parametro('PERIODO', 'ESTADO_CERRADO') AS VARCHAR(20));

    -- Variables locales de respuesta
    DECLARE @mensajeUsuarioResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @mensajeTecnicoResultado NVARCHAR(4000) = dbo.ufn_obtener_parametro('GENERAL', 'CADENA_VACIA');
    DECLARE @estadoResultado         BIT = 1;

BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        -- Auditoria P2 (I-3): sin PERIODO/ESTADO_* la vista no distingue estados; se rechaza (falla cerrado) en vez de dejar pasar la operacion.
        IF @estadoPeriodoCerrado = ''
        BEGIN
            THROW 52801, 'DBCODE=CAT_009|PERIODO_ESTADOS_NO_CONFIGURADOS: faltan los parametros PERIODO/ESTADO_PLANEACION, ESTADO_ACTIVO o ESTADO_CERRADO.', 1;
        END

        -- PASO 1: Validación del identificador de correlación
        EXEC dbo.usp_validar_id_correlacion_esta_presente_interno
            @idCorrelacion = @idCorrelacionDefecto,
            @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
            @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
            @estadoResultado = @estadoResultado OUTPUT;

        -- PASO 2: Ejecutor obligatorio, perfil COORDINADOR, existencia de la asignatura y titularidad del
        --         programa (REC2: logica comun en usp_validar_gestion_asignatura_coordinador_interno)
        IF @estadoResultado = 1
        BEGIN
            EXEC dbo.usp_validar_gestion_asignatura_coordinador_interno
                @idAsignatura = @idAsignaturaDefecto,
                @idUsuarioEjecutor = @idUsuarioEjecutor,
                @idCorrelacion = @idCorrelacionDefecto,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT,
                @exigirTodosLosProgramas = 1,
                @estadoResultado = @estadoResultado OUTPUT;
        END

        -- PASO 3 (HU074): con la fila bloqueada, ASI_009 si se pide inactivar y hay grupos en un periodo vigente o futuro; si no,
        --         fija el estado pedido (o el contrario al leido). Sin cambio cuando ya esta en el estado pedido.
        IF @estadoResultado = 1
        BEGIN
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @transaccionPropia = 1;
            END

            SELECT @estaActivaActual = a.estado
            FROM dbo.Asignatura a WITH (UPDLOCK, HOLDLOCK)
            WHERE a.id = @idAsignaturaDefecto;

            SET @estaActivaNueva = IIF(@estaActivaDeseada IS NULL, IIF(@estaActivaActual = 1, 0, 1), @estaActivaDeseada);

            IF @estaActivaActual = 1 AND @estaActivaNueva = 0
               AND EXISTS (SELECT 1
                           FROM dbo.uv_grupo g
                           INNER JOIN dbo.uv_periodo_academico pa ON pa.id = g.idPeriodoAcademico
                           WHERE g.idAsignatura = @idAsignaturaDefecto AND pa.estado <> @estadoPeriodoCerrado)
            BEGIN
                SET @codigoResultado = 'ASI_009';
                SET @estadoResultado = 0;
            END
            ELSE
            BEGIN
                IF @estaActivaNueva <> @estaActivaActual
                BEGIN
                    UPDATE dbo.Asignatura
                    SET estado = @estaActivaNueva
                    WHERE id = @idAsignaturaDefecto;
                END

                SET @codigoResultado = IIF(@estaActivaNueva = 1, 'ASI_011', 'ASI_012');
            END

            IF @transaccionPropia = 1
            BEGIN
                COMMIT TRANSACTION;
            END

            EXEC dbo.usp_obtener_mensaje_catalogo
                @p_codigo = @codigoResultado,
                @mensajeUsuarioResultado = @mensajeUsuarioResultado OUTPUT,
                @mensajeTecnicoResultado = @mensajeTecnicoResultado OUTPUT;

            SET @mensajeTecnicoResultado = CONCAT(@mensajeTecnicoResultado, ' Correlacion: ', @idCorrelacionDefecto);
        END

    END TRY
    BEGIN CATCH
        -- PASO 4: Error inesperado: revierte la transaccion propia y devuelve SYS_001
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
PRINT 'MIGRACION 101 UP: completada';
GO
