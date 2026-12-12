/*
 Repair: re-apply the in-place patches of migrations 270, 272, 273 and the view of 274.

 When to use: after Run-MigrationChain.ps1 (or sqlcmd) re-ran 264..269 on a database that already had 270/273/274.
 Those files re-create procedures/views WITHOUT a ledger guard, so they overwrite the patched definitions:
   usp_..._Issue, usp_..._Issue_Receive, usp_..._Issue_Return  (270 projection posting, 273 import hold)
   usp_..._Queue                                              (273 ImportHold columns)
   usp_..._Import                                             (272 FG_DIRECT, 273 hold; overwritten when 260/262 re-run)
   vw_..._RequestReconciliation                               (274 FulfilmentStatus)
 Run Tools/Repair/CorqProcedureMarkers_Check.sql first; run this script only if it shows MISSING markers.
 Safe to run twice: every patch is skipped when its marker is already in the procedure. Data is not rewritten except
 270 step 3, which re-homes goods that were issued while the old posting was live (idempotent, key CORQ-REHOME|<line>).
 Order matters (270 -> 272 -> 273 -> 274). Run on a copy first; stop and read the first error.
 Generated from 270/273/274 of this repository: if those files change, regenerate this script.
 Not executed on SQL Server by the author.
*/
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
/* Repair: the 'already applied' stop was removed on purpose; every patch below is skipped when its marker is present. */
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

 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='270')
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

