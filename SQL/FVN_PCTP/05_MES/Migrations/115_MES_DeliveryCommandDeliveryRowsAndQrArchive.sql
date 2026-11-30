/*
 Migration 115: delivery command to multiple delivery rows and immutable QR archive.
 Prerequisite: 114.
 QR scans are removed from the active MAIN/DB stream only after their complete payload
 is archived and linked to the exact delivery row in the same stock command transaction.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 52190,'Migration 115 may run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114')
    THROW 52191,'Migration 114 must be applied before migration 115.',1;
IF OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DeliveryCommandQr',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG',N'U') IS NULL
    THROW 52192,'Delivery ledger and history tables are required.',1;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='020')
    THROW 52195,'Migration 020 must be applied before QR archive migration 115.',1;
IF OBJECT_ID(N'dbo.FVN_DocQrCode',N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NULL
    THROW 52196,'Both canonical QR streams are required for migration 115.',1;
GO
IF COL_LENGTH(N'dbo.FVN_DeliveryCommandLedger',N'DeliveryRowId') IS NULL
   OR COL_LENGTH(N'dbo.FVN_DeliveryCommandQr',N'DeliveryRowId') IS NULL
    THROW 52197,'Migration 017 delivery-row links are required before migration 115.',1;
GO

IF OBJECT_ID(N'dbo.FVN_DeliveryCommandDeliveryRow',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryCommandDeliveryRow
    (
        SiteCode nvarchar(30) NOT NULL,
        LedgerId int NOT NULL,
        DeliveryRowId bigint NOT NULL,
        LinkedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryCommandDeliveryRow_Linked DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT PK_FVN_DeliveryCommandDeliveryRow PRIMARY KEY(SiteCode,LedgerId,DeliveryRowId),
        CONSTRAINT FK_FVN_DeliveryCommandDeliveryRow_Ledger FOREIGN KEY(SiteCode,LedgerId)
            REFERENCES dbo.FVN_DeliveryCommandLedger(SiteCode,Id),
        CONSTRAINT FK_FVN_DeliveryCommandDeliveryRow_Delivery FOREIGN KEY(SiteCode,DeliveryRowId)
            REFERENCES dbo.FVN_LUUPHIEUGIAOHANG(SiteCode,DeliveryRowId)
    );
    CREATE INDEX IX_FVN_DeliveryCommandDeliveryRow_Delivery
        ON dbo.FVN_DeliveryCommandDeliveryRow(SiteCode,DeliveryRowId);
END;
GO

IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandDeliveryRow') AND name=N'UX_FVN_DeliveryCommandDeliveryRow_SiteDelivery')
    CREATE UNIQUE INDEX UX_FVN_DeliveryCommandDeliveryRow_SiteDelivery
        ON dbo.FVN_DeliveryCommandDeliveryRow(SiteCode,DeliveryRowId);
GO

IF OBJECT_ID(N'dbo.FVN_DeliveryQrArchive',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryQrArchive
    (
        QrArchiveId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryQrArchive PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        QrStream varchar(10) NOT NULL,
        QrRowId bigint NOT NULL,
        DeliveryRowId bigint NOT NULL,
        LOTFCC nvarchar(1000) NULL,
        MAHANGFCC nvarchar(60) NULL,
        SLTEMFCC smallint NULL,
        LOTHVN nvarchar(500) NULL,
        MAHANGHVN nvarchar(60) NULL,
        SLTEMHVN smallint NULL,
        [STATUS] smallint NULL,
        MAFCC nvarchar(50) NULL,
        STT smallint NULL,
        KETQUA nvarchar(30) NULL,
        CUA nvarchar(10) NULL,
        TRUYEN nvarchar(50) NULL,
        GIO nvarchar(50) NULL,
        STTBAN int NULL,
        SUALOTHVN nchar(30) NULL,
        SourceTgluu binary(8) NULL,
        FindTem nvarchar(50) NULL,
        SOPHIEU nvarchar(50) NULL,
        PartNoFcc nvarchar(100) NULL,
        PartNoHvn nvarchar(100) NULL,
        SourceCreatedAtUtc datetime2(3) NULL,
        ArchivedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryQrArchive_Archived DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT CK_FVN_DeliveryQrArchive_Stream CHECK(QrStream IN ('MAIN','DB')),
        CONSTRAINT UQ_FVN_DeliveryQrArchive_Qr UNIQUE(SiteCode,QrStream,QrRowId),
        CONSTRAINT FK_FVN_DeliveryQrArchive_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT FK_FVN_DeliveryQrArchive_Delivery FOREIGN KEY(SiteCode,DeliveryRowId)
            REFERENCES dbo.FVN_LUUPHIEUGIAOHANG(SiteCode,DeliveryRowId)
    );
    CREATE INDEX IX_FVN_DeliveryQrArchive_Delivery
        ON dbo.FVN_DeliveryQrArchive(SiteCode,DeliveryRowId,QrArchiveId);
    CREATE INDEX IX_FVN_DeliveryQrArchive_Lot
        ON dbo.FVN_DeliveryQrArchive(SiteCode,PartNoFcc,LOTFCC);
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='115')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('115',N'Multi-row delivery command links and immutable QR scan archive');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='115';
GO
