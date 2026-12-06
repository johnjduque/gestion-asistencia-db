USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- UTC-ZONA-001 (2026-12-06, docs/work-items/UTC-ZONA-001-sesiones-futuras/CONTRACT.md): hora local y NOMBRE de la zona
-- (IANA y su equivalente de SQL Server) con que se programo cada sesion futura. dbo.Sesion guarda el instante UTC; esta
-- tabla guarda la intencion "09:00 en America/Bogota" para que usp_recalcular_sesiones_futuras_zona vuelva a calcular el
-- instante si cambian las reglas de la zona (tzdata). No altera dbo.Sesion (congelada, DB-GP-001).
--   fechaHoraInicioUtcVigente / fechaHoraFinUtcVigente: instante de dbo.Sesion la ultima vez que se capturo o recalculo.
--   Si dbo.Sesion ya no coincide, la sesion se reprogramo por otro flujo y la hora local se vuelve a capturar.
IF OBJECT_ID('dbo.[SesionHorarioLocal]', 'U') IS NULL
BEGIN
    CREATE TABLE [dbo].[SesionHorarioLocal] (
        [sesion]                    UNIQUEIDENTIFIER NOT NULL,
        [fechaHoraInicioLocal]      DATETIME2(7)     NOT NULL,
        [fechaHoraFinLocal]         DATETIME2(7)     NOT NULL,
        [zonaHorariaIana]           NVARCHAR(64)     NOT NULL,
        [zonaHorariaSqlServer]      NVARCHAR(128)    NOT NULL,
        [fechaHoraInicioUtcVigente] DATETIME2(7)     NOT NULL,
        [fechaHoraFinUtcVigente]    DATETIME2(7)     NOT NULL,
        [fechaRegistroUtc]          DATETIME2(7)     NOT NULL CONSTRAINT [DF_SesionHorarioLocal_fechaRegistroUtc] DEFAULT SYSUTCDATETIME(),
        [fechaRecalculoUtc]         DATETIME2(7)     NULL,
        [idCorrelacion]             UNIQUEIDENTIFIER NOT NULL,
        CONSTRAINT [PK_SesionHorarioLocal] PRIMARY KEY CLUSTERED ([sesion]),
        CONSTRAINT [CK_SesionHorarioLocal_RangoLocal] CHECK ([fechaHoraFinLocal] > [fechaHoraInicioLocal]),
        CONSTRAINT [CK_SesionHorarioLocal_RangoUtc] CHECK ([fechaHoraFinUtcVigente] > [fechaHoraInicioUtcVigente])
    );
END
GO

IF OBJECT_ID('dbo.FK_SesionHorarioLocal_Sesion', 'F') IS NULL
    ALTER TABLE [dbo].[SesionHorarioLocal] WITH CHECK
    ADD CONSTRAINT [FK_SesionHorarioLocal_Sesion] FOREIGN KEY ([sesion]) REFERENCES [dbo].[Sesion] ([id]);
GO
