/*
 Migration 243: IFS default putaway location per inventory part.

 Source:
   IFSAPP.INVENTORY_PART_DEF_LOC
   CONTRACT -> SiteCode
   PART_NO  -> PartNo
   LOCATION_NO -> LocationNo

 This is a separate IFS source snapshot. It does not rewrite IFS inventory locations,
 PCTP warehouse mappings, warehouse AreaCode, stock balances, or delivery flows.
 Apply after 084 (IFS location sync), 127 (warehouse AreaCode), and 173 (latest
 IFS staging entity allow-list including Production Line Part).
 SQL Server 2016 compatible; no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57960, N'Migration 243 chỉ chạy trong FVN_PCTP.', 1;

IF OBJECT_ID(N'IFS.FVN_SyncBatch', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SyncStageRow', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_IfsInventoryLocation', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_Warehouse', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_Site', N'U') IS NULL
    THROW 57961, N'Thiếu bảng IFS sync, IFS location, IFS site hoặc PCTP warehouse.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '084')
    THROW 57962, N'Cần chạy migration 084 trước migration 243.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '127')
    THROW 57963, N'Cần chạy migration 127 trước migration 243.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '173')
    THROW 57964, N'Cần chạy migration 173 trước migration 243.', 1;
IF COL_LENGTH(N'dbo.FVN_Warehouse', N'IfsWarehouseCode') IS NULL
   OR COL_LENGTH(N'dbo.FVN_Warehouse', N'AreaCode') IS NULL
    THROW 57965, N'dbo.FVN_Warehouse thiếu IfsWarehouseCode / AreaCode; kiểm tra migrations 085 và 127.', 1;

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '243')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'InventoryPartDefaultLocationRows') IS NULL
        ALTER TABLE IFS.FVN_SyncBatch ADD InventoryPartDefaultLocationRows int NOT NULL
            CONSTRAINT DF_IFS_FVN_SyncBatch_PartDefLocRows_243 DEFAULT(0);

    /* Preserve every entity already supported by migration 173. */
    IF EXISTS
    (
        SELECT 1 FROM sys.check_constraints
        WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow')
          AND name = N'CK_IFS_Stage_Entity'
    )
        ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;

    ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
    (
        EntityName IN
        (
            'PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
            'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION',
            'CUSTOMER','SALES_PART','SALES_PART_CROSS_REF','PRODUCTION_LINE_PART',
            'INVENTORY_PART_DEF_LOC'
        )
    );

    IF OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation', N'U') IS NULL
    BEGIN
        CREATE TABLE IFS.FVN_InventoryPartDefaultLocation
        (
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            LocationNo nvarchar(100) NOT NULL,
            SourceRowKey nvarchar(250) NULL,
            SourceObjVersion nvarchar(56) NULL,
            SourceHash varbinary(32) NOT NULL,
            SourcePayloadJson nvarchar(max) NOT NULL,
            IsActive bit NOT NULL CONSTRAINT DF_IFS_FVN_PartDefLoc_IsActive DEFAULT(1),
            LastSeenBatchId bigint NOT NULL,
            SyncedAtUtc datetime2(3) NOT NULL,
            CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation PRIMARY KEY(SiteCode, PartNo),
            CONSTRAINT FK_IFS_FVN_PartDefLoc_Batch FOREIGN KEY(LastSeenBatchId)
                REFERENCES IFS.FVN_SyncBatch(SyncBatchId),
            CONSTRAINT CK_IFS_FVN_PartDefLoc_Json CHECK(ISJSON(SourcePayloadJson) = 1)
        );

        CREATE INDEX IX_IFS_FVN_PartDefLoc_Location
            ON IFS.FVN_InventoryPartDefaultLocation(SiteCode, LocationNo, IsActive);
    END;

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

    /*
      Resolve only the mapping chain:
      IFS default location -> synchronized IFS location -> PCTP warehouse mapped to
      the IFS warehouse. AreaCode is returned exactly as configured (PART / WIP / FG).
      Do not infer a business meaning from warehouse names and do not rewrite AreaCode.
    */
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

    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('243', N'IFS inventory part default putaway location snapshot and PCTP resolver');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '243';

SELECT SiteCode, ResolutionStatus, AreaCode, COUNT_BIG(*) AS PartCount
FROM MES.vw_FVN_InventoryPartDefaultPutaway
GROUP BY SiteCode, ResolutionStatus, AreaCode
ORDER BY SiteCode, ResolutionStatus, AreaCode;

-- Audit the four VN2W finished-goods / service-part destinations. Diagnostic only.
SELECT
    l.SiteCode,
    l.LocationNo,
    l.WarehouseCode AS IfsWarehouseCode,
    w.WarehouseId,
    w.Name AS WarehouseName,
    w.AreaCode,
    CASE
        WHEN w.WarehouseId IS NULL THEN N'CHƯA MAP KHO PCTP'
        WHEN w.IsActive = 0 THEN N'KHO PCTP NGỪNG HOẠT ĐỘNG'
        WHEN w.AreaCode IS NULL THEN N'CHƯA GÁN AREA'
        ELSE N'ĐÃ MAP - KIỂM TRA NGHIỆP VỤ AREA'
    END AS AreaCheck
FROM MES.FVN_IfsInventoryLocation AS l
LEFT JOIN dbo.FVN_Warehouse AS w
  ON w.SiteCode = l.SiteCode
 AND w.IfsWarehouseCode = l.WarehouseCode
WHERE l.SiteCode = N'VN2W'
  AND l.LocationNo IN
      (N'40-FG-DOMESTIC', N'50-PART-DOMESTI', N'60-FG-EXPORT', N'70-PART-EXPORT')
ORDER BY l.LocationNo;
GO
