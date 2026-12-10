-- ============================================================================
-- MIGRACION UP 113: alternar el estado del plan de estudios de forma atomica (E2E P1, V2B-011)
--   Crea usp_alternar_estado_plan_estudio (bloqueo UPDLOCK, HOLDLOCK sobre el plan; invoca usp_cambiar_estado_plan_estudio dentro de la
--   misma transaccion) y concede EXECUTE al rol runtime. Dos alternancias concurrentes ya no se pierden.
--   Idempotente.
-- ============================================================================
:on error exit
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO
PRINT 'MIGRACION UP 113: alternar el estado del plan de estudios de forma atomica';
GO
-- >>> schema/stored-procedures/usp_alternar_estado_plan_estudio.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E V2B-011 (migracion 113): alterna el estado de un plan de estudios (activo <-> inactivo) de forma atomica.
-- El backend calculaba el estado deseado leyendo el actual y llamaba a usp_cambiar_estado_plan_estudio: dos alternancias
-- concurrentes leian el mismo estado y una se perdia. Aqui la fila del plan se bloquea (UPDLOCK, HOLDLOCK) antes de leer el
-- estado y la escritura ocurre en la misma transaccion; la segunda espera y alterna sobre el resultado de la primera.
-- Toda la validacion (correlacion, RBAC COORDINADOR, existencia PLA_002 y titularidad del programa) la hace
-- usp_cambiar_estado_plan_estudio, que este SP invoca dentro de su transaccion. Si el plan no existe se le pasa el estado 1 solo para
-- que esa validacion lo rechace con PLA_002.
CREATE OR ALTER PROCEDURE [dbo].[usp_alternar_estado_plan_estudio]
(
    @idPlanEstudio      UNIQUEIDENTIFIER,
    @idCorrelacion      UNIQUEIDENTIFIER,
    @idUsuarioEjecutor  UNIQUEIDENTIFIER = NULL
)
AS
    DECLARE @estaActivo                 BIT;
    DECLARE @estadoDeseado              BIT;
    DECLARE @conteoTransaccionesInicial INT = 0;
    DECLARE @transaccionPropia          BIT = 0;
    DECLARE @savepointCreado            BIT = 0;
    DECLARE @estadoTransaccionCatch     INT;
    DECLARE @resultado TABLE (
        idCorrelacion           UNIQUEIDENTIFIER,
        mensajeUsuarioResultado NVARCHAR(4000),
        mensajeTecnicoResultado NVARCHAR(4000),
        estadoResultado         BIT
    );
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        SET @conteoTransaccionesInicial = @@TRANCOUNT;
        IF @conteoTransaccionesInicial = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @transaccionPropia = 1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION sp_alternar_estado_plan;
            SET @savepointCreado = 1;
        END

        SELECT @estaActivo = pe.estado FROM dbo.PlanEstudio pe WITH (UPDLOCK, HOLDLOCK) WHERE pe.id = @idPlanEstudio;
        SET @estadoDeseado = CASE WHEN @estaActivo IS NULL THEN 1 WHEN @estaActivo = 1 THEN 0 ELSE 1 END;

        INSERT INTO @resultado (idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado)
        EXEC dbo.usp_cambiar_estado_plan_estudio
            @idPlanEstudio = @idPlanEstudio, @estaActivo = @estadoDeseado,
            @idCorrelacion = @idCorrelacion, @idUsuarioEjecutor = @idUsuarioEjecutor;

        IF @transaccionPropia = 1
        BEGIN
            IF XACT_STATE() = 1 AND EXISTS (SELECT 1 FROM @resultado WHERE estadoResultado = 1)
            BEGIN
                COMMIT TRANSACTION;
            END
            ELSE IF XACT_STATE() <> 0
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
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
            ROLLBACK TRANSACTION sp_alternar_estado_plan;
        END;
        THROW;
    END CATCH

    SELECT idCorrelacion, mensajeUsuarioResultado, mensajeTecnicoResultado, estadoResultado FROM @resultado;
END;
GO
-- >>> schema/security/rol_asistencias_runtime_p1_alternar_plan.sql
USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- E2E V2B-011 (migracion 113): EXEC del SP publico que alterna el estado del plan de estudios de forma atomica. Aditivo e idempotente.
IF DATABASE_PRINCIPAL_ID(N'rol_asistencias_runtime') IS NULL
    CREATE ROLE [rol_asistencias_runtime] AUTHORIZATION [dbo];
GO

IF OBJECT_ID(N'dbo.usp_alternar_estado_plan_estudio', N'P') IS NULL
    THROW 52150, 'P1_RUNTIME_GRANT: usp_alternar_estado_plan_estudio requerido ausente.', 1;
GO

GRANT EXECUTE ON [dbo].[usp_alternar_estado_plan_estudio] TO [rol_asistencias_runtime];
GO
PRINT 'MIGRACION UP 113: completada';
GO