GO
/* ===== 272 (re-runnable; Import was overwritten by 260/262 re-run) ===== */
/*
 Migration 272: tách "không lấy từ 20-PART" khỏi "quên khai rule PART -> FG".

 Trước đây mọi dòng đơn không có rule đều ra NO_RULE (cần người xử lý), kể cả hàng giao thẳng từ tồn FG.
 Migration này:
  1. Tạo MES.FVN_CustomerOrderPartSourcePolicy: mã sản xuất nào của khách được đánh dấu FG_DIRECT (giao từ tồn FG, không xuất PART).
  2. Tạo MES.usp_FVN_CustomerOrderPartSourcePolicy_Save (đánh dấu / bỏ đánh dấu).
  3. Vá MES.usp_FVN_CustomerOrderPartRequest_Import (đúng 2 đoạn, mỗi đoạn phải xuất hiện đúng 1 lần, nếu không THROW):
     dòng không có rule nhưng đã đánh dấu FG_DIRECT -> ResultCode 'FG_DIRECT' (thông tin, không cần xử lý, không tạo yêu cầu).
     Rule PART -> FG đang hiệu lực luôn thắng cờ FG_DIRECT.
 Cần 262 (procedure import). SQL Server 2016 RTM. Chưa chạy thử trên SQL Server.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62272,N'Migration 272 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='262')
    THROW 62273,N'Cần áp dụng migration 262 trước migration 272.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P') IS NULL
    THROW 62274,N'Thiếu MES.usp_FVN_CustomerOrderPartRequest_Import.',1;
GO
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartSourcePolicy',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_CustomerOrderPartSourcePolicy
    (
        PolicyId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartSourcePolicy PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        CustomerNo nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        SupplyMode varchar(12) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Mode DEFAULT('FG_DIRECT'),
        IsActive bit NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Active DEFAULT(1),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CustomerOrderPartSourcePolicy_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        UpdatedAtUtc datetime2(3) NULL,
        UpdatedBy nvarchar(100) NULL,
        CONSTRAINT UQ_FVN_CustomerOrderPartSourcePolicy UNIQUE(SiteCode,CustomerNo,PartNo),
        CONSTRAINT CK_FVN_CustomerOrderPartSourcePolicy_Mode CHECK(SupplyMode='FG_DIRECT')
    );
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSourcePolicy_Save',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_Save AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_Save
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30),@PartNo nvarchar(100),@IsActive bit,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'');
    IF @SiteCode=N'' OR @CustomerNo IS NULL OR @PartNo IS NULL OR @ActorCode IS NULL
        THROW 62275,N'Site, Customer, Part và Actor là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo)
        THROW 62276,N'Customer chưa có trong IFS Customer master.',1;
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 62277,N'Part chưa có trong IFS InventoryPart của Site.',1;
    IF @IsActive=1 AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSupplyRule
                              WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo AND IsActive=1)
        THROW 62278,N'Mã này đang có rule PART -> FG hiệu lực; tắt rule trước khi đánh dấu giao từ tồn FG.',1;

    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy WITH(UPDLOCK,HOLDLOCK)
              WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo)
        UPDATE MES.FVN_CustomerOrderPartSourcePolicy
           SET IsActive=@IsActive,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
         WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
    ELSE
        INSERT MES.FVN_CustomerOrderPartSourcePolicy(SiteCode,CustomerNo,PartNo,IsActive,CreatedBy)
        VALUES(@SiteCode,@CustomerNo,@PartNo,@IsActive,@ActorCode);
    COMMIT TRANSACTION;

    SELECT SiteCode,CustomerNo,PartNo,SupplyMode,IsActive
    FROM MES.FVN_CustomerOrderPartSourcePolicy
    WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND PartNo=@PartNo;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSourcePolicy_List',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_List AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSourcePolicy_List
    @SiteCode nvarchar(30),@CustomerNo nvarchar(30)=NULL,@PartNo nvarchar(100)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT p.CustomerNo,p.PartNo,p.SupplyMode,p.IsActive,p.UpdatedBy,p.UpdatedAtUtc
    FROM MES.FVN_CustomerOrderPartSourcePolicy p
    WHERE p.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode)))
      AND (NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL OR p.CustomerNo LIKE N'%'+LTRIM(RTRIM(@CustomerNo))+N'%')
      AND (NULLIF(LTRIM(RTRIM(@PartNo)),N'') IS NULL OR p.PartNo LIKE N'%'+LTRIM(RTRIM(@PartNo))+N'%')
    ORDER BY p.CustomerNo,p.PartNo;
END;
GO
/* Vá procedure import: đúng 2 đoạn, mỗi đoạn đúng 1 lần. */
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P'));
    DECLARE @Msg nvarchar(400),@At int;
    IF CHARINDEX(N'FVN_CustomerOrderPartSourcePolicy',@Def)=0
    BEGIN
        DECLARE @P TABLE(Id int IDENTITY(1,1),OldText nvarchar(400),NewText nvarchar(1500));
        INSERT @P(OldText,NewText) VALUES
        (N'WHEN DestinationSlotId IS NULL THEN ''NO_RULE''',
         N'WHEN DestinationSlotId IS NULL AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy sp WHERE sp.SiteCode=@SiteCode AND sp.CustomerNo=@CustomerNo AND sp.PartNo=StockPartNo AND sp.IsActive=1 AND sp.SupplyMode=''FG_DIRECT'') THEN ''FG_DIRECT''
               WHEN DestinationSlotId IS NULL THEN ''NO_RULE'''),
        (N'WHEN DestinationSlotId IS NULL THEN N''Chưa thuộc luồng 20-PART / chưa khai kho FG đích cho mã sản xuất này.''',
         N'WHEN DestinationSlotId IS NULL AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartSourcePolicy sp WHERE sp.SiteCode=@SiteCode AND sp.CustomerNo=@CustomerNo AND sp.PartNo=StockPartNo AND sp.IsActive=1 AND sp.SupplyMode=''FG_DIRECT'') THEN N''Giao từ tồn FG (đã đánh dấu FG_DIRECT); không xuất từ 20-PART.''
               WHEN DestinationSlotId IS NULL THEN N''Chưa khai rule PART -> FG cho mã sản xuất này (hoặc đánh dấu "giao từ tồn FG" nếu không lấy từ 20-PART).''');
        DECLARE @Id int=0,@Old nvarchar(400),@New nvarchar(1500);
        WHILE 1=1
        BEGIN
            SELECT TOP(1) @Id=Id,@Old=OldText,@New=NewText FROM @P WHERE Id>@Id ORDER BY Id;
            IF @@ROWCOUNT=0 BREAK;
            IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
            BEGIN SET @Msg=CONCAT(N'usp_FVN_CustomerOrderPartRequest_Import không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 62279,@Msg,1; END;
            SET @Def=REPLACE(@Def,@Old,@New);
        END;
        SET @At=CHARINDEX(N'CREATE',@Def);
        IF @At>0 AND SUBSTRING(@Def,@At,40) LIKE N'CREATE%PROC%' SET @Def=STUFF(@Def,@At,6,N'ALTER');
        ELSE THROW 62280,N'Không chuyển được procedure import sang ALTER.',1;
        EXEC sys.sp_executesql @Def;
    END;
    IF CHARINDEX(N'FG_DIRECT',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Import',N'P')))=0
        THROW 62281,N'Post-check thất bại: procedure import chưa có FG_DIRECT.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='272')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('272',N'Customer order PART source policy: FG_DIRECT split from NO_RULE');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='272';
GO

GO
/* ===== 273 (re-runnable) ===== */
/*
 Migration 273: request CORQ chưa xuất xong KHÔNG còn giữ dữ liệu lỗi thời khi dòng đơn đổi sang mã không còn xác định được.
 Trước: import chỉ hủy request khi dòng đơn biến mất / đã giao (orphan). Dòng đơn đổi sang mã NO_RULE / CODE_NOT_FOUND ... vẫn nằm trong
        tập import nên request REQUESTED/PARTIAL cũ vẫn xuất được theo mã, số lượng và slot FG cũ, không ai biết.
 Nay:  mỗi lần import, request REQUESTED/PARTIAL mà dòng đơn ra NO_RULE, CODE_NOT_FOUND, MULTIPLE_STOCK_PART, QTY_CONVERSION,
       INVALID_ROW hoặc FG_DIRECT bị GIỮ: ghi ImportHoldCode / ImportHoldMessage / ImportHoldAtUtc; usp_..._Issue từ chối xuất (62730);
       danh sách request hiện hai cột này; kết quả kiểm tra nối thêm "Yêu cầu CORQ-... đang bị GIỮ" vào cột Thông báo.
       Dòng đơn hợp lệ trở lại (UNCHANGED / UPDATED / CHANGE_BLOCKED) thì tự gỡ giữ. Hủy tay vẫn dùng màn danh sách request.
 Vì sao GIỮ chứ không hủy: request đã hủy không bao giờ được import tạo lại (CANCELLED_EXISTS). Mã khách tạm thời ra CODE_NOT_FOUND
 (đồng bộ IFS thiếu) sẽ hủy hàng loạt không phục hồi được. Hàng đã xuất (PARTIAL, nhận / trả ở 268 / 269) không bị đụng.
 Patch tại chỗ (đúng 1 đoạn mỗi procedure, THROW 62732 nếu khác): _Import (sau 272), _Issue (sau 269), _Queue (sau 269).
 Requires 269 và 272. THROW 62730-62735. SQL Server 2016 RTM. Re-runnable. Rollback: Rollback/273_ROLLBACK.sql (mất trạng thái giữ).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62734,N'Migration 273 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('269','272'))<>2
    THROW 62735,N'Cần áp dụng migration 269 và 272 trước migration 273.',1;
GO
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequest',N'ImportHoldCode') IS NULL
    ALTER TABLE MES.FVN_CustomerOrderPartRequest ADD ImportHoldCode varchar(30) NULL,
        ImportHoldMessage nvarchar(400) NULL, ImportHoldAtUtc datetime2(3) NULL;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1),ProcName nvarchar(200),OldText nvarchar(max),NewText nvarchar(max));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_CustomerOrderPartRequest_Import',
     N'/* Orphans: a request whose source line was deleted or delivered.',
     N'/* Dòng đơn không còn xác định được (NO_RULE, CODE_NOT_FOUND, ...) nhưng request cũ chưa xuất xong: GIỮ request
           (không xuất được theo dữ liệu cũ), không hủy. Dòng đơn hợp lệ trở lại thì tự gỡ giữ. (migration 273) */
        UPDATE q
           SET ImportHoldCode=w.ResultCode,
               ImportHoldMessage=LEFT(w.[Message],400),
               ImportHoldAtUtc=CASE WHEN q.ImportHoldCode=w.ResultCode THEN q.ImportHoldAtUtc ELSE SYSUTCDATETIME() END,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.Status IN(''REQUESTED'',''PARTIAL'')
          AND w.ResultCode IN(''NO_RULE'',''CODE_NOT_FOUND'',''MULTIPLE_STOCK_PART'',''QTY_CONVERSION'',''INVALID_ROW'',''FG_DIRECT'')
          AND ISNULL(q.ImportHoldCode,'''')<>w.ResultCode;

        UPDATE w
           SET [Message]=LEFT(w.[Message]+N'' Yêu cầu ''+q.RequestNo+N'' đang bị GIỮ, không xuất được cho tới khi dòng đơn hợp lệ trở lại.'',400)
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.Status IN(''REQUESTED'',''PARTIAL'') AND q.ImportHoldCode IS NOT NULL
          AND w.ResultCode IN(''NO_RULE'',''CODE_NOT_FOUND'',''MULTIPLE_STOCK_PART'',''QTY_CONVERSION'',''INVALID_ROW'',''FG_DIRECT'');

        UPDATE w SET [Message]=LEFT(w.[Message]+N'' Đã gỡ trạng thái giữ của yêu cầu ''+q.RequestNo+N''.'',400)
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.ImportHoldCode IS NOT NULL AND w.ResultCode IN(''UNCHANGED'',''UPDATED'',''CHANGE_BLOCKED'');

        UPDATE q
           SET ImportHoldCode=NULL,ImportHoldMessage=NULL,ImportHoldAtUtc=NULL,
               UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
        FROM #Work w
        JOIN MES.FVN_CustomerOrderPartRequest q ON q.SiteCode=@SiteCode AND q.CustomerNo=@CustomerNo
         AND q.SourceTableName=@OrderTableName AND q.SourceRowId=w.SourceRowId
        WHERE q.ImportHoldCode IS NOT NULL AND w.ResultCode IN(''UNCHANGED'',''UPDATED'',''CHANGE_BLOCKED'');

        /* Orphans: a request whose source line was deleted or delivered.'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',
     N'SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc',
     N'/* Dòng đơn không còn hợp lệ (migration 273): request bị GIỮ thì không xuất. */
  DECLARE @HoldMsg nvarchar(500)=(SELECT CONCAT(N''Request đang bị GIỮ do dòng đơn không còn hợp lệ ('',ImportHoldCode,N''): '',ImportHoldMessage,
                                  N'' Sửa rule / mã rồi upload lại đơn, hoặc hủy request.'')
                                  FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId=@RequestId AND ImportHoldCode IS NOT NULL);
  IF @HoldMsg IS NOT NULL THROW 62730,@HoldMsg,1;

  SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,',
     N'q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,
        q.ImportHoldCode,q.ImportHoldMessage,');
    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(max),@New nvarchar(max),@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,OldText,NewText FROM @Patch ORDER BY Id;
    OPEN p;
    FETCH NEXT FROM p INTO @Proc,@Old,@New;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 62731,@Msg,1; END;
        IF CHARINDEX(N'ImportHoldCode',@Def)=0
        BEGIN
            IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
            BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn cần vá. Dừng để tránh sửa nhầm.'); THROW 62732,@Msg,1; END;
            SET @Def=REPLACE(@Def,@Old,@New);
            SET @At=CHARINDEX(N'CREATE',@Def);
            IF @At>0 AND SUBSTRING(@Def,@At,40) LIKE N'CREATE%PROC%' SET @Def=STUFF(@Def,@At,6,N'ALTER');
            ELSE BEGIN SET @Msg=CONCAT(N'Không chuyển được ',@Proc,N' sang ALTER.'); THROW 62733,@Msg,1; END;
            EXEC sys.sp_executesql @Def;
        END;
        FETCH NEXT FROM p INTO @Proc,@Old,@New;
    END;
    CLOSE p; DEALLOCATE p;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='273')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('273',N'Customer order PART import: hold requests whose order line is no longer resolvable');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='273';
