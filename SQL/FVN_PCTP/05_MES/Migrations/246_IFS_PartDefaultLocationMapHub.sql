/*
 Migration 246: IFS map center card 13 (manufactured part -> location that receives after production).
   TotalCount   = manufactured parts (TYPE_CODE_DB 1/2) of the Site
   MappedCount  = of those, ReceiptStatus = 'READY' (migration 245)
   PendingCount = the rest (fix the IFS default location or the warehouse mapping)
 Read-only. Apply after 245.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58000, N'Migration 246 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
    THROW 58001, N'Cần chạy migration 245 trước migration 246.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '246')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_PartDefaultLocationMapHub', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_PartDefaultLocationMapHub;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_PartDefaultLocationMapHub
    AS
    SELECT SiteCode,
           CONVERT(nvarchar(40), N''INVENTORY_PART_DEF_LOC'') AS StageCode,
           CONVERT(int, 13) AS StageOrder,
           CONVERT(int, COUNT(*)) AS TotalCount,
           CONVERT(int, SUM(CASE WHEN ReceiptStatus = ''READY'' THEN 1 ELSE 0 END)) AS MappedCount,
           CONVERT(int, SUM(CASE WHEN ReceiptStatus = ''READY'' THEN 0 ELSE 1 END)) AS PendingCount,
           MAX(SyncedAtUtc) AS LastSyncUtc
    FROM MES.vw_FVN_PartProductionReceiptDestination
    WHERE IsManufacturedPart = 1
    GROUP BY SiteCode;');

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('246', N'IFS map center hub for part production receipt location');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
