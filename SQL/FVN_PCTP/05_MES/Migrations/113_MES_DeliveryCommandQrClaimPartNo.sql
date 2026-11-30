/*
 Migration 113: canonicalize the delivery QR claim procedure after migration 110.
 Fixes deployed variants that still reference the retired PartCode column.
 Canonical factory key is PartNo; SiteCode + QrKey is the unique claim.
 This migration is additive/idempotent and does not touch legacy stock tables.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 52140, 'Migration 113 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='110')
    THROW 52141, 'Migration 110 must be applied before migration 113.', 1;
GO

IF OBJECT_ID(N'dbo.FVN_DeliveryCommandQr',N'U') IS NULL
    THROW 52142, 'dbo.FVN_DeliveryCommandQr is missing; apply migration 110 first.', 1;
IF COL_LENGTH(N'dbo.FVN_DeliveryCommandQr',N'PartNo') IS NULL
    THROW 52143, 'dbo.FVN_DeliveryCommandQr.PartNo is missing; reconcile table schema before migration 113.', 1;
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

    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@PartNo)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@QrKey)),N'') IS NULL
       OR @LedgerId<=0
        THROW 52144, N'Thiếu SiteCode, PartNo, QrKey hoặc LedgerId không hợp lệ.', 1;

    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52145, N'Site không hoạt động.', 1;

    /*
      Use the canonical PartNo column only. The serializable key-range lock
      and unique index prevent two sessions claiming the same QR concurrently.
      A duplicate returns Claimed=0 so the caller can rollback the command.
    */
    INSERT dbo.FVN_DeliveryCommandQr(SiteCode,LedgerId,PartNo,QrKey)
    SELECT @SiteCode,@LedgerId,@PartNo,@QrKey
    WHERE NOT EXISTS
    (
        SELECT 1
        FROM dbo.FVN_DeliveryCommandQr WITH (UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND QrKey=@QrKey
    );

    SELECT CONVERT(bit,CASE WHEN @@ROWCOUNT=1 THEN 1 ELSE 0 END) AS Claimed;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='113')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('113',N'Canonical delivery QR claim PartNo procedure');
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='113';
GO
