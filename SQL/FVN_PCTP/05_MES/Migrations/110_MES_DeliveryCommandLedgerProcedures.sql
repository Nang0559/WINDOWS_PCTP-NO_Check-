/*
 Migration 110: site-scoped delivery command ledger and claim procedures.
 Prerequisite: 109. This is the durable idempotency/QR-claim store used by
 DeliveryStockCommandHandler; it does not itself post inventory.
 If a pre-existing candidate ledger contains rows without SiteCode, this
 migration fails closed rather than guessing which site owns historical commands.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 52010, 'Migration 110 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='109')
    THROW 52011, 'Migration 109 must be applied before migration 110.', 1;
IF OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger',N'U') IS NOT NULL
   AND COL_LENGTH(N'dbo.FVN_DeliveryCommandLedger',N'SiteCode') IS NULL
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.FVN_DeliveryCommandLedger)
        THROW 52012, 'Existing delivery command ledger has rows without SiteCode. Archive/reconcile those rows by site before applying migration 110; no automatic site assignment is safe.', 1;
    ALTER TABLE dbo.FVN_DeliveryCommandLedger ADD SiteCode nvarchar(30) NULL;
    ALTER TABLE dbo.FVN_DeliveryCommandLedger ALTER COLUMN SiteCode nvarchar(30) NOT NULL;
END;
GO

IF OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryCommandLedger
    (
        Id int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCommandLedger PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        BusinessKey nvarchar(200) NOT NULL,
        CustomerCode nvarchar(50) NOT NULL,
        DeliveryReference nvarchar(100) NOT NULL,
        PerformedBy nvarchar(100) NOT NULL,
        OccurredAt datetime2(0) NOT NULL,
        TotalQuantity int NOT NULL,
        PendingSttCsv nvarchar(1000) NOT NULL,
        CreatedAt datetime2(0) NOT NULL CONSTRAINT DF_FVN_DeliveryCommandLedger_CreatedAt DEFAULT (SYSDATETIME()),
        CONSTRAINT FK_FVN_DeliveryCommandLedger_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT CK_FVN_DeliveryCommandLedger_Qty CHECK (TotalQuantity>0),
        CONSTRAINT UQ_FVN_DeliveryCommandLedger_SiteId UNIQUE (SiteCode,Id)
    );
END;
GO
IF OBJECT_ID(N'dbo.FVN_DeliveryCommandQr',N'U') IS NOT NULL
   AND COL_LENGTH(N'dbo.FVN_DeliveryCommandQr',N'SiteCode') IS NULL
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.FVN_DeliveryCommandQr)
        THROW 52013, 'Existing delivery QR claim ledger has rows without SiteCode. Archive/reconcile those rows by site before applying migration 110.', 1;
    ALTER TABLE dbo.FVN_DeliveryCommandQr ADD SiteCode nvarchar(30) NULL;
    ALTER TABLE dbo.FVN_DeliveryCommandQr ALTER COLUMN SiteCode nvarchar(30) NOT NULL;
END;
GO
/* Normalize an older candidate column to the canonical factory key name PartNo. */
IF OBJECT_ID(N'dbo.FVN_DeliveryCommandQr',N'U') IS NOT NULL
   AND COL_LENGTH(N'dbo.FVN_DeliveryCommandQr',N'PartNo') IS NULL
   AND COL_LENGTH(N'dbo.FVN_DeliveryCommandQr',N'PartCode') IS NOT NULL
BEGIN
    EXEC sys.sp_executesql N'
        ALTER TABLE dbo.FVN_DeliveryCommandQr ADD PartNo nvarchar(100) NULL;
        UPDATE dbo.FVN_DeliveryCommandQr SET PartNo=PartCode WHERE PartNo IS NULL;
        ALTER TABLE dbo.FVN_DeliveryCommandQr ALTER COLUMN PartNo nvarchar(100) NOT NULL;';
