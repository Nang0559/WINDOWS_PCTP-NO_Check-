/*
 Migration 270: (A) CORQ stock now reaches dbo.FVN_SlotLot, (B) in-transit goods stay at the 20-PART source until FG
 confirms receipt, (C) delivery planning is restricted to FG slots again.

 Why (read from code, not executed on SQL Server):
 (A) dbo.usp_FVN_Delivery_ConfirmStockPlan (239/242) allocates from dbo.FVN_SlotLot. Migrations 264/266/268/269 post only
     the MES ledger and never touch FVN_SlotLot, so goods received in FG were invisible to delivery and 20-PART kept showing
     LOTs that had already left. Per migration 019/096 FVN_SlotLot is a projection that dbo.usp_FVN_Slot_SaveLots compares
     with SUM(OnHandQty) of the whole Location in ALL stock states.
 (B) 268 posted PART(AVAILABLE) -> FG(BLOCKED). That makes every later usp_FVN_Slot_SaveLots on the FG Location (delivery
     ConfirmStock step 5 calls it) fail with 51917 while any goods are in transit, because the FG ledger holds the BLOCKED
     quantity but FVN_SlotLot has no row for it (FVN_SlotLot has no stock-state column). New posting:
       issue   : PART(AVAILABLE) -> PART(BLOCKED)           same Location, projection unchanged
       receive : PART(BLOCKED)   -> FG(AVAILABLE)           projection: PART slot -qty, FG slot +qty
       return  : PART(BLOCKED)   -> PART(AVAILABLE)         projection unchanged
     The IFS MOVE outbox is untouched (still created at issue time, physical move).
 (C) Migration 132 limited ConfirmStockPlan to FG slots; migration 239 re-created the whole procedure and lost that join.
     It is restored in both places that read FVN_SlotLot (allocation and LOT-level FIFO).

 What this migration does
   1. MES.usp_FVN_CustomerOrderPart_MoveSlotProjection (new): moves qty of one LOT between two slot projections and saves both
      through usp_FVN_Slot_SaveLots. It returns NO result set (it is called inside procedures whose first result set is read by the app).
   2. Patches the LIVE definitions (text replace, each fragment must occur exactly once, otherwise the migration stops):
        MES.usp_FVN_CustomerOrderPartRequest_Issue, MES.usp_FVN_CustomerOrderPartIssue_Receive,
        MES.usp_FVN_CustomerOrderPartIssue_Return, dbo.usp_FVN_Delivery_ConfirmStockPlan.
   3. Re-homes goods that are in transit under the OLD posting (BLOCKED at the FG Location) back to PART(BLOCKED).
      Lines that were already received are NOT touched; the closing SELECT prints the EXEC statements to project them (review, then run).
 Not changed: dbo.usp_FVN_Delivery_TakeLot (works on QR rows, not FVN_SlotLot), legacy HVN path BulkStockAdjustService.TruKhoAoTheoLot.
 Quantities must be whole numbers (FVN_SlotLot.Quantity is int).
 Requires 242, 269. SQL Server 2016 RTM. No CREATE OR ALTER. Run on a copy first. Rollback: restore the backup
 (the patched procedure texts are not reversible by script).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63000,N'Migration 270 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 63001,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='242')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269')
 THROW 63002,N'Cần áp dụng migration 242 và 269 trước migration 270.',1;
IF OBJECT_ID(N'dbo.usp_FVN_Slot_SaveLots',N'P') IS NULL OR TYPE_ID(N'dbo.FVN_SlotLotTableType') IS NULL
 OR OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P') IS NULL
 OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Return',N'P') IS NULL
 THROW 63003,N'Thiếu procedure / kiểu dữ liệu nền (SaveLots, ConfirmStockPlan, PostStockMovement hoặc procedure CORQ).',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270')
 THROW 63004,N'Migration 270 đã áp dụng.',1;
GO
/* 1. Projection helper. */
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPart_MoveSlotProjection AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPart_MoveSlotProjection
 @SiteCode nvarchar(30),
 @PartNo nvarchar(100),
 @MaterialLotId bigint,
 @FromSlotId int,
 @ToSlotId int,
 @Quantity decimal(19,6)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@PartNo)),N'') IS NULL OR @MaterialLotId<=0
  THROW 63010,N'Site, PartNo và MaterialLotId là bắt buộc.',1;
 IF @FromSlotId<=0 OR @ToSlotId<=0 OR @FromSlotId=@ToSlotId
  THROW 63011,N'Slot nguồn và slot đích phải hợp lệ và khác nhau.',1;
 IF @Quantity<=0 OR @Quantity<>FLOOR(@Quantity) OR @Quantity>2147483647
  THROW 63012,N'Số lượng chiếu slot phải là số nguyên dương (FVN_SlotLot.Quantity là int).',1;

 DECLARE @Own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
 BEGIN TRY
  IF @Own=1 BEGIN TRANSACTION;

  DECLARE @LotNo nvarchar(400),@Qty int=CONVERT(int,@Quantity),@Taken int;
  SELECT @LotNo=LotNo FROM MES.FVN_MaterialLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@MaterialLotId;
  IF @LotNo IS NULL THROW 63013,N'MaterialLotId không thuộc (Site, PartNo).',1;

  DECLARE @Src TABLE(SlotLotId int NOT NULL PRIMARY KEY,TemCode nvarchar(400) NULL,QrData nvarchar(max) NULL,ImportDate datetime NULL,
                     NgaySX nvarchar(40) NULL,SoPhieuTong nvarchar(100) NULL,MaPhieu nvarchar(200) NULL,Take int NOT NULL);
  ;WITH s AS
  (
   SELECT SlotLotId,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu,
          SUM(Quantity) OVER(ORDER BY ISNULL(ImportDate,'19000101'),SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum
   FROM dbo.FVN_SlotLot WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND SlotId=@FromSlotId AND ItemCode=@PartNo AND LotNo=@LotNo AND Quantity>0
  )
  INSERT @Src(SlotLotId,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu,Take)
  SELECT SlotLotId,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu,
         CASE WHEN Cum-Quantity>=@Qty THEN 0 WHEN Cum>=@Qty THEN @Qty-(Cum-Quantity) ELSE Quantity END
  FROM s;
  DELETE FROM @Src WHERE Take<=0;
  SELECT @Taken=ISNULL(SUM(Take),0) FROM @Src;

  DECLARE @FromLots dbo.FVN_SlotLotTableType,@ToLots dbo.FVN_SlotLotTableType;

  IF @Taken>0
  BEGIN
   INSERT @FromLots(ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu)
   SELECT sl.ItemCode,sl.LotNo,sl.Quantity-ISNULL(s.Take,0),sl.TemCode,sl.QrData,sl.ImportDate,sl.NgaySX,sl.SoPhieuTong,sl.MaPhieu
   FROM dbo.FVN_SlotLot sl
   LEFT JOIN @Src s ON s.SlotLotId=sl.SlotLotId
   WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@FromSlotId AND sl.Quantity-ISNULL(s.Take,0)>0;
  END;

  INSERT @ToLots(ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu)
  SELECT sl.ItemCode,sl.LotNo,sl.Quantity,sl.TemCode,sl.QrData,sl.ImportDate,sl.NgaySX,sl.SoPhieuTong,sl.MaPhieu
  FROM dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK)
  WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@ToSlotId AND sl.Quantity>0;

  IF EXISTS(SELECT 1 FROM @ToLots WHERE ItemCode=@PartNo AND LotNo=@LotNo)
   UPDATE TOP (1) @ToLots SET Quantity=Quantity+@Qty WHERE ItemCode=@PartNo AND LotNo=@LotNo;
  ELSE
   INSERT @ToLots(ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu)
   SELECT @PartNo,@LotNo,@Qty,m.TemCode,m.QrData,ISNULL(m.ImportDate,GETDATE()),m.NgaySX,m.SoPhieuTong,m.MaPhieu
   FROM (SELECT 1 AS One) d
   LEFT JOIN (SELECT TOP (1) TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu FROM @Src
              ORDER BY ISNULL(ImportDate,'19000101'),SlotLotId) m ON 1=1;

  /* Each call re-checks the projection against the MES ledger of its Location; the ledger move must already be posted. */
  IF @Taken>0 EXEC dbo.usp_FVN_Slot_SaveLots @SiteCode=@SiteCode,@SlotId=@FromSlotId,@Lots=@FromLots;
  EXEC dbo.usp_FVN_Slot_SaveLots @SiteCode=@SiteCode,@SlotId=@ToSlotId,@Lots=@ToLots;

  IF @Own=1 COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF @Own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
