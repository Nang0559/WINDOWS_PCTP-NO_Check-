/*
 Migration 334: make Rack-Slot a real MES inventory dimension and allow FG Pallet receipt to select
 the A0 / Rack-Slot inside the already assigned destination warehouse.
 Prerequisites: 025, 034, 186, 204, 249, 264, 270, 310, 332 and 333.
 Existing balance rows are retained at SlotId=0 (unallocated); they are NOT guessed into physical Slots.
 Location totals remain SUMs across SlotId; Slot balances are independently keyed and never duplicated.
 SQL Server 2016 RTM / compatibility 130. Apply on a restored copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
BEGIN TRY
BEGIN TRANSACTION;
IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF DB_NAME()<>N'FVN_PCTP' THROW 59400,N'Migration 334 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='333')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='186')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='034')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='249')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
 THROW 59401,N'Cần có migration 025, 249, 270 và 333 trước migration 334.',1;
IF OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_PostInventoryMovement',N'P') IS NULL
 OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
 OR OBJECT_ID(N'dbo.usp_FVN_Slot_SaveLots',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaim',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptComplete',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_StocktakeHeader',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_StocktakeLine',N'U') IS NULL
 THROW 59402,N'Thiếu đối tượng nền MES Ledger / Slot projection / Pallet receiving / Stocktake.',1;
/* Re-runnable repair: prior runs may have recorded 334 before every batch completed. */
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt WHERE ReceiptStatus='PENDING')
 THROW 59428,N'Có Receipt Pallet đang PENDING; cần đối soát/hoàn tất trước khi mở rộng SlotId.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE Status IN('DRAFT','COUNTING','SUBMITTED','APPROVED','REJECTED'))
 THROW 59461,N'Có đợt kiểm kê đang mở; hoàn tất/huỷ trước khi nâng cấp Slot ledger.',1;
IF EXISTS
(
 SELECT 1
 FROM dbo.FVN_Warehouse w
 WHERE w.IsActive=1 AND w.AreaCode='FG'
   AND w.Name NOT IN(N'KHO_AO_NHAP_LOAT',N'KHO_AO_PART',N'KHO_AO_WIP')
   AND (SELECT COUNT(*)
        FROM dbo.FVN_Rack r
        JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.RackId=r.RackId AND s.IsActive=1 AND s.SlotNumber=1
        JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
        JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
        WHERE r.SiteCode=w.SiteCode AND r.WarehouseId=w.WarehouseId AND r.RackName=N'A0' AND r.IsActive=1)<>1
)
 THROW 59444,N'Mỗi kho FG thực tế phải có đúng một Rack A0 / Slot 1 đang hoạt động và map Location FG; chạy MES.usp_FVN_Warehouse_EnsureA0Rack rồi kiểm tra lại.',1;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 1. Extend canonical balance and movement records. SlotId=0 is the explicit legacy/unallocated bucket. */
IF COL_LENGTH(N'MES.FVN_InventoryBalance',N'SlotId') IS NULL
BEGIN
 ALTER TABLE MES.FVN_InventoryBalance
 ADD SlotId int NOT NULL CONSTRAINT DF_FVN_InventoryBalance_SlotId DEFAULT(0) WITH VALUES;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* The legacy Reservation FK targets the old 5-column location-level key.
   After adding SlotId, those 5 columns are no longer unique, so this FK is obsolete.
   Reservation currently has no rows; keep its table and CHECK constraints intact. */
IF EXISTS
(
 SELECT 1
 FROM sys.foreign_keys
 WHERE parent_object_id=OBJECT_ID(N'MES.FVN_MaterialReservation')
   AND referenced_object_id=OBJECT_ID(N'MES.FVN_InventoryBalance')
   AND name=N'FK_MES_Reservation_Balance'
)
BEGIN
 ALTER TABLE MES.FVN_MaterialReservation
 DROP CONSTRAINT FK_MES_Reservation_Balance;
END;

/* Fail safely if another inbound FK still blocks replacing the legacy PK. */
IF EXISTS
(
 SELECT 1
 FROM sys.foreign_keys
 WHERE referenced_object_id=OBJECT_ID(N'MES.FVN_InventoryBalance')
)
 THROW 59436,N'Còn Foreign Key khác tham chiếu MES.FVN_InventoryBalance; cần xử lý quan hệ đó trước khi đổi khóa sang SlotId.',1;

IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_InventoryBalance') AND name=N'PK_MES_InventoryBalance')
BEGIN
 ALTER TABLE MES.FVN_InventoryBalance DROP CONSTRAINT PK_MES_InventoryBalance;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Compile SlotId-dependent DDL only after the column exists in the table metadata. */
IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_InventoryBalance') AND name=N'PK_FVN_InventoryBalance_Slot')
 EXEC sys.sp_executesql N'ALTER TABLE MES.FVN_InventoryBalance ADD CONSTRAINT PK_FVN_InventoryBalance_Slot
  PRIMARY KEY CLUSTERED(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId);';

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_InventoryBalance') AND name=N'CK_FVN_InventoryBalance_SlotId')
 EXEC sys.sp_executesql N'ALTER TABLE MES.FVN_InventoryBalance WITH CHECK ADD CONSTRAINT CK_FVN_InventoryBalance_SlotId CHECK(SlotId>=0);';

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF COL_LENGTH(N'MES.FVN_InventoryTransaction',N'FromSlotId') IS NULL
 ALTER TABLE MES.FVN_InventoryTransaction ADD FromSlotId int NULL;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF COL_LENGTH(N'MES.FVN_InventoryTransaction',N'ToSlotId') IS NULL
 ALTER TABLE MES.FVN_InventoryTransaction ADD ToSlotId int NULL;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_InventoryBalance') AND name=N'IX_FVN_InventoryBalance_SlotScan')
 EXEC sys.sp_executesql N'CREATE NONCLUSTERED INDEX IX_FVN_InventoryBalance_SlotScan
 ON MES.FVN_InventoryBalance(SiteCode,SlotId,PartNo,StockState,MaterialLotId)
 INCLUDE(LocationNo,OnHandQty,ReservedQty);';

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_InventoryTransaction') AND name=N'IX_FVN_InventoryTransaction_SlotHistory')
 EXEC(N'CREATE NONCLUSTERED INDEX IX_FVN_InventoryTransaction_SlotHistory ON MES.FVN_InventoryTransaction(SiteCode,FromSlotId,ToSlotId,TransactionAtUtc) INCLUDE(PartNo,MaterialLotId,MovementType,Quantity);');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 2. Canonical posting: the Location balance is now partitioned by SlotId (0 = old/unallocated). */
