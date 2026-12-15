/*
 Migration 244: IFS default location type (PICKING / MANUFACTURING) per inventory part.

 Why:
   IFSAPP.INVENTORY_PART_DEF_LOC carries LOCATION_TYPE_DB. Migration 243 stored only LOCATION_NO,
   so a PICKING default (where the part is picked / put away) and a MANUFACTURING default
   (production-line location where the part is consumed) looked identical in
   MES.vw_FVN_InventoryPartDefaultPutaway.

 What:
   - IFS.FVN_InventoryPartDefaultLocation: add LocationType (from $.LOCATION_TYPE_DB, backfilled
     from SourcePayloadJson of the existing rows) and change the PK from (SiteCode, PartNo) to
     (SiteCode, PartNo, LocationType, LocationNo). One part may now keep several defaults.
   - IFS.usp_ApplyInventoryPartDefaultLocationBatch: merge / deactivate on the new key.
   - MES.vw_FVN_InventoryPartDefaultPutaway: expose LocationType, IsPickingDefault,
     IsManufacturingDefault. It deliberately does NOT decide which row is the finished-goods
     receipt destination: that is a business rule and the IFS data does not carry it (see README).

 Apply after 243, then deploy the updated IFS sync application (staging key now includes
 LOCATION_TYPE_DB + LOCATION_NO). SQL Server 2016 compatible; no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57980, N'Migration 244 chỉ chạy trong FVN_PCTP.', 1;

IF OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_IfsInventoryLocation', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Warehouse', N'U') IS NULL
    THROW 57981, N'Thiếu IFS.FVN_InventoryPartDefaultLocation / MES.FVN_IfsInventoryLocation / dbo.FVN_Warehouse.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '243')
    THROW 57982, N'Cần chạy migration 243 trước migration 244.', 1;

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '244')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. LocationType: add nullable, backfill from the original IFS payload, then enforce. */
    IF COL_LENGTH(N'IFS.FVN_InventoryPartDefaultLocation', N'LocationType') IS NULL
        ALTER TABLE IFS.FVN_InventoryPartDefaultLocation ADD LocationType nvarchar(30) NULL;

    EXEC(N'
        UPDATE d
           SET LocationType = UPPER(LTRIM(RTRIM(JSON_VALUE(d.SourcePayloadJson, ''$.LOCATION_TYPE_DB''))))
        FROM IFS.FVN_InventoryPartDefaultLocation AS d
        WHERE d.LocationType IS NULL;');

    EXEC(N'
        IF EXISTS
        (
            SELECT 1 FROM IFS.FVN_InventoryPartDefaultLocation
            WHERE LocationType IS NULL OR LocationType = N''''
        )
            THROW 57983, N''Có dòng IFS.FVN_InventoryPartDefaultLocation không có LOCATION_TYPE_DB trong SourcePayloadJson; không thể backfill LocationType.'', 1;');

    ALTER TABLE IFS.FVN_InventoryPartDefaultLocation ALTER COLUMN LocationType nvarchar(30) NOT NULL;

    /* 2. Primary key: (SiteCode, PartNo, LocationType, LocationNo). */
    IF EXISTS
    (
        SELECT 1 FROM sys.key_constraints
        WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation')
          AND name = N'PK_IFS_FVN_InventoryPartDefaultLocation'
    )
        ALTER TABLE IFS.FVN_InventoryPartDefaultLocation DROP CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation;

    ALTER TABLE IFS.FVN_InventoryPartDefaultLocation
        ADD CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation
            PRIMARY KEY (SiteCode, PartNo, LocationType, LocationNo);

    IF NOT EXISTS
    (
        SELECT 1 FROM sys.indexes
        WHERE object_id = OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation')
          AND name = N'IX_IFS_FVN_PartDefLoc_Type'
    )
        CREATE INDEX IX_IFS_FVN_PartDefLoc_Type
            ON IFS.FVN_InventoryPartDefaultLocation(SiteCode, LocationType, LocationNo, IsActive);

    /* 3. Apply procedure on the new key. */
    IF OBJECT_ID(N'IFS.usp_ApplyInventoryPartDefaultLocationBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplyInventoryPartDefaultLocationBatch;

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

            DECLARE @Raw TABLE
            (
                SiteCode nvarchar(30) NOT NULL,
                PartNo nvarchar(100) NOT NULL,
                LocationType nvarchar(30) NOT NULL,
                LocationNo nvarchar(100) NOT NULL,
                SourceRowKey nvarchar(250) NULL,
                SourceObjVersion nvarchar(56) NULL,
                SourceHash varbinary(32) NOT NULL,
                SourcePayloadJson nvarchar(max) NOT NULL
            );

            INSERT @Raw
                (SiteCode, PartNo, LocationType, LocationNo, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson)
            SELECT
                LTRIM(RTRIM(s.SiteCode)),
                LTRIM(RTRIM(s.PartNo)),
                UPPER(LTRIM(RTRIM(ISNULL(JSON_VALUE(s.PayloadJson, ''$.LOCATION_TYPE_DB''), N'''')))),
                LTRIM(RTRIM(ISNULL(JSON_VALUE(s.PayloadJson, ''$.LOCATION_NO''), N''''))),
                LEFT(s.SourceRowKey, 250),
                LEFT(s.SourceObjVersion, 56),
                s.SourceHash,
                s.PayloadJson
            FROM IFS.FVN_SyncStageRow AS s
            WHERE s.SyncBatchId = @SyncBatchId
              AND s.EntityName = ''INVENTORY_PART_DEF_LOC'';

            IF EXISTS
            (
                SELECT 1 FROM @Raw
                WHERE SiteCode = N'''' OR PartNo = N'''' OR LocationType = N'''' OR LocationNo = N''''
            )
                THROW 57969, ''INVENTORY_PART_DEF_LOC thiếu CONTRACT / PART_NO / LOCATION_TYPE_DB / LOCATION_NO trong payload.'', 1;

            IF EXISTS
            (
                SELECT 1 FROM @Raw
                GROUP BY SiteCode, PartNo, LocationType, LocationNo
                HAVING COUNT_BIG(*) > 1
            )
                THROW 57968, ''Duplicate (CONTRACT, PART_NO, LOCATION_TYPE_DB, LOCATION_NO) found in INVENTORY_PART_DEF_LOC staging.'', 1;

            DECLARE @Src TABLE
            (
                SiteCode nvarchar(30) NOT NULL,
                PartNo nvarchar(100) NOT NULL,
                LocationType nvarchar(30) NOT NULL,
                LocationNo nvarchar(100) NOT NULL,
                SourceRowKey nvarchar(250) NULL,
                SourceObjVersion nvarchar(56) NULL,
                SourceHash varbinary(32) NOT NULL,
                SourcePayloadJson nvarchar(max) NOT NULL,
                PRIMARY KEY(SiteCode, PartNo, LocationType, LocationNo)
            );

            INSERT @Src
            SELECT SiteCode, PartNo, LocationType, LocationNo, SourceRowKey, SourceObjVersion, SourceHash, SourcePayloadJson
            FROM @Raw;

            MERGE IFS.FVN_InventoryPartDefaultLocation AS target
            USING @Src AS source
               ON target.SiteCode = source.SiteCode
              AND target.PartNo = source.PartNo
              AND target.LocationType = source.LocationType
              AND target.LocationNo = source.LocationNo
            WHEN MATCHED THEN UPDATE SET
                SourceRowKey = source.SourceRowKey,
                SourceObjVersion = source.SourceObjVersion,
                SourceHash = source.SourceHash,
                SourcePayloadJson = source.SourcePayloadJson,
                IsActive = 1,
                LastSeenBatchId = @SyncBatchId,
                SyncedAtUtc = SYSUTCDATETIME()
            WHEN NOT MATCHED BY TARGET THEN INSERT
                (SiteCode, PartNo, LocationType, LocationNo, SourceRowKey, SourceObjVersion, SourceHash,
                 SourcePayloadJson, IsActive, LastSeenBatchId, SyncedAtUtc)
            VALUES
                (source.SiteCode, source.PartNo, source.LocationType, source.LocationNo, source.SourceRowKey,
                 source.SourceObjVersion, source.SourceHash, source.SourcePayloadJson,
                 1, @SyncBatchId, SYSUTCDATETIME());

            /*
              INVENTORY_PART_DEF_LOC is read as a complete Oracle entity for all CONTRACTs.
              Deactivate defaults that vanished (or moved to another location / type) for every
              site represented in this snapshot. Rows stay as history; never physically deleted.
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
                    AND source.LocationType = target.LocationType
                    AND source.LocationNo = target.LocationNo
              );

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END');

    /* 4. Resolver view: same chain as 243 plus the IFS location type. No FG-destination guess. */
    IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway', N'V') IS NULL
        EXEC(N'CREATE VIEW MES.vw_FVN_InventoryPartDefaultPutaway AS SELECT 1 AS X;');

    EXEC(N'
    ALTER VIEW MES.vw_FVN_InventoryPartDefaultPutaway
    AS
    SELECT
        d.SiteCode,
        d.PartNo,
        d.LocationType,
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
        CASE WHEN d.LocationType = ''PICKING'' THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsPickingDefault,
        CASE WHEN d.LocationType = ''MANUFACTURING'' THEN CAST(1 AS bit) ELSE CAST(0 AS bit) END AS IsManufacturingDefault,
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

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('244', N'IFS default location: LocationType column, PK (Site, Part, LocationType, LocationNo), resolver exposes type');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '244';

-- Diagnostic only: default locations per type / location / area.
SELECT SiteCode, LocationType, LocationNo, AreaCode, ResolutionStatus, COUNT_BIG(*) AS PartCount
FROM MES.vw_FVN_InventoryPartDefaultPutaway
GROUP BY SiteCode, LocationType, LocationNo, AreaCode, ResolutionStatus
ORDER BY SiteCode, LocationType, LocationNo;
GO