GO

GO
/* ===== 274 (re-runnable) ===== */
/*
 Migration 274: "đã giao hết" cho request CORQ, tính từ view đối soát (không thêm cột lưu, không đổi bảng).
 MES.vw_FVN_CustomerOrderPartRequestReconciliation (định nghĩa của 269) có thêm cột cuối FulfilmentStatus:
   CANCELLED         request đã hủy
   NOT_ISSUED        chưa có số lượng xuất thực (đã trừ phần trả về PART)
   IN_TRANSIT        đã xuất, kho FG chưa nhận gì (hàng BLOCKED)
   PARTLY_RECEIVED   kho FG nhận một phần, còn hàng đang chuyển
   AT_FG             đã nhận đủ vào FG, chưa giao
   PARTLY_DELIVERED  đã giao một phần (DeliveredQty > 0 và < RequestedQty)
   DELIVERED         DeliveredQty >= RequestedQty
 DeliveredQty vẫn là số PHÂN BỔ theo (Site, mã, LOT, vị trí FG) từ phiếu giao POSTED, không phải khóa liên kết request - giới hạn
 này ghi trong cột DeliveryLinkStatus. Trạng thái REQUESTED / PARTIAL / ISSUED / CANCELLED của request KHÔNG đổi.
 Tất cả cột cũ giữ nguyên tên và thứ tự; chỉ thêm cột cuối. Requires 269 (cột InTransitQty / ReceivedQty / ReturnedQty). Re-runnable.
 THROW 63300-63302. SQL Server 2016 RTM. Rollback: Rollback/274_ROLLBACK.sql (trả view về định nghĩa của 269).
 Chưa chạy trên SQL Server; viết từ đọc code.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63300,N'Migration 274 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269')
 THROW 63301,N'Cần áp dụng migration 269 trước migration 274.',1;
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartIssueDelivery',N'V') IS NULL
 OR COL_LENGTH(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'ReceivedQty') IS NULL
 THROW 63302,N'Thiếu view đối soát / giao hàng hoặc cột ReceivedQty của migration 269.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation
AS
SELECT q.RequestId,q.RequestNo,q.SiteCode,q.CustomerNo,q.OrderNo,
       q.CustomerPartNo,q.PartNo AS StockPartNo,q.RequestedQty,
       ISNULL(i.IssuedPartQty,0) AS IssuedPartQty,
       ISNULL(i.DeliveredQty,0) AS DeliveredQty,
       ISNULL(fg.FgOnHandQty,0) AS CurrentFgQty,
       q.RequestedQty-ISNULL(i.IssuedPartQty,0) AS NotIssuedQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(i.DeliveredQty,0) AS AwaitingDeliveryQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(fg.FgOnHandQty,0) AS IssuedMinusCurrentFgQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(t.InTransitQty,0)-ISNULL(i.DeliveredQty,0)-ISNULL(fg.FgOnHandQty,0) AS FgDifferenceQty,
       q.Status AS RequestStatus,q.DestinationSlotId,
       N'DeliveredQty = giao hàng POSTED cùng LOT + vị trí FG, phân bổ cho các dòng xuất CORQ theo thứ tự xuất (không phải khóa ngoại).' AS DeliveryLinkStatus,
       ISNULL(t.InTransitQty,0) AS InTransitQty,
       ISNULL(t.ReceivedQty,0) AS ReceivedQty,
       ISNULL(t.ReturnedQty,0) AS ReturnedQty,
       CAST(CASE
             WHEN q.Status='CANCELLED' THEN 'CANCELLED'
             WHEN ISNULL(i.IssuedPartQty,0)<=0 THEN 'NOT_ISSUED'
             WHEN q.RequestedQty>0 AND ISNULL(i.DeliveredQty,0)>=q.RequestedQty THEN 'DELIVERED'
             WHEN ISNULL(i.DeliveredQty,0)>0 THEN 'PARTLY_DELIVERED'
             WHEN ISNULL(t.ReceivedQty,0)<=0 THEN 'IN_TRANSIT'
             WHEN ISNULL(t.InTransitQty,0)>0 THEN 'PARTLY_RECEIVED'
             ELSE 'AT_FG'
            END AS varchar(20)) AS FulfilmentStatus
FROM MES.FVN_CustomerOrderPartRequest q
OUTER APPLY
(
 SELECT SUM(x.IssuedQty) AS IssuedPartQty,SUM(x.DeliveredQty) AS DeliveredQty
 FROM MES.vw_FVN_CustomerOrderPartIssueDelivery x WHERE x.RequestId=q.RequestId
) i
OUTER APPLY
(
 SELECT SUM(b.OnHandQty-b.ReservedQty) AS FgOnHandQty
 FROM MES.FVN_InventoryBalance b
 JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo
  AND sm.SlotId=q.DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
 WHERE b.SiteCode=q.SiteCode AND b.PartNo=q.PartNo AND b.StockState='AVAILABLE'
) fg
OUTER APPLY
(
 SELECT SUM(l.Quantity-l.ReturnedQty-l.ReceivedQty) AS InTransitQty,SUM(l.ReceivedQty) AS ReceivedQty,SUM(l.ReturnedQty) AS ReturnedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l WHERE l.RequestId=q.RequestId
) t;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='274')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('274',N'Customer order PART: FulfilmentStatus (incl. delivered-in-full) on the reconciliation view');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='274';
-- Phân bố tiến độ theo Site (đọc nhanh).
SELECT SiteCode,FulfilmentStatus,COUNT(*) AS Requests FROM MES.vw_FVN_CustomerOrderPartRequestReconciliation GROUP BY SiteCode,FulfilmentStatus ORDER BY SiteCode,FulfilmentStatus;
GO

GO
