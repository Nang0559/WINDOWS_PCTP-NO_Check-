/*
 Migration 174: IFS map center card for IFS "Production Line by Part" (stage 12 MÃ HÀNG THEO CHUYỀN).

 MES.vw_FVN_ProductionLinePartMapHub: one row per Site, same columns as the other hub views
 (SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc).
   TotalCount   = production lines of the Site that are usable for plans (active IFS line + active MES.FVN_ProductionLotCodeMap row)
   MappedCount  = of those, lines that have at least one synchronized part in IFS.FVN_ProductionLinePart
   PendingCount = lines whose plan upload is refused (migration 173 fails closed) until PRODUCTION_LINE_PART is synchronized
 Read-only; no table is changed. Apply after 173, in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 59220, 'Migration 174 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 59221, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '173')
    THROW 59222, 'Migration 173 (IFS production line part sync) must be applied before 174.', 1;
IF OBJECT_ID(N'IFS.FVN_ProductionLinePart', N'U') IS NULL
    THROW 59223, 'IFS.FVN_ProductionLinePart is missing (migration 173).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '174')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_ProductionLinePartMapHub', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionLinePartMapHub;
    EXEC(N'
    CREATE VIEW MES.vw_FVN_ProductionLinePartMapHub
    AS
    SELECT m.SiteCode,
           CONVERT(nvarchar(40), N''PRODUCTION_LINE_PART'') AS StageCode,
           CONVERT(int, 12) AS StageOrder,
           CONVERT(int, COUNT(*)) AS TotalCount,
           CONVERT(int, SUM(CASE WHEN p.PartCount > 0 THEN 1 ELSE 0 END)) AS MappedCount,
           CONVERT(int, SUM(CASE WHEN p.PartCount = 0 THEN 1 ELSE 0 END)) AS PendingCount,
           MAX(p.LastSyncUtc) AS LastSyncUtc
    FROM MES.FVN_ProductionLotCodeMap AS m
    JOIN IFS.FVN_ProductionLine AS l
      ON l.SiteCode = m.SiteCode AND l.ProductionLineCode = m.PlanProductionLineCode AND l.IsActive = 1
    OUTER APPLY (SELECT COUNT(*) AS PartCount, MAX(x.SyncedAtUtc) AS LastSyncUtc
                 FROM IFS.FVN_ProductionLinePart AS x
                 WHERE x.SiteCode = m.SiteCode AND x.ProductionLineCode = m.PlanProductionLineCode AND x.IsPresentInIfs = 1) AS p
    WHERE m.IsActive = 1
    GROUP BY m.SiteCode;');

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('174', N'IFS map center hub for production line by part');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '174';
GO
