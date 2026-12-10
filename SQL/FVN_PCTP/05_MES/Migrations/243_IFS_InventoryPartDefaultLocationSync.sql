/*
 Migration 243: synchronize IFSAPP.INVENTORY_PART_DEF_LOC into an immutable-source snapshot
 and resolve each part's default putaway location to the mapped PCTP warehouse / FG area.

 Source key: (CONTRACT, PART_NO); location: LOCATION_NO.
 This is NOT the INVENTORY_LOCATION master and does not replace warehouse-level slot mapping.
 It is a per-part production putaway hint. IFS remains read-only.
 Prerequisites: 084 (INVENTORY_LOCATION entity), 127 (Site / Area / Warehouse).
 SQL Server 2016 compatible; no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 57960,N'Migration 243 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'IFS.FVN_SyncBatch',N'U') IS NULL
 OR OBJECT_ID(N'IFS.FVN_SyncStageRow',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_IfsInventoryLocation',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_Warehouse',N'U') IS NULL
 THROW 57961,N'Thiếu bảng IFS sync / IFS location / PCTP warehouse. Cần migrations 084 và 127.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='084')
 THROW 57962,N'Cần chạy migration 084 trước migration 243.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127')
 THROW 57963,N'Cần chạy migration 127 trước migration 243.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='243') RETURN;

BEGIN TRY
 BEGIN TRANSACTION;

 IF COL_LENGTH(N'IFS.FVN_SyncBatch',N'InventoryPartDefaultLocationRows') IS NULL
  ALTER TABLE IFS.FVN_SyncBatch ADD InventoryPartDefaultLocationRows int NOT NULL
   CONSTRAINT DF_IFS_FVN_SyncBatch_PartDefLocRows DEFAULT(0);

 IF EXISTS(SELECT 1 FROM sys.check_constraints
           WHERE parent_object_id=OBJECT_ID(N'IFS.FVN_SyncStageRow') AND name=N'CK_IFS_Stage_Entity')
  ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;

 ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
 (EntityName IN ('PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
                 'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION',
                 'CUSTOMER','SALES_PART','SALES_PART_CROSS_REF','PRODUCTION_LINE_PART',
                 'INVENTORY_PART_DEF_LOC'));

 IF OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation',N'U') IS NULL
 BEGIN
  CREATE TABLE IFS.FVN_InventoryPartDefaultLocation
  (
   SiteCode nvarchar(30) NOT NULL,
   PartNo nvarchar(100) NOT NULL,
   LocationNo nvarchar(100) NOT NULL,
   SourceRowKey nvarchar(250) NULL,
   SourceObjVersion nvarchar(30) NULL,
   SourceHash varbinary(32) NOT NULL,
   SourcePayloadJson nvarchar(max) NOT NULL,
   IsActive bit NOT NULL CONSTRAINT DF_IFS_FVN_PartDefLoc_Active DEFAULT(1),
   LastSeenBatchId bigint NOT NULL,
   SyncedAtUtc datetime2(3) NOT NULL,
   CONSTRAINT PK_IFS_FVN_InventoryPartDefaultLocation PRIMARY KEY(SiteCode,PartNo),
   CONSTRAINT FK_IFS_FVN_PartDefLoc_Batch FOREIGN KEY(LastSeenBatchId)
    REFERENCES IFS.FVN_SyncBatch(SyncBatchId),
   CONSTRAINT CK_IFS_FVN_PartDefLoc_Json CHECK(ISJSON(SourcePayloadJson)=1)
  );
  CREATE INDEX IX_IFS_FVN_PartDefLoc_Location
   ON IFS.FVN_InventoryPartDefaultLocation(SiteCode,LocationNo,IsActive);
 END;

 IF OBJECT_ID(N'IFS.usp_ApplyInventoryPartDefaultLocationBatch',N'P') IS NOT NULL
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
   EXEC @Lock=sys.sp_getapplock @Resource=''IFS_INVENTORY_PART_DEF_LOC_SYNC'',
    @LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=0;
   IF @Lock<0 THROW 57964,N''Một tiến trình đồng bộ default location đang chạy.'',1;

   IF NOT EXISTS(SELECT 1 FROM IFS.FVN_SyncBatch WITH(UPDLOCK,HOLDLOCK)
                 WHERE SyncBatchId=@SyncBatchId AND Status IN(''STAGED'',''APPLIED''))
    THROW 57965,N''Batch phải ở trạng thái STAGED hoặc APPLIED.'',1;

   IF EXISTS(SELECT 1 FROM IFS.FVN_SyncStageRow
             WHERE SyncBatchId=@SyncBatchId AND EntityName=''INVENTORY_PART_DEF_LOC''
             GROUP BY SiteCode,PartNo HAVING COUNT(*)>1)
    THROW 57966,N''Trùng khóa (CONTRACT, PART_NO) trong staging INVENTORY_PART_DEF_LOC.'',1;

   DECLARE @Src TABLE
   (
    SiteCode nvarchar(30) NOT NULL,
    PartNo nvarchar(100) NOT NULL,
    LocationNo nvarchar(100) NOT NULL,
    SourceRowKey nvarchar(250) NULL,
    SourceObjVersion nvarchar(30) NULL,
    SourceHash varbinary(32) NOT NULL,
    SourcePayloadJson nvarchar(max) NOT NULL,
    PRIMARY KEY(SiteCode,PartNo)
   );

   INSERT @Src(SiteCode,PartNo,LocationNo,SourceRowKey,SourceObjVersion,SourceHash,SourcePayloadJson)
   SELECT LTRIM(RTRIM(s.SiteCode)),LTRIM(RTRIM(s.PartNo)),
          LTRIM(RTRIM(JSON_VALUE(s.PayloadJson,''$.LOCATION_NO''))),
          LEFT(s.SourceRowKey,250),LEFT(s.SourceObjVersion,30),s.SourceHash,s.PayloadJson
   FROM IFS.FVN_SyncStageRow s
   WHERE s.SyncBatchId=@SyncBatchId AND s.EntityName=''INVENTORY_PART_DEF_LOC'';

   IF EXISTS(SELECT 1 FROM @Src WHERE SiteCode=N'''' OR PartNo=N'''' OR LocationNo=N'''')
    THROW 57967,N''INVENTORY_PART_DEF_LOC thiếu CONTRACT / PART_NO / LOCATION_NO trong payload.'',1;

   MERGE IFS.FVN_InventoryPartDefaultLocation AS t
   USING @Src AS s ON t.SiteCode=s.SiteCode AND t.PartNo=s.PartNo
   WHEN MATCHED THEN UPDATE SET LocationNo=s.LocationNo,SourceRowKey=s.SourceRowKey,
    SourceObjVersion=s.SourceObjVersion,SourceHash=s.SourceHash,SourcePayloadJson=s.SourcePayloadJson,
    IsActive=1,LastSeenBatchId=@SyncBatchId,SyncedAtUtc=SYSUTCDATETIME()
   WHEN NOT MATCHED BY TARGET THEN INSERT
    (SiteCode,PartNo,LocationNo,SourceRowKey,SourceObjVersion,SourceHash,SourcePayloadJson,
     IsActive,LastSeenBatchId,SyncedAtUtc)
    VALUES(s.SiteCode,s.PartNo,s.LocationNo,s.SourceRowKey,s.SourceObjVersion,s.SourceHash,
     s.SourcePayloadJson,1,@SyncBatchId,SYSUTCDATETIME());

   /* A full source snapshot deactivates removed rows only for Sites present in this staged entity. */
   UPDATE t SET IsActive=0,LastSeenBatchId=@SyncBatchId,SyncedAtUtc=SYSUTCDATETIME()
   FROM IFS.FVN_InventoryPartDefaultLocation t
   WHERE t.IsActive=1
    AND EXISTS(SELECT 1 FROM @Src s WHERE s.SiteCode=t.SiteCode)
    AND NOT EXISTS(SELECT 1 FROM @Src s WHERE s.SiteCode=t.SiteCode AND s.PartNo=t.PartNo);

   COMMIT TRANSACTION;
  END TRY
  BEGIN CATCH
   IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
   THROW;
  END CATCH
 END');

 /* A default location is only a routing candidate until the IFS location and PCTP warehouse map are valid.
    Do not silently force AreaCode: expose the mismatch so administrators can correct the warehouse master. */
 IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway',N'V') IS NULL
  EXEC(N'CREATE VIEW MES.vw_FVN_InventoryPartDefaultPutaway AS SELECT 1 AS X;');
 EXEC(N'
 ALTER VIEW MES.vw_FVN_InventoryPartDefaultPutaway
 AS
 SELECT d.SiteCode,d.PartNo,d.LocationNo,
        l.WarehouseCode AS IfsWarehouseCode,
        w.WarehouseId,w.Name AS WarehouseName,w.AreaCode,
        CASE
         WHEN l.LocationNo IS NULL THEN ''LOCATION_NOT_SYNCED''
         WHEN l.IsActive=0 THEN ''LOCATION_INACTIVE''
         WHEN w.WarehouseId IS NULL THEN ''WAREHOUSE_NOT_MAPPED''
         WHEN ISNULL(w.AreaCode,'''')<>''FG'' THEN ''WAREHOUSE_AREA_NOT_FG''
         ELSE ''READY''
        END AS ResolutionStatus,
        d.LastSeenBatchId,d.SyncedAtUtc
 FROM IFS.FVN_InventoryPartDefaultLocation d
 LEFT JOIN MES.FVN_IfsInventoryLocation l
  ON l.SiteCode=d.SiteCode AND l.LocationNo=d.LocationNo
 LEFT JOIN dbo.FVN_Warehouse w
  ON w.SiteCode=l.SiteCode AND w.IfsWarehouseCode=l.WarehouseCode AND w.IsActive=1
 WHERE d.IsActive=1;');

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('243',N'IFS per-inventory-part default putaway location snapshot and FG warehouse resolver view');

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='243';
SELECT SiteCode,ResolutionStatus,COUNT_BIG(*) AS PartCount
FROM MES.vw_FVN_InventoryPartDefaultPutaway
GROUP BY SiteCode,ResolutionStatus
ORDER BY SiteCode,ResolutionStatus;

-- VN2W destination-location audit. This is diagnostic only; it does not change AreaCode.
SELECT l.SiteCode,l.LocationNo,l.WarehouseCode,w.WarehouseId,w.Name AS WarehouseName,w.AreaCode,
       CASE WHEN w.WarehouseId IS NULL THEN N'CHƯA MAP KHO PCTP'
            WHEN ISNULL(w.AreaCode,'')<>'FG' THEN N'CẦN KIỂM TRA AREA FG'
            ELSE N'OK' END AS AreaCheck
FROM MES.FVN_IfsInventoryLocation l
LEFT JOIN dbo.FVN_Warehouse w
  ON w.SiteCode=l.SiteCode AND w.IfsWarehouseCode=l.WarehouseCode AND w.IsActive=1
WHERE l.SiteCode=N'VN2W'
  AND l.LocationNo IN(N'40-FG-DOMESTIC',N'50-PART-DOMESTI',N'60-FG-EXPORT',N'70-PART-EXPORT')
ORDER BY l.LocationNo;
GO