END;
GO
GO
IF OBJECT_ID(N'dbo.FVN_DeliveryCommandQr',N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryCommandQr
    (
        Id int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryCommandQr PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        LedgerId int NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        QrKey nvarchar(450) NOT NULL,
        CreatedAt datetime2(0) NOT NULL CONSTRAINT DF_FVN_DeliveryCommandQr_CreatedAt DEFAULT (SYSDATETIME()),
        CONSTRAINT FK_FVN_DeliveryCommandQr_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
        CONSTRAINT FK_FVN_DeliveryCommandQr_Ledger FOREIGN KEY (SiteCode,LedgerId)
            REFERENCES dbo.FVN_DeliveryCommandLedger(SiteCode,Id)
    );
END;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger') AND name=N'UX_FVN_DeliveryCommandLedger_SiteBusinessKey')
    CREATE UNIQUE INDEX UX_FVN_DeliveryCommandLedger_SiteBusinessKey ON dbo.FVN_DeliveryCommandLedger(SiteCode,BusinessKey);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandQr') AND name=N'UX_FVN_DeliveryCommandQr_SiteQrKey')
    CREATE UNIQUE INDEX UX_FVN_DeliveryCommandQr_SiteQrKey ON dbo.FVN_DeliveryCommandQr(SiteCode,QrKey);
GO

IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger') AND name=N'UQ_FVN_DeliveryCommandLedger_SiteId')
    ALTER TABLE dbo.FVN_DeliveryCommandLedger ADD CONSTRAINT UQ_FVN_DeliveryCommandLedger_SiteId UNIQUE(SiteCode,Id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandLedger') AND name=N'FK_FVN_DeliveryCommandLedger_Site')
    ALTER TABLE dbo.FVN_DeliveryCommandLedger ADD CONSTRAINT FK_FVN_DeliveryCommandLedger_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandQr') AND name=N'FK_FVN_DeliveryCommandQr_Site')
    ALTER TABLE dbo.FVN_DeliveryCommandQr ADD CONSTRAINT FK_FVN_DeliveryCommandQr_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID(N'dbo.FVN_DeliveryCommandQr') AND name=N'FK_FVN_DeliveryCommandQr_SiteLedger')
    ALTER TABLE dbo.FVN_DeliveryCommandQr ADD CONSTRAINT FK_FVN_DeliveryCommandQr_SiteLedger FOREIGN KEY(SiteCode,LedgerId) REFERENCES dbo.FVN_DeliveryCommandLedger(SiteCode,Id);
GO

IF OBJECT_ID(N'dbo.usp_FVN_DeliveryCommandLedger_Find',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DeliveryCommandLedger_Find AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DeliveryCommandLedger_Find
    @SiteCode nvarchar(30),
    @BusinessKey nvarchar(200)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TotalQuantity
    FROM dbo.FVN_DeliveryCommandLedger WITH (UPDLOCK,HOLDLOCK)
    WHERE SiteCode=@SiteCode AND BusinessKey=@BusinessKey;
END;
GO

IF OBJECT_ID(N'dbo.usp_FVN_DeliveryCommandLedger_Insert',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DeliveryCommandLedger_Insert AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DeliveryCommandLedger_Insert
    @SiteCode nvarchar(30),
    @BusinessKey nvarchar(200),
    @CustomerCode nvarchar(50),
    @DeliveryReference nvarchar(100),
    @PerformedBy nvarchar(100),
    @OccurredAt datetime2(0),
    @TotalQuantity int,
    @PendingSttCsv nvarchar(1000)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52020, N'Site không hoạt động.', 1;
    INSERT dbo.FVN_DeliveryCommandLedger
        (SiteCode,BusinessKey,CustomerCode,DeliveryReference,PerformedBy,OccurredAt,TotalQuantity,PendingSttCsv)
    VALUES
        (@SiteCode,@BusinessKey,@CustomerCode,@DeliveryReference,@PerformedBy,@OccurredAt,@TotalQuantity,@PendingSttCsv);
    SELECT CONVERT(int,SCOPE_IDENTITY()) AS Id;
END;
GO

IF OBJECT_ID(N'dbo.usp_FVN_DeliveryCommandQr_Claim',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_DeliveryCommandQr_Claim AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_DeliveryCommandQr_Claim
    @SiteCode nvarchar(30),
    @LedgerId int,
    @PartNo nvarchar(100),
    @QrKey nvarchar(450)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartNo,QrKey)
    SELECT @SiteCode,@LedgerId,@PartNo,@QrKey
    WHERE NOT EXISTS
    (
        SELECT 1 FROM dbo.FVN_DeliveryCommandQr WITH (UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND QrKey=@QrKey
    );
    SELECT CONVERT(bit,CASE WHEN @@ROWCOUNT=1 THEN 1 ELSE 0 END) AS Claimed;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='110')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('110',N'Site-scoped delivery command ledger and QR claim procedures');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='110';
GO
