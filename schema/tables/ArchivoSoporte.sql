USE [gestionasistenciadb];
GO
SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

-- LB-004D (ONE_TABLE): metadata durable del soporte de una solicitud de revision de asistencia.
-- Los bytes viven fuera de SQL (storage de objetos); aqui solo se conserva lo necesario para
-- identificar, autorizar, vincular y verificar la integridad. No se persisten bucket, objectKey,
-- URL ni datos de compresion: son detalle de Infrastructure y permiten cambiar de proveedor
-- (MinIO -> Azure Blob / S3) sin tocar fileId ni relaciones academicas.
--
-- Convencion temporal: las columnas *Utc son instantes UTC en DATETIME2(7) (contrato UTC v2).
-- DATETIME2 no almacena zona; el contrato es UTC por nombre de columna. Se generan con
-- SYSUTCDATETIME(), nunca con GETDATE()/CURRENT_TIMESTAMP.
--
-- Las FK viven en zz_foreign_keys.sql (se despliegan tras todas las tablas).
IF OBJECT_ID('dbo.[ArchivoSoporte]', 'U') IS NULL
BEGIN
    CREATE TABLE [dbo].[ArchivoSoporte] (
        [id]                          uniqueidentifier NOT NULL,
        [usuarioPropietario]          uniqueidentifier NOT NULL,
        [solicitudRevisionAsistencia] uniqueidentifier NULL,
        [nombreOriginal]              nvarchar(250)    NOT NULL,
        [tipoContenido]               varchar(50)      NOT NULL,
        [tamanioBytes]                bigint           NOT NULL,
        [checksumSha256]              char(64)         NOT NULL,
        [estado]                      varchar(10)      NOT NULL,
        [fechaRegistroUtc]            datetime2(7)     NOT NULL,
        [fechaAdjuncionUtc]           datetime2(7)     NULL,
        [fechaCambioEstadoUtc]        datetime2(7)     NOT NULL,
        [idCorrelacionRegistro]       uniqueidentifier NOT NULL,
        [idCorrelacionAdjuncion]      uniqueidentifier NULL,
        [fechaBorradoObjetoUtc]       datetime2(7)     NULL,
        CONSTRAINT [PK_ArchivoSoporte] PRIMARY KEY CLUSTERED ([id]),
        CONSTRAINT [CK_ArchivoSoporte_Estado]
            CHECK ([estado] IN ('DRAFT', 'ATTACHED', 'ORPHAN')),
        CONSTRAINT [CK_ArchivoSoporte_TipoContenido]
            CHECK ([tipoContenido] IN ('application/pdf', 'image/png', 'image/jpeg')),
        CONSTRAINT [CK_ArchivoSoporte_Tamanio]
            CHECK ([tamanioBytes] > 0),
        CONSTRAINT [CK_ArchivoSoporte_Checksum]
            CHECK (LEN([checksumSha256]) = 64 AND [checksumSha256] NOT LIKE '%[^0-9a-f]%' COLLATE Latin1_General_BIN),
        CONSTRAINT [CK_ArchivoSoporte_EstadoVinculo]
            CHECK (
                ([estado] = 'ATTACHED'
                    AND [solicitudRevisionAsistencia] IS NOT NULL
                    AND [fechaAdjuncionUtc] IS NOT NULL
                    AND [idCorrelacionAdjuncion] IS NOT NULL)
                OR
                ([estado] IN ('DRAFT', 'ORPHAN')
                    AND [solicitudRevisionAsistencia] IS NULL
                    AND [fechaAdjuncionUtc] IS NULL
                    AND [idCorrelacionAdjuncion] IS NULL)
            ),
        CONSTRAINT [CK_ArchivoSoporte_BorradoObjeto]
            CHECK ([fechaBorradoObjetoUtc] IS NULL OR [estado] = 'ORPHAN')
    );
END
GO

-- CULM-001 D.2 ([SUPUESTO-D-02], DEC-042): varios soportes por solicitud (hasta ARCHIVOS/MAXIMO_SOPORTES_POR_RECLAMO; un fileId
-- pertenece a una sola solicitud por la PK). El indice unico filtrado UX_ArchivoSoporte_Solicitud se reemplaza por este indice
-- no unico y no filtrado, que ademas cierra TD-059 (con el indice unico filtrado y la FK habilitada, cualquier DELETE sobre
-- SolicitudRevisionAsistencia fallaba con Msg 8624/8622 del procesador de consultas; verificado por D2-14).
IF EXISTS (
    SELECT 1 FROM sys.indexes
    WHERE object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'UX_ArchivoSoporte_Solicitud'
)
    DROP INDEX [UX_ArchivoSoporte_Solicitud] ON [dbo].[ArchivoSoporte];
GO
IF NOT EXISTS (
    SELECT 1 FROM sys.indexes
    WHERE object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'IX_ArchivoSoporte_Solicitud'
)
    CREATE NONCLUSTERED INDEX [IX_ArchivoSoporte_Solicitud]
    ON [dbo].[ArchivoSoporte] ([solicitudRevisionAsistencia])
    INCLUDE ([estado], [nombreOriginal], [tipoContenido], [tamanioBytes], [fechaAdjuncionUtc]);
GO

IF NOT EXISTS (
    SELECT 1 FROM sys.indexes
    WHERE object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'IX_ArchivoSoporte_UsuarioPropietario'
)
    CREATE NONCLUSTERED INDEX [IX_ArchivoSoporte_UsuarioPropietario]
    ON [dbo].[ArchivoSoporte] ([usuarioPropietario]);
GO

-- DEUDA-002 C / TD-130 (migracion 105): instante UTC en que el servidor confirmo el borrado del objeto de un soporte huerfano en el
-- almacenamiento (o que ya no existia). NULL = borrado pendiente: la tarea programada de depuracion lo reintenta en cada pasada.
-- Solo un soporte huerfano puede tener la marca. Los bloques de abajo cubren las bases creadas antes de la 105.
IF COL_LENGTH('dbo.ArchivoSoporte', 'fechaBorradoObjetoUtc') IS NULL
    ALTER TABLE [dbo].[ArchivoSoporte] ADD [fechaBorradoObjetoUtc] datetime2(7) NULL;
GO
IF NOT EXISTS (
    SELECT 1 FROM sys.check_constraints
    WHERE parent_object_id = OBJECT_ID('dbo.ArchivoSoporte') AND name = 'CK_ArchivoSoporte_BorradoObjeto'
)
    ALTER TABLE [dbo].[ArchivoSoporte] WITH CHECK ADD CONSTRAINT [CK_ArchivoSoporte_BorradoObjeto]
        CHECK ([fechaBorradoObjetoUtc] IS NULL OR [estado] = 'ORPHAN');
GO
