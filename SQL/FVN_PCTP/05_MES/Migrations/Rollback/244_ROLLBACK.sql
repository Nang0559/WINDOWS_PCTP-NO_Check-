/*
 Rollback 244. Stop deploying the updated application before running this script.
 Restores the 243 shape: PK (SiteCode, PartNo), no LocationType, 243 apply procedure and view.
 Refuses to run while any part has more than one default-location row (active or history),
 because the 243 key cannot hold them. Resolve those rows first (decide which to keep).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57984, N'Rollback 244 chỉ chạy trong FVN_PCTP.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '244')
    RETURN;

IF EXISTS
(
    SELECT 1 FROM IFS.FVN_InventoryPartDefaultLocation
    GROUP BY SiteCode, PartNo
    HAVING COUNT_BIG(*) > 1
)
    THROW 57985, N'Có part có nhiều hơn một dòng default location; khóa (SiteCode, PartNo) của migration 243 không chứa được. Xử lý trước khi rollback.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_InventoryPartDefaultPutaway;
    IF OBJECT_ID(N'IFS.usp_ApplyInventoryPartDefaultLocationBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplyInventoryPartDefaultLocationBatch;

    IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation') AND name = N'IX_IFS_FVN_PartDefLoc_Type')
        DROP INDEX IX_IFS_FVN_PartDefLoc_Type ON IFS.FVN_InventoryPartDefaultLocation;

    ALTER TABLE IFS.FVN_InventoryPartDefaultLocation DROP CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation;
    ALTER TABLE IFS.FVN_InventoryPartDefaultLocation
        ADD CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation PRIMARY KEY (SiteCode, PartNo);

    IF COL_LENGTH(N'IFS.FVN_InventoryPartDefaultLocation', N'LocationType') IS NOT NULL
        ALTER TABLE IFS.FVN_InventoryPartDefaultLocation DROP COLUMN LocationType;

    EXEC(N'
    CREATE PROCEDURE IFS.usp_ApplyInventoryPartDefaultLocationBatch
        @SyncBatchId bigint
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        BEGIN TRY
            BEGIN TRANSACTION;

            DECLARE @Lock int;
            EXEC @Lock = sys.sp_getapplock
                @Resource = ''IFS_INVENTORY_PART_DEF_LOC_SYNC'',
                @LockMode = ''Exclusive'',
                @LockOwner = ''Transaction'',
                @LockTimeout = 0;
            IF @Lock < 0
                THROW 57966, ''Another Inventory Part Default Location synchronization is already applying.'', 1;

            IF NOT EXISTS
            (
                SELECT 1 FROM IFS.FVN_SyncBatch WITH (UPDLOCK, HOLDLOCK)
                WHERE SyncBatchId = @SyncBatchId AND Status IN (''STAGED'', ''APPLIED'')
            )
                THROW 57967, ''Sync batch must be STAGED (or already APPLIED) before default-location apply.'', 1;

            IF EXISTS
            (
                SELECT 1
                FROM IFS.FVN_SyncStageRow
                WHERE SyncBatchId = @SyncBatchId
                  AND EntityName = ''INVENTORY_PART_DEF_LOC''
                GROUP BY SiteCode, PartNo
                HAVING COUNT_BIG(*) > 1
            )
                THROW 57968, ''Duplicate (CONTRACT, PART_NO) found in INVENTORY_PART_DEF_LOC staging.'', 1;

            DECLARE @Src TABLE
            (
                SiteCode nvarchar(30) NOT NULL,
                PartNo nvarchar(100) NOT NULL,
                LocationNo nvarchar(100) NOT NULL,
                SourceRowKey nvarchar(250) NULL,
                SourceObjVersion nvarchar(56) NULL,
                SourceHash varbinary(32) NOT NULL,
                SourcePayloadJson nvarchar(max) NOT NULL,
                PRIMARY KEY(SiteCode, PartNo)
            );

            INSERT @Src
                (SiteCode, PartNo, LocationNo, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson)
            SELECT
                LTRIM(RTRIM(s.SiteCode)),
                LTRIM(RTRIM(s.PartNo)),
                LTRIM(RTRIM(JSON_VALUE(s.PayloadJson, ''$.LOCATION_NO''))),
                LEFT(s.SourceRowKey, 250),
                LEFT(s.SourceObjVersion, 56),
                s.SourceHash,
                s.PayloadJson
            FROM IFS.FVN_SyncStageRow AS s
            WHERE s.SyncBatchId = @SyncBatchId
              AND s.EntityName = ''INVENTORY_PART_DEF_LOC'';

            IF EXISTS
            (
                SELECT 1 FROM @Src
                WHERE SiteCode = N'''' OR PartNo = N'''' OR LocationNo = N''''
            )
                THROW 57969, ''INVENTORY_PART_DEF_LOC thiếu CONTRACT / PART_NO / LOCATION_NO trong payload.'', 1;

            MERGE IFS.FVN_InventoryPartDefaultLocation AS target
            USING @Src AS source
               ON target.SiteCode = source.SiteCode
              AND target.PartNo = source.PartNo
            WHEN MATCHED THEN UPDATE SET
                LocationNo = source.LocationNo,
                SourceRowKey = source.SourceRowKey,
                SourceObjVersion = source.SourceObjVersion,
                SourceHash = source.SourceHash,
                SourcePayloadJson = source.SourcePayloadJson,
                IsActive = 1,
                LastSeenBatchId = @SyncBatchId,
                SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, PartNo, LocationNo, SourceRowKey, SourceObjVersion, SourceHash,
                 SourcePayloadJson, IsActive, LastSeenBatchId, SyncedAtUtc)
            VALUES
                (source.SiteCode, source.PartNo, source.LocationNo, source.SourceRowKey,
                 source.SourceObjVersion, source.SourceHash, source.SourcePayloadJson,
                 1, @SyncBatchId, SYSUTCDATETIME());

            /*
              INVENTORY_PART_DEF_LOC is read as a complete Oracle entity for all CONTRACTs.
              Deactivate vanished part defaults for every site represented in this snapshot.
              Keep rows as history; never physically delete them.
            */
            UPDATE target
               SET IsActive = 0,
                   LastSeenBatchId = @SyncBatchId,
                   SyncedAtUtc = SYSUTCDATETIME()
            FROM IFS.FVN_InventoryPartDefaultLocation AS target
            WHERE target.IsActive = 1
              AND EXISTS (SELECT 1 FROM @Src AS scopeRow WHERE scopeRow.SiteCode = target.SiteCode)
              AND NOT EXISTS
              (
                  SELECT 1 FROM @Src AS source
                  WHERE source.SiteCode = target.SiteCode
                    AND source.PartNo = target.PartNo
              );

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END');

    IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway', N'V') IS NULL
        EXEC(N'CREATE VIEW MES.vw_FVN_InventoryPartDefaultPutaway AS SELECT 1 AS X;');

    EXEC(N'
    ALTER VIEW MES.vw_FVN_InventoryPartDefaultPutaway
    AS
    SELECT
        d.SiteCode,
        d.PartNo,
        d.LocationNo,
        l.WarehouseCode AS IfsWarehouseCode,
        w.WarehouseId,
        w.Name AS WarehouseName,
        w.AreaCode,
        CASE
            WHEN l.LocationNo IS NULL THEN ''LOCATION_NOT_SYNCED''
            WHEN l.IsActive = 0 THEN ''LOCATION_INACTIVE''
            WHEN w.WarehouseId IS NULL THEN ''WAREHOUSE_NOT_MAPPED''
            WHEN w.IsActive = 0 THEN ''WAREHOUSE_INACTIVE''
            WHEN w.AreaCode IS NULL THEN ''WAREHOUSE_AREA_UNASSIGNED''
            ELSE ''READY''
        END AS ResolutionStatus,
        CASE WHEN w.AreaCode = ''FG'' THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsFgArea,
        d.LastSeenBatchId,
        d.SyncedAtUtc
    FROM IFS.FVN_InventoryPartDefaultLocation AS d
    LEFT JOIN MES.FVN_IfsInventoryLocation AS l
      ON l.SiteCode = d.SiteCode
     AND l.LocationNo = d.LocationNo
    LEFT JOIN dbo.FVN_Warehouse AS w
      ON w.SiteCode = l.SiteCode
     AND w.IfsWarehouseCode = l.WarehouseCode
    WHERE d.IsActive = 1;');

    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '244';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