DECLARE @PostDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_PostInventoryMovement',N'P'));
IF @PostDef IS NULL THROW 59403,N'Không đọc được định nghĩa MES.usp_PostInventoryMovement.',1;
IF CHARINDEX(N'@FromSlotId int=NULL',@PostDef)=0
BEGIN
 IF CHARINDEX(N'@ReferenceNo nvarchar(100)=NULL, @ReferenceLineNo int=NULL',@PostDef)=0
  THROW 59404,N'Không tìm thấy danh sách tham số chuẩn của MES.usp_PostInventoryMovement.',1;
 SET @PostDef=REPLACE(@PostDef,N'@ReferenceNo nvarchar(100)=NULL, @ReferenceLineNo int=NULL',
   N'@ReferenceNo nvarchar(100)=NULL, @ReferenceLineNo int=NULL, @FromSlotId int=NULL, @ToSlotId int=NULL');

 IF CHARINDEX(N'OR MovementType<>@MovementType OR Quantity<>@Quantity',@PostDef)=0
  THROW 59405,N'Không tìm thấy kiểm tra idempotency của MES posting.',1;
 SET @PostDef=REPLACE(@PostDef,N'OR MovementType<>@MovementType OR Quantity<>@Quantity',
   N'OR MovementType<>@MovementType OR Quantity<>@Quantity OR ISNULL(FromSlotId,0)<>ISNULL(@FromSlotId,0) OR ISNULL(ToSlotId,0)<>ISNULL(@ToSlotId,0)');

 IF CHARINDEX(N'AND LocationNo=@FromLocationNo AND StockState=@FromStockState',@PostDef)=0
  THROW 59406,N'Không tìm thấy điều kiện trừ tồn nguồn.',1;
 SET @PostDef=REPLACE(@PostDef,N'AND LocationNo=@FromLocationNo AND StockState=@FromStockState',
   N'AND LocationNo=@FromLocationNo AND StockState=@FromStockState AND SlotId=ISNULL(@FromSlotId,0)');

 IF CHARINDEX(N'AND LocationNo=@ToLocationNo AND StockState=@ToStockState',@PostDef)=0
  THROW 59407,N'Không tìm thấy điều kiện cộng tồn đích.',1;
 SET @PostDef=REPLACE(@PostDef,N'AND LocationNo=@ToLocationNo AND StockState=@ToStockState',
   N'AND LocationNo=@ToLocationNo AND StockState=@ToStockState AND SlotId=ISNULL(@ToSlotId,0)');

 IF CHARINDEX(N'INSERT MES.InventoryBalance(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,OnHandQty,ReservedQty)',@PostDef)=0
  THROW 59408,N'Không tìm thấy INSERT balance của MES posting.',1;
 SET @PostDef=REPLACE(@PostDef,
   N'INSERT MES.InventoryBalance(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,OnHandQty,ReservedQty)',
   N'INSERT MES.InventoryBalance(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,OnHandQty,ReservedQty)');
 SET @PostDef=REPLACE(@PostDef,
   N'VALUES(@SiteCode,@PartNo,@MaterialLotId,@ToLocationNo,@ToStockState,@Quantity,0)',
   N'VALUES(@SiteCode,@PartNo,@MaterialLotId,@ToLocationNo,@ToStockState,ISNULL(@ToSlotId,0),@Quantity,0)');

 IF CHARINDEX(N'FromStockState,ToStockState,ReferenceType,ReferenceNo,ReferenceLineNo,IdempotencyKey',@PostDef)=0
  THROW 59409,N'Không tìm thấy INSERT transaction của MES posting.',1;
 SET @PostDef=REPLACE(@PostDef,
   N'FromStockState,ToStockState,ReferenceType,ReferenceNo,ReferenceLineNo,IdempotencyKey',
   N'FromStockState,ToStockState,FromSlotId,ToSlotId,ReferenceType,ReferenceNo,ReferenceLineNo,IdempotencyKey');
 SET @PostDef=REPLACE(@PostDef,
   N'CASE WHEN @ToLocationNo IS NULL THEN NULL ELSE @ToStockState END,',
   N'CASE WHEN @ToLocationNo IS NULL THEN NULL ELSE @ToStockState END, @FromSlotId, @ToSlotId,');
 
 IF CHARINDEX(N'CREATE PROCEDURE',@PostDef)=0
  THROW 59410,N'Không thể chuyển MES posting sang ALTER PROCEDURE.',1;
 SET @PostDef=STUFF(@PostDef,CHARINDEX(N'CREATE PROCEDURE',@PostDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @PostDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 3. Slot-aware PCTP adapter passes the physical Slot ids into the canonical ledger. */
DECLARE @AdapterDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P'));
IF @AdapterDef IS NULL THROW 59411,N'Không đọc được dbo.usp_FVN_PCTP_PostStockMovement.',1;
IF CHARINDEX(N'@FromSlotId=@FromSlotId,@ToSlotId=@ToSlotId',@AdapterDef)=0
BEGIN
 IF CHARINDEX(N'@ReferenceLineNo=@ReferenceLineNo;',@AdapterDef)=0
  THROW 59412,N'Không tìm thấy điểm gọi MES posting trong adapter PCTP.',1;
 SET @AdapterDef=REPLACE(@AdapterDef,N'@ReferenceLineNo=@ReferenceLineNo;',
   N'@ReferenceLineNo=@ReferenceLineNo, @FromSlotId=@FromSlotId, @ToSlotId=@ToSlotId;');
 SET @AdapterDef=REPLACE(@AdapterDef,
   N'THROW 52514, ''Source Slot has no active primary MES location mapping.'', 1;',
   N'THROW 52514, ''Source Slot has no active primary MES location mapping.'', 1; IF @FromSlotId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot s JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId WHERE s.SiteCode=@SiteCode AND s.SlotId=@FromSlotId AND s.IsActive=1 AND r.IsActive=1 AND w.IsActive=1 AND sm.IsPrimary=1 AND sm.IsActive=1 AND sm.LocationNo=@FromLocationNo) THROW 52516, ''Source Slot or its warehouse is inactive.'', 1;');
 SET @AdapterDef=REPLACE(@AdapterDef,
   N'THROW 52515, ''Destination Slot has no active primary MES location mapping.'', 1;',
   N'THROW 52515, ''Destination Slot has no active primary MES location mapping.'', 1; IF @ToSlotId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot s JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId WHERE s.SiteCode=@SiteCode AND s.SlotId=@ToSlotId AND s.IsActive=1 AND r.IsActive=1 AND w.IsActive=1 AND sm.IsPrimary=1 AND sm.IsActive=1 AND sm.LocationNo=@ToLocationNo) THROW 52517, ''Destination Slot or its warehouse is inactive.'', 1;');
 IF CHARINDEX(N'52516',@AdapterDef)=0 OR CHARINDEX(N'52517',@AdapterDef)=0
  THROW 59429,N'Không thể gắn kiểm tra trạng thái Slot/Rack/Kho vào adapter.',1;
 SET @AdapterDef=STUFF(@AdapterDef,CHARINDEX(N'CREATE PROCEDURE',@AdapterDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @AdapterDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 4. SlotLot is a projection of one physical Slot, no longer the whole IFS Location. */
DECLARE @SaveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Slot_SaveLots',N'P'));
IF @SaveDef IS NULL THROW 59413,N'Không đọc được dbo.usp_FVN_Slot_SaveLots.',1;
IF CHARINDEX(N'AND b.SlotId=@SlotId',@SaveDef)=0
BEGIN
 IF CHARINDEX(N'WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo',@SaveDef)=0
  THROW 59414,N'Không tìm thấy phép đối chiếu Location trong usp_FVN_Slot_SaveLots.',1;
 SET @SaveDef=REPLACE(@SaveDef,N'WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo',
   N'WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo AND b.SlotId=@SlotId');
 SET @SaveDef=STUFF(@SaveDef,CHARINDEX(N'CREATE PROCEDURE',@SaveDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @SaveDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 5. Slot inventory view must join the matching SlotId, not every Slot sharing the Location. */
DECLARE @SlotViewDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.vFVN_PCTP_SlotInventory',N'V'));
IF @SlotViewDef IS NULL THROW 59415,N'Không đọc được dbo.vFVN_PCTP_SlotInventory.',1;
IF CHARINDEX(N'b.SlotId=s.SlotId',@SlotViewDef)=0
BEGIN
 IF CHARINDEX(N'ON b.SiteCode=lm.SiteCode AND b.LocationNo=lm.LocationNo',@SlotViewDef)=0
  THROW 59416,N'Không tìm thấy join balance trong dbo.vFVN_PCTP_SlotInventory.',1;
 SET @SlotViewDef=REPLACE(@SlotViewDef,N'ON b.SiteCode=lm.SiteCode AND b.LocationNo=lm.LocationNo',
   N'ON b.SiteCode=lm.SiteCode AND b.LocationNo=lm.LocationNo AND b.SlotId=s.SlotId');
 SET @SlotViewDef=STUFF(@SlotViewDef,CHARINDEX(N'CREATE VIEW',@SlotViewDef),LEN(N'CREATE VIEW'),N'ALTER VIEW');
 EXEC sys.sp_executesql @SlotViewDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Expose the actual FG warehouse name alongside its permission-scoped IFS Location. */
DECLARE @CartonsDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'P'));
IF @CartonsDef IS NULL THROW 59437,N'Không đọc được PalletCartonsForReceipt.',1;
IF CHARINDEX(N'destWh.Name AS WarehouseName',@CartonsDef)=0
BEGIN
 IF CHARINDEX(N'sm.LocationNo AS [Kho nhận],',@CartonsDef)=0
  THROW 59438,N'Không tìm thấy cột Location nhận trong truy vấn HU.',1;
 SET @CartonsDef=REPLACE(@CartonsDef,N'sm.LocationNo AS [Kho nhận],',
   N'sm.LocationNo AS [Kho nhận],destWh.Name AS WarehouseName,');
END;
IF CHARINDEX(N'JOIN dbo.FVN_Slot destSlot',@CartonsDef)=0
BEGIN
 IF CHARINDEX(N'LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId',@CartonsDef)=0
  THROW 59439,N'Không tìm thấy điểm chèn join kho FG trong truy vấn HU.',1;
 SET @CartonsDef=REPLACE(@CartonsDef,
   N'LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId',
   N'LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
    JOIN dbo.FVN_Slot destSlot ON destSlot.SiteCode=v.SiteCode AND destSlot.SlotId=v.DestinationSlotId AND destSlot.IsActive=1
    JOIN dbo.FVN_Rack destRack ON destRack.SiteCode=destSlot.SiteCode AND destRack.RackId=destSlot.RackId AND destRack.IsActive=1
    JOIN dbo.FVN_Warehouse destWh ON destWh.SiteCode=destRack.SiteCode AND destWh.WarehouseId=destRack.WarehouseId
      AND destWh.IsActive=1 AND destWh.AreaCode=''FG''
      AND destWh.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'')');
END;
IF CHARINDEX(N'destWh.Name AS WarehouseName',@CartonsDef)=0 OR CHARINDEX(N'JOIN dbo.FVN_Slot destSlot',@CartonsDef)=0
 THROW 59440,N'Không thể bổ sung thông tin kho FG vào danh sách HU.',1;
IF CHARINDEX(N'CREATE PROCEDURE',@CartonsDef)>0
 SET @CartonsDef=STUFF(@CartonsDef,CHARINDEX(N'CREATE PROCEDURE',@CartonsDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
EXEC sys.sp_executesql @CartonsDef;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Keep the legacy Location read model aggregated; expose a separate Slot-granular read model. */
EXEC(N'ALTER VIEW MES.vw_FVN_InventoryLocationBalance
AS
SELECT b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,b.LocationNo,b.StockState,
       SUM(b.OnHandQty) AS OnHandQty,SUM(b.ReservedQty) AS ReservedQty,
       SUM(b.OnHandQty-b.ReservedQty) AS AvailableQty,
       ml.LotType,ml.LotStatus,ml.ManufacturedDate,ml.ExpiryDate,
       ml.CreatedAtUtc AS LotCreatedAtUtc
FROM MES.FVN_InventoryBalance b
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
GROUP BY b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,b.LocationNo,b.StockState,
         ml.LotType,ml.LotStatus,ml.ManufacturedDate,ml.ExpiryDate,ml.CreatedAtUtc;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF OBJECT_ID(N'MES.vw_FVN_InventorySlotBalance',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_InventorySlotBalance;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
EXEC(N'CREATE VIEW MES.vw_FVN_InventorySlotBalance
AS
SELECT b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,b.LocationNo,b.SlotId,b.StockState,
       b.OnHandQty,b.ReservedQty,b.OnHandQty-b.ReservedQty AS AvailableQty,
       ml.LotType,ml.LotStatus,ml.ManufacturedDate,ml.ExpiryDate,
       ml.CreatedAtUtc AS LotCreatedAtUtc
FROM MES.FVN_InventoryBalance b
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;

/* 7. Per-pallet receiving slot choices: only active FG Slots in the warehouse already assigned at handover. */
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceivingSlots',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ReceivingSlots AS BEGIN SET NOCOUNT ON; END;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
EXEC(N'ALTER PROCEDURE MES.usp_FVN_ProductionOutput_ReceivingSlots
 @SiteCode nvarchar(30),
 @PalletQr nvarchar(120)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''''))));
 SET @PalletQr=NULLIF(LTRIM(RTRIM(@PalletQr)),N'''');
 IF @SiteCode=N'''' OR @PalletQr IS NULL THROW 59417,N''SiteCode và QR Pallet là bắt buộc.'',1;

 DECLARE @WarehouseId int,@WarehouseCount int;
 SELECT @WarehouseId=MIN(dw.WarehouseId),@WarehouseCount=COUNT(DISTINCT dw.WarehouseId)
 FROM MES.FVN_ProductionOutputPallet p
 JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
 JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
 JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId AND d.Status=''RECORDED''
 JOIN dbo.FVN_Slot ds ON ds.SiteCode=v.SiteCode AND ds.SlotId=v.DestinationSlotId AND ds.IsActive=1
 JOIN dbo.FVN_Rack dr ON dr.SiteCode=ds.SiteCode AND dr.RackId=ds.RackId AND dr.IsActive=1
 JOIN dbo.FVN_Warehouse dw ON dw.SiteCode=dr.SiteCode AND dw.WarehouseId=dr.WarehouseId AND dw.IsActive=1 AND dw.AreaCode=''FG'' AND dw.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'')
 WHERE v.SiteCode=@SiteCode AND p.QrPayload=@PalletQr
   AND v.PackageStatus IN(''READY_TO_PRINT'',''PRINTED'') AND v.HandedOverAtUtc IS NOT NULL;
 IF ISNULL(@WarehouseCount,0)<>1 OR @WarehouseId IS NULL
  THROW 59418,N''Pallet phải được bàn giao duy nhất tới một kho FG hợp lệ.'',1;
 IF NOT EXISTS
 (
  SELECT 1 FROM dbo.FVN_Slot a0
  JOIN dbo.FVN_Rack ar ON ar.SiteCode=a0.SiteCode AND ar.RackId=a0.RackId AND ar.IsActive=1 AND ar.RackName=N''A0''
  JOIN dbo.FVN_SlotMesLocation am ON am.SiteCode=a0.SiteCode AND am.SlotId=a0.SlotId AND am.IsPrimary=1 AND am.IsActive=1
  JOIN dbo.FVN_InventoryAreaSlot aa ON aa.SiteCode=a0.SiteCode AND aa.SlotId=a0.SlotId AND aa.IsActive=1 AND aa.AreaCode=''FG''
  JOIN MES.FVN_IfsInventoryLocation al ON al.SiteCode=am.SiteCode AND al.LocationNo=am.LocationNo AND al.IsActive=1
  WHERE a0.SiteCode=@SiteCode AND a0.IsActive=1 AND a0.SlotNumber=1
    AND ar.WarehouseId=@WarehouseId
 )
  THROW 59441,N''Kho FG đích chưa có A0 riêng đang hoạt động và được map Location.'',1;

 SELECT s.SlotId,
        r.RackName+N'' / Slot ''+CONVERT(nvarchar(12),s.SlotNumber) AS SlotDisplay,
        CAST(CASE WHEN r.RackName=N''A0'' AND s.SlotNumber=1 THEN 1 ELSE 0 END AS bit) AS IsA0,
        sm.LocationNo AS [Kho nhận],
        w.Name AS WarehouseName
 FROM dbo.FVN_Slot s
 JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1 AND w.AreaCode=''FG'' AND w.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'')
 JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1 AND a.AreaCode=''FG''
 JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
 JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
 WHERE s.SiteCode=@SiteCode AND s.IsActive=1 AND w.WarehouseId=@WarehouseId
 ORDER BY CASE WHEN r.RackName=N''A0'' AND s.SlotNumber=1 THEN 0 ELSE 1 END,r.RackName,s.SlotNumber;
END;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Harden the shared projection move: never credit a destination Slot when the source projection is short. */
DECLARE @ProjectionMoveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'P'));
IF @ProjectionMoveDef IS NULL THROW 59445,N'Không đọc được MoveSlotProjection.',1;
IF CHARINDEX(N'IF @Taken<>@Qty',@ProjectionMoveDef)=0
BEGIN
 IF CHARINDEX(N'SELECT @Taken=ISNULL(SUM(Take),0) FROM @Src;',@ProjectionMoveDef)=0
  THROW 59446,N'Không tìm thấy điểm kiểm tra lượng Slot nguồn.',1;
 SET @ProjectionMoveDef=REPLACE(@ProjectionMoveDef,N'SELECT @Taken=ISNULL(SUM(Take),0) FROM @Src;',
   N'SELECT @Taken=ISNULL(SUM(Take),0) FROM @Src; IF @Taken<>@Qty THROW 59447,N''Slot nguồn không đủ số lượng chiếu để chuyển; dừng nhận Pallet.'',1;');
 /* OBJECT_DEFINITION returns CREATE PROCEDURE even for an existing procedure.
    Convert it to ALTER before execution; CREATE would fail with Msg 2714 on reruns. */
 IF CHARINDEX(N'CREATE PROCEDURE',@ProjectionMoveDef)>0
  SET @ProjectionMoveDef=STUFF(@ProjectionMoveDef,CHARINDEX(N'CREATE PROCEDURE',@ProjectionMoveDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@ProjectionMoveDef)=0
  THROW 59448,N'Không nhận diện được header của usp_FVN_CustomerOrderPart_MoveSlotProjection.',1;
 EXEC sys.sp_executesql @ProjectionMoveDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 8. Persist the chosen Slot on each carton receipt; it must remain inside the handover warehouse. */
IF COL_LENGTH(N'MES.FVN_ProductionOutputReceipt',N'DestinationSlotId') IS NULL
 ALTER TABLE MES.FVN_ProductionOutputReceipt ADD DestinationSlotId int NULL;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @ClaimDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaim',N'P'));
IF @ClaimDef IS NULL THROW 59419,N'Không đọc được ReceiptClaim.',1;
IF CHARINDEX(N'@TargetSlotId int',@ClaimDef)=0
BEGIN
 SET @ClaimDef=REPLACE(@ClaimDef,N'@IdempotencyKey nvarchar(180)',N'@IdempotencyKey nvarchar(180), @TargetSlotId int');
 SET @ClaimDef=REPLACE(@ClaimDef,N'@IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''');',
   N'@IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N''''); IF @TargetSlotId IS NULL OR @TargetSlotId<=0 THROW 59420,N''Phải chọn Slot FG nhận Pallet.'',1;');
 SET @ClaimDef=REPLACE(@ClaimDef,N'@SourceSlotId int,@TargetSlotId int,@LineQty',N'@SourceSlotId int,@AssignedTargetSlotId int,@LineQty');
 SET @ClaimDef=REPLACE(@ClaimDef,N'@SourceSlotId=d.SourceSlotId,@TargetSlotId=v.DestinationSlotId',N'@SourceSlotId=d.SourceSlotId,@AssignedTargetSlotId=v.DestinationSlotId');
 SET @ClaimDef=REPLACE(@ClaimDef,N'IF @LotNo IS NULL OR @SourceSlotId IS NULL OR @TargetSlotId IS NULL',
   N'IF @LotNo IS NULL OR @SourceSlotId IS NULL OR @AssignedTargetSlotId IS NULL OR @TargetSlotId IS NULL');
 DECLARE @ClaimSelect nvarchar(200)=N'v.VoucherNo,v.PartNo,v.CustomerNo,v.DestinationSlotId,';
 DECLARE @ClaimSelectPos int=CHARINDEX(@ClaimSelect,@ClaimDef);
 IF @ClaimSelectPos=0 THROW 59443,N'Không tìm thấy SELECT ReceiptClaim đã POSTED.',1;
 SET @ClaimDef=STUFF(@ClaimDef,@ClaimSelectPos,LEN(@ClaimSelect),
   @ClaimSelect+N'@TargetSlotId AS TargetSlotId,');
 SET @ClaimDef=REPLACE(@ClaimDef,N'WHERE r.ReceiptId=@ExistingReceiptId AND r.Qty=@ReceiveQty',
   N'WHERE r.ReceiptId=@ExistingReceiptId AND r.Qty=@ReceiveQty AND COALESCE(r.DestinationSlotId,v.DestinationSlotId)=@TargetSlotId');
 SET @ClaimDef=REPLACE(@ClaimDef,N'DistributionLineId,CartonId,Qty,IdempotencyKey',N'DistributionLineId,CartonId,DestinationSlotId,Qty,IdempotencyKey');
 SET @ClaimDef=REPLACE(@ClaimDef,N'VALUES(@LineId,@CartonId,@ReceiveQty',N'VALUES(@LineId,@CartonId,@TargetSlotId,@ReceiveQty');

 IF CHARINDEX(N'@AssignedTargetSlotId',@ClaimDef)=0
  THROW 59421,N'Không thể tách Slot bàn giao và Slot nhận trong ReceiptClaim.',1;
 IF CHARINDEX(N'@TargetSlotId AS TargetSlotId',@ClaimDef)=0
  THROW 59422,N'Không tìm thấy TargetSlotId trong kết quả ReceiptClaim.',1;
 IF CHARINDEX(N'@TargetSlotId int',@ClaimDef)=0
  THROW 59423,N'Không thêm được tham số TargetSlotId cho ReceiptClaim.',1;

 /* Selected Slot must be active and in the exact FG warehouse assigned at handover. */
 SET @ClaimDef=REPLACE(@ClaimDef,
   N'THROW 58414,N''Slot đích không còn là Slot FG hợp lệ.'',1;',
   N'THROW 58414,N''Slot đích không còn là Slot FG hợp lệ.'',1; IF NOT EXISTS(SELECT 1 FROM dbo.FVN_Slot chosen JOIN dbo.FVN_Rack chosenRack ON chosenRack.SiteCode=chosen.SiteCode AND chosenRack.RackId=chosen.RackId AND chosenRack.IsActive=1 JOIN dbo.FVN_Warehouse chosenWh ON chosenWh.SiteCode=chosenRack.SiteCode AND chosenWh.WarehouseId=chosenRack.WarehouseId JOIN dbo.FVN_Slot assigned ON assigned.SiteCode=@SiteCode AND assigned.SlotId=@AssignedTargetSlotId JOIN dbo.FVN_Rack assignedRack ON assignedRack.SiteCode=assigned.SiteCode AND assignedRack.RackId=assigned.RackId JOIN dbo.FVN_Warehouse assignedWh ON assignedWh.SiteCode=assignedRack.SiteCode AND assignedWh.WarehouseId=assignedRack.WarehouseId JOIN dbo.FVN_InventoryAreaSlot area ON area.SiteCode=chosen.SiteCode AND area.SlotId=chosen.SlotId AND area.IsActive=1 AND area.AreaCode=''FG'' JOIN dbo.FVN_SlotMesLocation map ON map.SiteCode=chosen.SiteCode AND map.SlotId=chosen.SlotId AND map.IsPrimary=1 AND map.IsActive=1 JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=map.SiteCode AND loc.LocationNo=map.LocationNo AND loc.IsActive=1 WHERE chosen.SiteCode=@SiteCode AND chosen.SlotId=@TargetSlotId AND chosen.IsActive=1 AND chosenWh.IsActive=1 AND chosenWh.AreaCode=''FG'' AND chosenWh.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'') AND assignedWh.IsActive=1 AND assignedWh.AreaCode=''FG'' AND assignedWh.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'') AND chosenWh.WarehouseId=assignedWh.WarehouseId) THROW 59424,N''Slot nhận phải đang hoạt động và thuộc đúng kho FG đã được bàn giao.'',1;');
 IF CHARINDEX(N'59424',@ClaimDef)=0 THROW 59425,N'Không gắn được kiểm tra kho đích cho ReceiptClaim.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@ClaimDef)=0 THROW 59470,N'Không nhận diện được header của định nghĩa @ClaimDef.',1;
 SET @ClaimDef=STUFF(@ClaimDef,CHARINDEX(N'CREATE PROCEDURE',@ClaimDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @ClaimDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @CompleteDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptComplete',N'P'));
IF @CompleteDef IS NULL THROW 59426,N'Không đọc được ReceiptComplete.',1;
/* ReceiptComplete already loads DestinationSlotId from the Receipt row into
   @ReceiptTargetSlotId, then resolves @TargetSlotId from that saved value.
   Do not inject a second Receipt alias: validate the actual MOVE Slot pair. */
IF CHARINDEX(N't.FromSlotId=@SourceSlotId',@CompleteDef)=0
   OR CHARINDEX(N't.ToSlotId=@TargetSlotId',@CompleteDef)=0
BEGIN
 SET @CompleteDef=REPLACE(@CompleteDef,
   N'AND t.FromLocationNo=@FromLocationNo AND t.ToLocationNo=@ToLocationNo',
   N'AND t.FromLocationNo=@FromLocationNo AND t.ToLocationNo=@ToLocationNo
              AND t.FromSlotId=@SourceSlotId AND t.ToSlotId=@TargetSlotId');
 IF CHARINDEX(N't.FromSlotId=@SourceSlotId',@CompleteDef)=0
    OR CHARINDEX(N't.ToSlotId=@TargetSlotId',@CompleteDef)=0
  THROW 59427,N'Không gắn được kiểm tra Slot nguồn/đích vào ReceiptComplete; không bỏ qua kiểm tra an toàn.',1;

 /* OBJECT_DEFINITION returns CREATE PROCEDURE for an existing procedure.
    Convert its header to ALTER before executing the updated definition. */
 IF CHARINDEX(N'CREATE PROCEDURE',@CompleteDef)>0
   SET @CompleteDef=STUFF(@CompleteDef,CHARINDEX(N'CREATE PROCEDURE',@CompleteDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@CompleteDef)=0
   THROW 59428,N'Không nhận diện được header của ReceiptComplete.',1;

 EXEC sys.sp_executesql @CompleteDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 9. Schema evidence: unallocated balances remain visible and must be assigned by a controlled stocktake. */
IF OBJECT_ID(N'MES.vw_FVN_InventoryUnallocatedSlotBalance',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_InventoryUnallocatedSlotBalance;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
EXEC(N'CREATE VIEW MES.vw_FVN_InventoryUnallocatedSlotBalance
AS
SELECT b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,b.LocationNo,b.StockState,
       b.OnHandQty,b.ReservedQty,b.OnHandQty-b.ReservedQty AS AvailableQty
FROM MES.FVN_InventoryBalance b
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
WHERE b.SlotId=0 AND b.OnHandQty<>0;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 9. Update every operational balance read to use the physical Slot dimension. */
/* GenerateComponentDemandV2 is only a wrapper since 181; stock is read by the base generator
   and by fn_FVN_ComponentDemandNet. Both sum by Location, so only exclude the unallocated SlotId=0 bucket. */
DECLARE @DemandDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand',N'P'));
IF @DemandDef IS NULL THROW 59449,N'Không đọc được GenerateComponentDemand.',1;
IF CHARINDEX(N'AND b.SlotId>0',@DemandDef)=0
BEGIN
 DECLARE @DemandAnchor nvarchar(200)=N'AND b.StockState = CASE WHEN r.SourceAreaCode = ''WIP'' THEN ''WIP'' ELSE ''AVAILABLE'' END';
 IF CHARINDEX(@DemandAnchor,@DemandDef)=0
  THROW 59450,N'Không tìm thấy điều kiện tồn kho trong GenerateComponentDemand.',1;
 SET @DemandDef=REPLACE(@DemandDef,@DemandAnchor,@DemandAnchor+N' AND b.SlotId>0');
 IF CHARINDEX(N'CREATE PROCEDURE',@DemandDef)=0 THROW 59466,N'Không nhận diện được header của định nghĩa @DemandDef.',1;
 SET @DemandDef=STUFF(@DemandDef,CHARINDEX(N'CREATE PROCEDURE',@DemandDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @DemandDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @NetDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.fn_FVN_ComponentDemandNet',N'IF'));
IF @NetDef IS NULL THROW 59467,N'Không đọc được fn_FVN_ComponentDemandNet.',1;
IF CHARINDEX(N'b.SlotId > 0',@NetDef)=0
BEGIN
 IF CHARINDEX(N'b.StockState = ''WIP'')',@NetDef)=0 OR CHARINDEX(N'b.StockState = ''AVAILABLE'')',@NetDef)=0
  THROW 59468,N'Không tìm thấy điều kiện tồn kho trong fn_FVN_ComponentDemandNet.',1;
 SET @NetDef=REPLACE(@NetDef,N'b.StockState = ''WIP'')',N'b.StockState = ''WIP'' AND b.SlotId > 0)');
 SET @NetDef=REPLACE(@NetDef,N'b.StockState = ''AVAILABLE'')',N'b.StockState = ''AVAILABLE'' AND b.SlotId > 0)');
 IF CHARINDEX(N'CREATE FUNCTION',@NetDef)=0 THROW 59469,N'Không nhận diện được header của định nghĩa @NetDef.',1;
 SET @NetDef=STUFF(@NetDef,CHARINDEX(N'CREATE FUNCTION',@NetDef),LEN(N'CREATE FUNCTION'),N'ALTER FUNCTION');
 EXEC sys.sp_executesql @NetDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @ConsumeDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume',N'P'));
IF @ConsumeDef IS NULL THROW 59451,N'Không đọc được ProductionMaterial_Consume.',1;
IF CHARINDEX(N'b.SlotId=@FromSlotId',@ConsumeDef)=0
BEGIN
 IF CHARINDEX(N'AND b.StockState=@StockState AND b.OnHandQty-b.ReservedQty',@ConsumeDef)=0
  THROW 59452,N'Không tìm thấy kiểm tra tồn theo Slot của ProductionMaterial_Consume.',1;
 SET @ConsumeDef=REPLACE(@ConsumeDef,N'AND b.StockState=@StockState AND b.OnHandQty-b.ReservedQty',
  N'AND b.StockState=@StockState AND b.SlotId=@FromSlotId AND b.OnHandQty-b.ReservedQty');
 IF CHARINDEX(N'CREATE PROCEDURE',@ConsumeDef)=0 THROW 59471,N'Không nhận diện được header của định nghĩa @ConsumeDef.',1;
 SET @ConsumeDef=STUFF(@ConsumeDef,CHARINDEX(N'CREATE PROCEDURE',@ConsumeDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @ConsumeDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Handling Unit PART/WIP issue and opening-balance reads. */
DECLARE @ResolveHuDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit',N'P'));
IF @ResolveHuDef IS NULL THROW 59453,N'Không đọc được ComponentIssue_ResolveHandlingUnit.',1;
IF CHARINDEX(N'ib.SlotId=sm.SlotId',@ResolveHuDef)=0
BEGIN
 SET @ResolveHuDef=REPLACE(@ResolveHuDef,
  N'JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=la.SiteCode AND sm.LocationNo=ib.LocationNo',
  N'JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=la.SiteCode AND sm.LocationNo=ib.LocationNo AND sm.SlotId=ib.SlotId');
 IF CHARINDEX(N'sm.SlotId=ib.SlotId',@ResolveHuDef)=0 THROW 59473,N'Không vá được điều kiện SlotId vào @ResolveHuDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@ResolveHuDef)=0 THROW 59472,N'Không nhận diện được header của định nghĩa @ResolveHuDef.',1;
 SET @ResolveHuDef=STUFF(@ResolveHuDef,CHARINDEX(N'CREATE PROCEDURE',@ResolveHuDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @ResolveHuDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @HuBalanceDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_GetMaterialBalance',N'P'));
IF @HuBalanceDef IS NULL THROW 59454,N'Không đọc được HandlingUnit_GetMaterialBalance.',1;
IF CHARINDEX(N'ib.SlotId>0',@HuBalanceDef)=0
BEGIN
 SET @HuBalanceDef=REPLACE(@HuBalanceDef,N'AND ib.OnHandQty>ib.ReservedQty',
  N'AND ib.OnHandQty>ib.ReservedQty AND ib.SlotId>0');
 IF CHARINDEX(N'ib.SlotId>0',@HuBalanceDef)=0 THROW 59475,N'Không vá được điều kiện SlotId vào @HuBalanceDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@HuBalanceDef)=0 THROW 59474,N'Không nhận diện được header của định nghĩa @HuBalanceDef.',1;
 SET @HuBalanceDef=STUFF(@HuBalanceDef,CHARINDEX(N'CREATE PROCEDURE',@HuBalanceDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @HuBalanceDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @HuIssueDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P'));
IF @HuIssueDef IS NULL THROW 59455,N'Không đọc được ComponentIssue_PostHandlingUnit_SingleLot.',1;
IF CHARINDEX(N'b.SlotId>0',@HuIssueDef)=0
BEGIN
 SET @HuIssueDef=REPLACE(@HuIssueDef,N'AND b.OnHandQty>b.ReservedQty',
  N'AND b.OnHandQty>b.ReservedQty AND b.SlotId>0');
 IF CHARINDEX(N'b.SlotId>0',@HuIssueDef)=0 THROW 59482,N'Không vá được điều kiện SlotId vào @HuIssueDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@HuIssueDef)=0 THROW 59465,N'Không nhận diện được header của định nghĩa @HuIssueDef.',1;
 SET @HuIssueDef=STUFF(@HuIssueDef,CHARINDEX(N'CREATE PROCEDURE',@HuIssueDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @HuIssueDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @HuConsumeDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',N'P'));
IF @HuConsumeDef IS NULL THROW 59456,N'Không đọc được ProductionMaterial_ConsumeHandlingUnit.',1;
IF CHARINDEX(N'b.SlotId>0',@HuConsumeDef)=0
BEGIN
 SET @HuConsumeDef=REPLACE(@HuConsumeDef,N'AND b.OnHandQty>b.ReservedQty',
  N'AND b.OnHandQty>b.ReservedQty AND b.SlotId>0');
 IF CHARINDEX(N'b.SlotId>0',@HuConsumeDef)=0 THROW 59477,N'Không vá được điều kiện SlotId vào @HuConsumeDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@HuConsumeDef)=0 THROW 59476,N'Không nhận diện được header của định nghĩa @HuConsumeDef.',1;
 SET @HuConsumeDef=STUFF(@HuConsumeDef,CHARINDEX(N'CREATE PROCEDURE',@HuConsumeDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @HuConsumeDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @HuOpeningDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_WipOpeningBalance',N'P'));
IF @HuOpeningDef IS NULL THROW 59457,N'Không đọc được HandlingUnit_WipOpeningBalance.',1;
IF CHARINDEX(N'b.SlotId=@WipSlotId',@HuOpeningDef)=0
BEGIN
 SET @HuOpeningDef=REPLACE(@HuOpeningDef,N'AND b.StockState=''WIP'';',
  N'AND b.StockState=''WIP'' AND b.SlotId=@WipSlotId;');
 IF CHARINDEX(N'b.SlotId=@WipSlotId',@HuOpeningDef)=0 THROW 59479,N'Không vá được điều kiện SlotId vào @HuOpeningDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@HuOpeningDef)=0 THROW 59478,N'Không nhận diện được header của định nghĩa @HuOpeningDef.',1;
 SET @HuOpeningDef=STUFF(@HuOpeningDef,CHARINDEX(N'CREATE PROCEDURE',@HuOpeningDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @HuOpeningDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Customer-order FIFO and reconciliation must not count unallocated balances or other Slots in the same Location. */
DECLARE @RequestIssueDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P'));
IF @RequestIssueDef IS NULL THROW 59458,N'Không đọc được CustomerOrderPartRequest_Issue.',1;
IF CHARINDEX(N'b.SlotId>0',@RequestIssueDef)=0
BEGIN
 SET @RequestIssueDef=REPLACE(@RequestIssueDef,N'AND b.OnHandQty>b.ReservedQty',
  N'AND b.OnHandQty>b.ReservedQty AND b.SlotId>0');
 IF CHARINDEX(N'b.SlotId>0',@RequestIssueDef)=0 THROW 59481,N'Không vá được điều kiện SlotId vào @RequestIssueDef.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@RequestIssueDef)=0 THROW 59480,N'Không nhận diện được header của định nghĩa @RequestIssueDef.',1;
 SET @RequestIssueDef=STUFF(@RequestIssueDef,CHARINDEX(N'CREATE PROCEDURE',@RequestIssueDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @RequestIssueDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @RequestReconDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V'));
IF @RequestReconDef IS NULL THROW 59459,N'Không đọc được CustomerOrderPartRequestReconciliation.',1;
IF CHARINDEX(N'b.SlotId=q.DestinationSlotId',@RequestReconDef)=0
BEGIN
 IF CHARINDEX(N'AND sm.SlotId=q.DestinationSlotId AND sm.IsPrimary=1',@RequestReconDef)=0
  THROW 59460,N'Không tìm thấy Slot đích trong view đối chiếu yêu cầu xuất FG.',1;
 SET @RequestReconDef=REPLACE(@RequestReconDef,N'AND sm.SlotId=q.DestinationSlotId AND sm.IsPrimary=1',
  N'AND sm.SlotId=q.DestinationSlotId AND b.SlotId=q.DestinationSlotId AND sm.IsPrimary=1');
 SET @RequestReconDef=STUFF(@RequestReconDef,CHARINDEX(N'CREATE VIEW',@RequestReconDef),LEN(N'CREATE VIEW'),N'ALTER VIEW');
 EXEC sys.sp_executesql @RequestReconDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* Stocktake snapshots and uniqueness are now per physical Slot. */
IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_StocktakeLine') AND name=N'UQ_FVN_StocktakeLine_Identity')
 ALTER TABLE MES.FVN_StocktakeLine DROP CONSTRAINT UQ_FVN_StocktakeLine_Identity;
ALTER TABLE MES.FVN_StocktakeLine ADD CONSTRAINT UQ_FVN_StocktakeLine_Identity
 UNIQUE(StocktakeId,LocationNo,PostingSlotId,PartNo,MaterialLotId,StockState);

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
DECLARE @StocktakeDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Create',N'P'));
IF @StocktakeDef IS NULL THROW 59462,N'Không đọc được Stocktake_Create.',1;
IF CHARINDEX(N'ls.SlotId=b.SlotId',@StocktakeDef)=0
BEGIN
 SET @StocktakeDef=REPLACE(@StocktakeDef,N';WITH LocationSlot AS',
  N'IF EXISTS(SELECT 1 FROM MES.FVN_InventoryBalance b JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo AND sm.IsPrimary=1 AND sm.IsActive=1 JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1 JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1 JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1 WHERE b.SiteCode=@SiteCode AND b.SlotId=0 AND w.AreaCode=@AreaCode AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)) THROW 59463,N''Còn tồn chưa phân bổ Slot trong kho kiểm kê; phải kiểm kê vật lý và phân bổ trước.'',1; ;WITH LocationSlot AS');
 SET @StocktakeDef=REPLACE(@StocktakeDef,N'SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,',
  N'SELECT @StocktakeId,b.SiteCode,b.LocationNo,b.SlotId,');
 SET @StocktakeDef=REPLACE(@StocktakeDef,N'JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1',
  N'JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.SlotId=b.SlotId');
 IF CHARINDEX(N'ls.SlotId=b.SlotId',@StocktakeDef)=0 OR CHARINDEX(N'b.SlotId,',@StocktakeDef)=0
  THROW 59464,N'Không thể chuyển snapshot kiểm kê sang PostingSlotId thực.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@StocktakeDef)=0 THROW 59483,N'Không nhận diện được header của định nghĩa @StocktakeDef.',1;
 SET @StocktakeDef=STUFF(@StocktakeDef,CHARINDEX(N'CREATE PROCEDURE',@StocktakeDef),LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
 EXEC sys.sp_executesql @StocktakeDef;
END;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
/* 10. Controlled opening-balance allocation after a physical Slot count.
   This moves quantity from the legacy/unassigned SlotId=0 bucket to one verified physical Slot
   without changing the IFS Location total. It is intentionally not an automatic backfill.
   It does not rewrite dbo.FVN_SlotLot: the operator must reconcile that projection from the same
   approved physical count (using the existing Slot_SaveLots workflow) before reopening operations. */
IF OBJECT_ID(N'MES.usp_FVN_InventorySlot_AllocateUnassigned',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_InventorySlot_AllocateUnassigned AS BEGIN SET NOCOUNT ON; END;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
EXEC(N'ALTER PROCEDURE MES.usp_FVN_InventorySlot_AllocateUnassigned
 @SiteCode nvarchar(30),
 @PartNo nvarchar(100),
 @MaterialLotId bigint,
 @LocationNo nvarchar(100),
 @StockState varchar(16),
 @SlotId int,
 @Quantity decimal(19,6),
 @IdempotencyKey nvarchar(180),
 @ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@PartNo)),N'''') IS NULL
    OR @MaterialLotId<=0 OR NULLIF(LTRIM(RTRIM(@LocationNo)),N'''') IS NULL
    OR @SlotId<=0 OR @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL
    OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
    OR @StockState NOT IN(''AVAILABLE'',''QUARANTINE'',''WIP'',''FG'',''BLOCKED'')
  THROW 59430,N''Thiếu thông tin hoặc trạng thái tồn không hợp lệ khi phân bổ Slot.'',1;

 DECLARE @ExistingTxn bigint,@UomCode nvarchar(30);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @ExistingTxn=InventoryTransactionId
  FROM MES.FVN_InventoryTransaction WITH(UPDLOCK,HOLDLOCK)
  WHERE IdempotencyKey=@IdempotencyKey;
  IF @ExistingTxn IS NOT NULL
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction
     WHERE InventoryTransactionId=@ExistingTxn AND SiteCode=@SiteCode AND PartNo=@PartNo
       AND MaterialLotId=@MaterialLotId AND MovementType=''MOVE'' AND Quantity=@Quantity
       AND FromLocationNo=@LocationNo AND ToLocationNo=@LocationNo
       AND FromSlotId=0 AND ToSlotId=@SlotId
       AND FromStockState=@StockState AND ToStockState=@StockState
       AND ReferenceType=''SLOT_ALLOCATE'')
    THROW 59431,N''IdempotencyKey đã được dùng cho một lần phân bổ Slot khác.'',1;
   COMMIT TRANSACTION;
   SELECT @ExistingTxn AS InventoryTransactionId;
   RETURN;
  END;

  IF NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot
      WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId)
    THROW 59432,N''MaterialLotId không thuộc Site/PartNo.'',1;
  IF NOT EXISTS
  (
   SELECT 1 FROM dbo.FVN_Slot s
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   JOIN dbo.FVN_InventoryAreaSlot area ON area.SiteCode=s.SiteCode AND area.SlotId=s.SlotId AND area.IsActive=1 AND area.AreaCode=w.AreaCode
   JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId
      AND sm.IsPrimary=1 AND sm.IsActive=1 AND sm.LocationNo=@LocationNo
   WHERE s.SiteCode=@SiteCode AND s.SlotId=@SlotId AND s.IsActive=1
     AND w.Name NOT IN(N''KHO_AO_NHAP_LOAT'',N''KHO_AO_PART'',N''KHO_AO_WIP'')
  )
    THROW 59433,N''Slot không hoạt động hoặc không thuộc Location đã chọn.'',1;

  SELECT @UomCode=UnitMeas FROM IFS.FVN_InventoryPart
  WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
  IF @UomCode IS NULL THROW 59434,N''Không tìm thấy UOM của PartNo trong IFS.'',1;

  UPDATE MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
     SET OnHandQty=OnHandQty-@Quantity,UpdatedAtUtc=SYSUTCDATETIME()
   WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId
     AND LocationNo=@LocationNo AND StockState=@StockState AND SlotId=0
     AND OnHandQty-ReservedQty>=@Quantity;
  IF @@ROWCOUNT<>1 THROW 59435,N''Tồn chưa phân bổ không đủ số lượng khả dụng để chuyển vào Slot.'',1;

  UPDATE MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
     SET OnHandQty=OnHandQty+@Quantity,UpdatedAtUtc=SYSUTCDATETIME()
   WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId
     AND LocationNo=@LocationNo AND StockState=@StockState AND SlotId=@SlotId;
  IF @@ROWCOUNT=0
   INSERT MES.FVN_InventoryBalance(SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,OnHandQty,ReservedQty)
   VALUES(@SiteCode,@PartNo,@MaterialLotId,@LocationNo,@StockState,@SlotId,@Quantity,0);

  INSERT MES.FVN_InventoryTransaction
   (SiteCode,PartNo,MaterialLotId,MovementType,Quantity,UomCode,FromLocationNo,ToLocationNo,
    FromStockState,ToStockState,FromSlotId,ToSlotId,ReferenceType,ReferenceNo,IdempotencyKey,
    TransactionAtUtc,ActorCode)
  VALUES
   (@SiteCode,@PartNo,@MaterialLotId,''MOVE'',@Quantity,@UomCode,@LocationNo,@LocationNo,
    @StockState,@StockState,0,@SlotId,''SLOT_ALLOCATE'',@IdempotencyKey,@IdempotencyKey,
    SYSUTCDATETIME(),@ActorCode);
  SET @ExistingTxn=SCOPE_IDENTITY();
  COMMIT TRANSACTION;
  SELECT @ExistingTxn AS InventoryTransactionId;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('334',N'Slot-level MES inventory ledger and per-warehouse A0/Rack-Slot Pallet receiving');

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334';
SELECT SiteCode,PartNo,LotNo,LocationNo,StockState,OnHandQty,ReservedQty
FROM MES.vw_FVN_InventoryUnallocatedSlotBalance
ORDER BY SiteCode,LocationNo,PartNo,LotNo;

IF @@TRANCOUNT=0 THROW 59499,N'Migration 334 đã dừng ở batch trước; không tiếp tục chạy các batch còn lại.',1;
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;

