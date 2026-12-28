/*
 Migration 335B: make the stocktake ledger fence Slot-aware after migration 334.
 Root cause: migration 206 freezes by (SiteCode, LocationNo). Migration 334 adds physical
 SlotId to inventory balances and transactions, but leaves the 206 trigger at Location granularity.
 If multiple physical Slots share one MES LocationNo, freezing one warehouse/Slot blocks movements
 in every other Slot mapped to that LocationNo. This is unrelated to whether the stocktake form is open.
 Prerequisites: 206 and 334. SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER.
 Apply with the repository batch-aware migration runner; take a verified backup first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;

BEGIN TRY
 BEGIN TRANSACTION;

 IF DB_NAME()<>N'FVN_PCTP'
  THROW 59490,N'Migration 335B chỉ chạy trong FVN_PCTP.',1;

 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206')
    OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334')
  THROW 59491,N'Cần migration 206 và 334 trước migration 335B.',1;

 IF OBJECT_ID(N'MES.FVN_StocktakeFreeze',N'U') IS NULL
    OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
    OR COL_LENGTH(N'MES.FVN_InventoryTransaction',N'FromSlotId') IS NULL
    OR COL_LENGTH(N'MES.FVN_InventoryTransaction',N'ToSlotId') IS NULL
  THROW 59492,N'Thiếu cấu trúc Slot-level stocktake freeze / InventoryTransaction của migration 334.',1;

 IF OBJECT_ID(N'MES.vw_FVN_StocktakeFrozenSlot',N'V') IS NULL
  EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeFrozenSlot AS SELECT CAST(NULL AS bigint) AS StocktakeId, CAST(NULL AS nvarchar(30)) AS SiteCode, CAST(NULL AS nvarchar(100)) AS LocationNo, CAST(NULL AS int) AS SlotId WHERE 1=0;');

 EXEC(N'
 ALTER VIEW MES.vw_FVN_StocktakeFrozenSlot
 AS
 SELECT DISTINCT f.StocktakeId,f.SiteCode,sm.LocationNo,sm.SlotId
 FROM MES.FVN_StocktakeFreeze f
 JOIN dbo.FVN_SlotMesLocation sm
   ON sm.SiteCode=f.SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
 JOIN dbo.FVN_Slot s
   ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
 JOIN dbo.FVN_Rack r
   ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
 JOIN dbo.FVN_Warehouse w
   ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
 LEFT JOIN dbo.FVN_InventoryAreaSlot a
   ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
 WHERE f.UnfrozenAtUtc IS NULL
   AND w.AreaCode=f.AreaCode
   AND (f.AreaCode=''FG'' OR a.AreaCode=f.AreaCode)
   AND (f.WarehouseId IS NULL OR w.WarehouseId=f.WarehouseId);');

 IF OBJECT_ID(N'MES.TR_FVN_InventoryTransaction_StocktakeFreeze',N'TR') IS NOT NULL
  DROP TRIGGER MES.TR_FVN_InventoryTransaction_StocktakeFreeze;

 EXEC(N'
 CREATE TRIGGER MES.TR_FVN_InventoryTransaction_StocktakeFreeze
 ON MES.FVN_InventoryTransaction
 AFTER INSERT
 AS
 BEGIN
  SET NOCOUNT ON;

  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze WHERE UnfrozenAtUtc IS NULL)
   RETURN;

  /*
    A physical Slot is the lock boundary after migration 334.
    SlotId=0 / NULL is the legacy unallocated bucket: fail closed when its Location
    is covered by any frozen physical Slot. A different positive Slot at the same
    Location is not blocked by a freeze belonging to another warehouse.
  */
  IF EXISTS
  (
   SELECT 1
   FROM inserted i
   JOIN MES.vw_FVN_StocktakeFrozenSlot z
     ON z.SiteCode=i.SiteCode
    AND
    (
      (i.FromLocationNo=z.LocationNo AND (ISNULL(i.FromSlotId,0)=0 OR i.FromSlotId=z.SlotId))
      OR
      (i.ToLocationNo=z.LocationNo AND (ISNULL(i.ToSlotId,0)=0 OR i.ToSlotId=z.SlotId))
    )
   WHERE NOT
   (
     i.ReferenceType=''STOCKTAKE''
     AND EXISTS
     (
      SELECT 1
      FROM MES.FVN_StocktakeHeader h
      WHERE h.StocktakeId=z.StocktakeId
        AND h.StocktakeNo=i.ReferenceNo
        AND h.Status=''APPROVED''
     )
   )
  )
   THROW 58500,N''Kho đang đóng để kiểm kê tại Slot này: không ghi được giao dịch tồn cho đến khi mở kho (MES.usp_FVN_Stocktake_Unfreeze).'',1;
 END;');

 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='335B')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
  VALUES('335B',N'Slot-aware stocktake freeze fence');

 SELECT MigrationVersion,MigrationName
 FROM MES.FVN_SchemaMigration
 WHERE MigrationVersion='335B';

 SELECT f.StocktakeId,f.SiteCode,f.AreaCode,f.WarehouseId,f.FrozenAtUtc,f.FrozenBy,
        z.LocationNo,z.SlotId,w.Name AS WarehouseName,h.Status AS StocktakeStatus
 FROM MES.FVN_StocktakeFreeze f
 JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=f.StocktakeId
 LEFT JOIN MES.vw_FVN_StocktakeFrozenSlot z ON z.StocktakeId=f.StocktakeId
 LEFT JOIN dbo.FVN_Slot s ON s.SiteCode=z.SiteCode AND s.SlotId=z.SlotId
 LEFT JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
 LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
 WHERE f.UnfrozenAtUtc IS NULL
 ORDER BY f.StocktakeId,z.LocationNo,z.SlotId;

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