/* 2. Patch the live procedure texts. Every OldText must occur exactly once; a procedure that already carries its Marker is skipped. */
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Patch TABLE(Id int IDENTITY(1,1) PRIMARY KEY,ProcName nvarchar(200) NOT NULL,Marker nvarchar(200) NOT NULL,
                      OldText nvarchar(1000) NOT NULL,NewText nvarchar(max) NOT NULL);
 INSERT @Patch(ProcName,Marker,OldText,NewText) VALUES
 /* Issue: goods in transit stay at the PART Location (BLOCKED) instead of moving to the FG Location. */
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'@ToSlotId=@FromSlotId',
  N'@ToSlotId=@DestSlot,',
  N'@ToSlotId=@FromSlotId,'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'@ToSlotId=@FromSlotId',
  N'Hàng đang chuyển (BLOCKED tại slot FG); kho FG phải xác nhận nhận thì mới thành tồn khả dụng.',
  N'Hàng đang chuyển (BLOCKED tại kho 20-PART nguồn); kho FG xác nhận nhận thì mới chuyển sang FG và thành tồn khả dụng.'),
 /* Receive: PART(BLOCKED) -> FG(AVAILABLE) and project both slots. */
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'@Lot bigint,@Slot int,',
  N'@Lot bigint,@Slot int,@PartSlot int,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@Slot=DestinationSlotId,',
  N'SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@Slot=DestinationSlotId,@PartSlot=FromSlotId,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'@FromSlotId=@Slot,@ToSlotId=@Slot,',
  N'@FromSlotId=@PartSlot,@ToSlotId=@Slot,'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'MoveSlotProjection',
  N'INSERT MES.FVN_CustomerOrderPartReceiveLine',
  N'EXEC MES.usp_FVN_CustomerOrderPart_MoveSlotProjection @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,@FromSlotId=@PartSlot,@ToSlotId=@Slot,@Quantity=@ReceivedQty; INSERT MES.FVN_CustomerOrderPartReceiveLine'),
 /* Return: PART(BLOCKED) -> PART(AVAILABLE), same Location. */
 (N'MES.usp_FVN_CustomerOrderPartIssue_Return',N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot',
  N'@FromSlotId=@FgSlot,@ToSlotId=@PartSlot,',
  N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot,'),
 /* Delivery plan: FG slots only (restores migration 132 lost in 239). Aliases fs/fr/fw/fa/fia avoid clashes. */
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'fia.AreaCode',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0 JOIN dbo.FVN_Slot fs ON fs.SiteCode=sl.SiteCode AND fs.SlotId=sl.SlotId AND fs.IsActive=1 JOIN dbo.FVN_Rack fr ON fr.SiteCode=fs.SiteCode AND fr.RackId=fs.RackId AND fr.IsActive=1 JOIN dbo.FVN_Warehouse fw ON fw.SiteCode=fr.SiteCode AND fw.WarehouseId=fr.WarehouseId AND fw.IsActive=1 AND fw.AreaCode=''FG'' JOIN dbo.FVN_Area fa ON fa.SiteCode=fw.SiteCode AND fa.AreaCode=fw.AreaCode AND fa.IsActive=1 AND fa.AreaCode=''FG'' JOIN dbo.FVN_InventoryAreaSlot fia ON fia.SiteCode=fs.SiteCode AND fia.SlotId=fs.SlotId AND fia.IsActive=1 AND fia.AreaCode=fw.AreaCode'),
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'fia.AreaCode',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=p.PartNo AND sl.Quantity>0',
  N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=p.PartNo AND sl.Quantity>0 JOIN dbo.FVN_Slot fs ON fs.SiteCode=sl.SiteCode AND fs.SlotId=sl.SlotId AND fs.IsActive=1 JOIN dbo.FVN_Rack fr ON fr.SiteCode=fs.SiteCode AND fr.RackId=fs.RackId AND fr.IsActive=1 JOIN dbo.FVN_Warehouse fw ON fw.SiteCode=fr.SiteCode AND fw.WarehouseId=fr.WarehouseId AND fw.IsActive=1 AND fw.AreaCode=''FG'' JOIN dbo.FVN_Area fa ON fa.SiteCode=fw.SiteCode AND fa.AreaCode=fw.AreaCode AND fa.IsActive=1 AND fa.AreaCode=''FG'' JOIN dbo.FVN_InventoryAreaSlot fia ON fia.SiteCode=fs.SiteCode AND fia.SlotId=fs.SlotId AND fia.IsActive=1 AND fia.AreaCode=fw.AreaCode');

 DECLARE @Proc nvarchar(200),@Marker nvarchar(200),@Def nvarchar(max),@Old nvarchar(1000),@New nvarchar(max),
         @Id int,@AtA int,@AtC int,@Msg nvarchar(2048),@Ws nvarchar(10)=N'[ '+NCHAR(9)+NCHAR(13)+NCHAR(10)+N']';
 DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,MAX(Marker) FROM @Patch GROUP BY ProcName ORDER BY MIN(Id);
 OPEN p;
 FETCH NEXT FROM p INTO @Proc,@Marker;
 WHILE @@FETCH_STATUS=0
 BEGIN
  SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
  IF @Def IS NULL
  BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 63020,@Msg,1; END;
  IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,@Def COLLATE Latin1_General_100_BIN2)=0
  BEGIN
   SET @Id=0;
   WHILE 1=1
   BEGIN
    SELECT TOP (1) @Id=Id,@Old=OldText,@New=NewText FROM @Patch WHERE ProcName=@Proc AND Id>@Id ORDER BY Id;
    IF @@ROWCOUNT=0 BREAK;
    IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old COLLATE Latin1_General_100_BIN2,N'')))/DATALENGTH(@Old)<>1
    BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 63021,@Msg,1; END;
    SET @Def=REPLACE(@Def COLLATE Latin1_General_100_BIN2,@Old COLLATE Latin1_General_100_BIN2,@New);
   END;
   /* OBJECT_DEFINITION returns the text of the last CREATE or ALTER; turn the header into ALTER. */
   SET @AtA=PATINDEX(N'%ALTER'+@Ws+N'%PROC%',@Def);
   SET @AtC=PATINDEX(N'%CREATE'+@Ws+N'%PROC%',@Def);
   IF @AtA>0 AND (@AtC=0 OR @AtA<@AtC) SET @AtC=0;
   ELSE IF @AtC>0 SET @Def=STUFF(@Def,@AtC,6,N'ALTER');
   ELSE BEGIN SET @Msg=CONCAT(N'Không nhận ra đầu CREATE/ALTER của ',@Proc,N'.'); THROW 63022,@Msg,1; END;
   EXEC sys.sp_executesql @Def;
  END;
  IF CHARINDEX(@Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P')) COLLATE Latin1_General_100_BIN2)=0
  BEGIN SET @Msg=CONCAT(N'Post-check thất bại: ',@Proc,N'.'); THROW 63023,@Msg,1; END;
  FETCH NEXT FROM p INTO @Proc,@Marker;
 END;
 CLOSE p; DEALLOCATE p;
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF CURSOR_STATUS('local','p')>=0 BEGIN CLOSE p; DEALLOCATE p; END;
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
/* 3. Goods already in transit under the old posting (BLOCKED at the FG Location): bring them back to PART(BLOCKED). */
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Line bigint,@LSite nvarchar(30),@LPart nvarchar(100),@LLot bigint,@LPartSlot int,@LFgSlot int,@LOut decimal(19,6),
         @LReq bigint,@LTxn bigint,@LRef nvarchar(100),@LKey nvarchar(180),@LMsg nvarchar(2048);
 DECLARE c CURSOR LOCAL STATIC FOR
  SELECT IssueLineId,SiteCode,PartNo,MaterialLotId,FromSlotId,DestinationSlotId,Quantity-ReceivedQty-ReturnedQty,RequestId
  FROM MES.FVN_CustomerOrderPartRequestIssueLine
  WHERE Quantity-ReceivedQty-ReturnedQty>0 AND ReceiveStatus IN('PENDING','PARTIAL')
  ORDER BY IssueLineId;
 OPEN c;
 FETCH NEXT FROM c INTO @Line,@LSite,@LPart,@LLot,@LPartSlot,@LFgSlot,@LOut,@LReq;
 WHILE @@FETCH_STATUS=0
 BEGIN
  SET @LKey=N'CORQ-REHOME|'+CONVERT(nvarchar(20),@Line);
  SET @LRef=CONVERT(nvarchar(100),@LReq);
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction WHERE IdempotencyKey=@LKey)
  BEGIN
   IF ISNULL((SELECT SUM(b.OnHandQty-b.ReservedQty)
              FROM MES.FVN_InventoryBalance b
              JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=b.SiteCode AND m.LocationNo=b.LocationNo AND m.SlotId=@LFgSlot AND m.IsPrimary=1 AND m.IsActive=1
              WHERE b.SiteCode=@LSite AND b.PartNo=@LPart AND b.MaterialLotId=@LLot AND b.StockState='BLOCKED'),0)<@LOut
   BEGIN
    SET @LMsg=CONCAT(N'Dòng xuất ',@Line,N' còn ',@LOut,N' chờ nhận nhưng tồn BLOCKED tại Location FG không đủ; kiểm tra sổ cái trước khi áp dụng 270.');
    THROW 63030,@LMsg,1;
   END;
   EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode=@LSite,@PartNo=@LPart,@MaterialLotId=@LLot,
    @MovementType='MOVE',@Quantity=@LOut,@ReferenceType='CORQ_REHOME',
    @IdempotencyKey=@LKey,@ActorCode=N'MIGRATION_270',
    @InventoryTransactionId=@LTxn OUTPUT,@FromSlotId=@LFgSlot,@ToSlotId=@LPartSlot,
    @FromStockState='BLOCKED',@ToStockState='BLOCKED',
    @ReferenceNo=@LRef,@ReferenceLineNo=NULL;
  END;
  FETCH NEXT FROM c INTO @Line,@LSite,@LPart,@LLot,@LPartSlot,@LFgSlot,@LOut,@LReq;
 END;
 CLOSE c; DEALLOCATE c;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('270',N'CORQ slot projection, in-transit held at PART source, delivery plan restricted to FG slots');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF CURSOR_STATUS('local','c')>=0 BEGIN CLOSE c; DEALLOCATE c; END;
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
/* 4. Lines received before 270 were never projected into FVN_SlotLot. Review this list and run the generated statements
   (one per line, in this order) on the copy first. A line whose slot projection already differs from the ledger will be rejected by SaveLots (51917). */
SELECT l.IssueLineId,l.RequestId,l.PartNo,l.LotNo,l.ReceivedQty,
       CONCAT(N'EXEC MES.usp_FVN_CustomerOrderPart_MoveSlotProjection @SiteCode=N''',l.SiteCode,N''',@PartNo=N''',l.PartNo,
              N''',@MaterialLotId=',l.MaterialLotId,N',@FromSlotId=',l.FromSlotId,N',@ToSlotId=',l.DestinationSlotId,
              N',@Quantity=',l.ReceivedQty,N';') AS ProjectionStatement
FROM MES.FVN_CustomerOrderPartRequestIssueLine l
WHERE l.ReceivedQty>0
ORDER BY l.IssueLineId;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270';
GO
