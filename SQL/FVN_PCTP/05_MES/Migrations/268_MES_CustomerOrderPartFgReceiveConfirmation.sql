/*
 Migration 268: FG receive confirmation for customer-order PART issues ("đang chuyển" -> "kho FG đã nhận").
 Before 268 (migrations 264/266) an issue moved PART(AVAILABLE) -> FG slot(AVAILABLE), so the goods were deliverable at once.
 After 268:
  1. Issue posts PART(AVAILABLE) -> FG slot(BLOCKED). BLOCKED is a state the ledger already allows and that no delivery,
     report or NG-quarantine flow reads as stock; delivery reads AVAILABLE/FG only, so goods not yet received cannot be shipped.
     (QUARANTINE is deliberately NOT used: it belongs to the NG quarantine/release screens.)
  2. MES.usp_FVN_CustomerOrderPartIssue_Receive confirms receipt per issue line (partial and repeated receipts allowed):
     MOVE at the same FG slot, BLOCKED -> AVAILABLE, idempotent. Replay is answered before any status check.
  3. MES.FVN_CustomerOrderPartRequestIssueLine gets ReceivedQty / ReceiveStatus (PENDING, PARTIAL, RECEIVED);
     MES.FVN_CustomerOrderPartReceiveLine keeps one audit row per receipt with its ledger transaction.
  4. MES.vw_FVN_CustomerOrderPartReceiveWorklist (lines still to receive) and the reconciliation view gets InTransitQty and
     ReceivedQty; FgDifferenceQty no longer counts goods still in transit as a difference.
  5. RBAC code MES.CORQ_RECEIVE (grants copied from SHIPPING.FG_TOWER when it exists; SYSTEM_ADMIN gets everything).
 Legacy: every issue line that exists when 268 is applied was already AVAILABLE in FG, so it is back-filled as RECEIVED
 without any ledger movement.
 NOT in 268 (next step): returning rejected/lost goods from FG to PART and reopening the request, and the receive screen.
 Shortage today stays visible as BLOCKED stock plus OutstandingQty in the worklist.
 The IFS MOVE outbox event is still created at issue time (the physical move happens then); it is not changed here.
 Apply in a maintenance window with nobody scanning issues: a line written by the old procedure between the column
 back-fill and the new procedure would be PENDING although its stock is already AVAILABLE.
 Requires 264, 266, 267. SQL Server 2016 RTM. No CREATE OR ALTER. Not executed on SQL Server by the author;
 the ledger accepting a same-slot MOVE with a state change is read from migration 004 only and must be confirmed on a copy.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62800,N'Migration 268 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 62801,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='266')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='267')
 THROW 62802,N'Cần áp dụng migration 264, 266 và 267 trước migration 268.',1;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
 OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
 THROW 62803,N'Thiếu bảng dòng xuất CORQ, sổ cái hoặc usp_FVN_PCTP_PostStockMovement.',1;
IF NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='MES.COMPONENT_ISSUE')
 THROW 62804,N'Thiếu function MES.COMPONENT_ISSUE.',1;
GO
/* 1. Columns + legacy back-fill + receive audit table + RBAC, one transaction. */
BEGIN TRY
 BEGIN TRANSACTION;

 IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'ReceiveStatus') IS NULL
 BEGIN
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine ADD
          ReceivedQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_CORQIssue_ReceivedQty DEFAULT(0),
          ReceiveStatus varchar(10) NOT NULL CONSTRAINT DF_FVN_CORQIssue_ReceiveStatus DEFAULT(''PENDING'');');
  /* Every row present now was issued AVAILABLE -> AVAILABLE by 264/266: already usable in FG. */
  EXEC(N'UPDATE MES.FVN_CustomerOrderPartRequestIssueLine SET ReceivedQty=Quantity,ReceiveStatus=''RECEIVED'';');
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine ADD CONSTRAINT CK_FVN_CORQIssue_Receive
          CHECK(ReceivedQty>=0 AND ReceivedQty<=Quantity AND ReceiveStatus IN(''PENDING'',''PARTIAL'',''RECEIVED''));');
 END;

 IF OBJECT_ID(N'MES.FVN_CustomerOrderPartReceiveLine',N'U') IS NULL
 BEGIN
  CREATE TABLE MES.FVN_CustomerOrderPartReceiveLine
  (
   ReceiveLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartReceiveLine PRIMARY KEY,
   IssueLineId bigint NOT NULL,
   RequestId bigint NOT NULL,
   SiteCode nvarchar(30) NOT NULL,
   PartNo nvarchar(100) NOT NULL,
   MaterialLotId bigint NOT NULL,
   FgSlotId int NOT NULL,
   ReceivedQty decimal(19,6) NOT NULL,
   IdempotencyKey nvarchar(180) NOT NULL,
   InventoryTransactionId bigint NOT NULL,
   Note nvarchar(200) NULL,
   ReceivedBy nvarchar(100) NOT NULL,
   ReceivedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CORQReceive_At DEFAULT SYSUTCDATETIME(),
   CONSTRAINT UQ_FVN_CORQReceive_Idempotency UNIQUE(IdempotencyKey),
   CONSTRAINT UQ_FVN_CORQReceive_Txn UNIQUE(InventoryTransactionId),
   CONSTRAINT FK_FVN_CORQReceive_Issue FOREIGN KEY(IssueLineId) REFERENCES MES.FVN_CustomerOrderPartRequestIssueLine(IssueLineId),
   CONSTRAINT FK_FVN_CORQReceive_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
   CONSTRAINT CK_FVN_CORQReceive_Qty CHECK(ReceivedQty>0)
  );
  CREATE INDEX IX_FVN_CORQReceive_Issue ON MES.FVN_CustomerOrderPartReceiveLine(IssueLineId) INCLUDE(ReceivedQty,ReceivedAtUtc);
 END;

 DECLARE @f TABLE(FunctionCode varchar(100) PRIMARY KEY,FunctionName nvarchar(200),SortOffset int,GrantFrom varchar(100) NULL);
 INSERT @f VALUES('MES.CORQ_RECEIVE',N'Kho FG xác nhận nhận hàng PART → FG theo đơn khách',5,'SHIPPING.FG_TOWER');

 INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,ParentFunctionCode,SortOrder,IsActive)
 SELECT f.FunctionCode,s.ModuleCode,f.FunctionName,s.ParentFunctionCode,s.SortOrder+f.SortOffset,1
 FROM @f f CROSS JOIN (SELECT ModuleCode,ParentFunctionCode,SortOrder FROM SEC.FunctionCatalog WHERE FunctionCode='MES.COMPONENT_ISSUE') s
 WHERE NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT r.RoleId,f.FunctionCode,a.ActionCode,1
 FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @f f
 WHERE r.RoleCode='SYSTEM_ADMIN'
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission p WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT p.RoleId,f.FunctionCode,p.ActionCode,p.IsAllowed
 FROM @f f JOIN SEC.RoleFunctionPermission p ON p.FunctionCode=f.GrantFrom AND p.IsAllowed=1
 WHERE f.GrantFrom IS NOT NULL
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode=f.FunctionCode AND x.ActionCode=p.ActionCode);

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine') AND name=N'IX_FVN_CORQIssue_ReceiveStatus')
 CREATE INDEX IX_FVN_CORQIssue_ReceiveStatus ON MES.FVN_CustomerOrderPartRequestIssueLine(ReceiveStatus,IssuedAtUtc)
  INCLUDE(RequestId,Quantity,ReceivedQty);
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIssue_Receive AS RETURN 0;');
GO
/* 2. Issue procedure = 266 body, only change: destination state BLOCKED (goods in transit). */
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Issue
 @RequestId bigint,
 @MaterialLotId bigint,
 @FromSlotId int,
 @Quantity decimal(19,6),
 @IdempotencyKey nvarchar(180),
 @ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @RequestId<=0 OR @MaterialLotId<=0 OR @FromSlotId<=0 OR @Quantity<=0
  THROW 62410,N'Request, LOT, slot PART và số lượng dương là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
  THROW 62411,N'IdempotencyKey và ActorCode là bắt buộc.',1;

 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Site nvarchar(30),@Part nvarchar(100),@DestSlot int,@Status varchar(20),
          @Requested decimal(19,6),@AlreadyIssued decimal(19,6),@LotNo nvarchar(120),
          @FifoAt datetime2(3),@FromLocation nvarchar(100),@ToLocation nvarchar(100),
          @Uom nvarchar(40),@Txn bigint,@IssueLine bigint,@ExistingLine bigint;

  SELECT @Site=SiteCode,@Part=PartNo,@DestSlot=DestinationSlotId,@Status=Status,@Requested=RequestedQty
  FROM MES.FVN_CustomerOrderPartRequest WITH(UPDLOCK,HOLDLOCK)
  WHERE RequestId=@RequestId;
  IF @Site IS NULL THROW 62412,N'Không tìm thấy CORQ request.',1;

  SELECT @ExistingLine=IssueLineId,@Txn=InventoryTransactionId
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK)
  WHERE IdempotencyKey=@IdempotencyKey;
  IF @ExistingLine IS NOT NULL
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartRequestIssueLine
     WHERE IssueLineId=@ExistingLine AND RequestId=@RequestId AND MaterialLotId=@MaterialLotId
       AND FromSlotId=@FromSlotId AND Quantity=@Quantity)
    THROW 62414,N'IdempotencyKey đã được dùng cho lệnh xuất khác.',1;
   SELECT IssueLineId,InventoryTransactionId,Quantity,LotNo FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE IssueLineId=@ExistingLine;
   COMMIT; RETURN;
  END;
  /* Idempotent replay is answered above even when the last line already closed the request. */
  IF @Status NOT IN('REQUESTED','PARTIAL') THROW 62413,N'Chỉ request REQUESTED/PARTIAL mới được xuất.',1;

  SELECT @LotNo=LotNo,@FifoAt=FifoAtUtc
  FROM MES.vw_FVN_InventoryLotBalance
  WHERE SiteCode=@Site AND PartNo=@Part AND MaterialLotId=@MaterialLotId;
  IF @LotNo IS NULL OR @FifoAt IS NULL THROW 62415,N'LOT không thuộc mã hàng request hoặc không xác định được FIFO.',1;

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot
    WHERE SiteCode=@Site AND SlotId=@FromSlotId AND AreaCode='PART' AND IsActive=1)
    THROW 62416,N'Slot nguồn không thuộc khu 20-PART.',1;
  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot
    WHERE SiteCode=@Site AND SlotId=@DestSlot AND AreaCode='FG' AND IsActive=1)
    THROW 62417,N'Slot đích đã cấu hình không còn thuộc khu FG hoạt động.',1;

  SELECT @FromLocation=LocationNo FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@Site AND SlotId=@FromSlotId AND IsPrimary=1 AND IsActive=1;
  SELECT @ToLocation=LocationNo FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@Site AND SlotId=@DestSlot AND IsPrimary=1 AND IsActive=1;
  IF @FromLocation IS NULL OR @ToLocation IS NULL THROW 62418,N'Slot PART/FG thiếu primary MES Location mapping.',1;

  /* A scanned newer LOT cannot pass an older available LOT in any active PART location. */
  IF EXISTS
  (
   SELECT 1
   FROM MES.FVN_InventoryBalance b
   JOIN MES.vw_FVN_LocationArea a ON a.SiteCode=b.SiteCode AND a.LocationNo=b.LocationNo
    AND a.AreaCount=1 AND a.AreaCode='PART'
   JOIN MES.vw_FVN_InventoryLotBalance f ON f.SiteCode=b.SiteCode AND f.PartNo=b.PartNo
    AND f.MaterialLotId=b.MaterialLotId
   WHERE b.SiteCode=@Site AND b.PartNo=@Part AND b.StockState='AVAILABLE'
    AND b.OnHandQty>b.ReservedQty
    AND (f.FifoAtUtc<@FifoAt OR (f.FifoAtUtc=@FifoAt AND
      (f.LotNo<@LotNo OR (f.LotNo=@LotNo AND f.MaterialLotId<@MaterialLotId)))
  )
  )
   THROW 62419,N'Vi phạm FIFO: còn LOT cũ hơn khả dụng trong khu 20-PART.',1;

  SELECT @AlreadyIssued=ISNULL(SUM(Quantity),0)
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK)
  WHERE RequestId=@RequestId;
  IF @Quantity>@Requested-@AlreadyIssued
   THROW 62420,N'Số lượng xuất vượt số lượng request còn lại.',1;

  SELECT @Uom=UnitMeas FROM IFS.FVN_InventoryPart WHERE SiteCode=@Site AND PartNo=@Part;
  IF @Uom IS NULL OR LEN(@Uom)>30 THROW 62421,N'IFS InventoryPart thiếu UOM hợp lệ.',1;

  DECLARE @RefNoText209 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@MaterialLotId,
   @MovementType='MOVE',@Quantity=@Quantity,@ReferenceType='CUSTOMER_ORDER_PART',
   @IdempotencyKey=@IdempotencyKey,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@FromSlotId,@ToSlotId=@DestSlot,
   @FromStockState='AVAILABLE',@ToStockState='BLOCKED',
   @ReferenceNo=@RefNoText209,@ReferenceLineNo=NULL;

  INSERT MES.FVN_CustomerOrderPartRequestIssueLine
   (RequestId,SiteCode,PartNo,MaterialLotId,LotNo,FromSlotId,DestinationSlotId,Quantity,
    IdempotencyKey,InventoryTransactionId,IssuedBy)
  VALUES(@RequestId,@Site,@Part,@MaterialLotId,@LotNo,@FromSlotId,@DestSlot,@Quantity,
    @IdempotencyKey,@Txn,@ActorCode);
  SET @IssueLine=SCOPE_IDENTITY();

  INSERT MES.FVN_CustomerOrderPartIfsMoveOutbox
   (EventKey,IssueLineId,InventoryTransactionId,SiteCode,PartNo,MaterialLotId,LotNo,
    Quantity,UomCode,FromLocationNo,ToLocationNo,MovementType,Status)
  VALUES(N'CORQ-MOVE-'+CONVERT(nvarchar(30),@Txn),@IssueLine,@Txn,@Site,@Part,@MaterialLotId,
    @LotNo,@Quantity,LEFT(@Uom,30),@FromLocation,@ToLocation,'MOVE','PENDING');

  SET @AlreadyIssued=@AlreadyIssued+@Quantity;
  UPDATE MES.FVN_CustomerOrderPartRequest
   SET Status=CASE WHEN @AlreadyIssued>=RequestedQty THEN 'ISSUED' ELSE 'PARTIAL' END,
       ClosedAtUtc=CASE WHEN @AlreadyIssued>=RequestedQty THEN SYSUTCDATETIME() ELSE NULL END,
       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE RequestId=@RequestId;

  COMMIT;
  SELECT @IssueLine AS IssueLineId,@Txn AS InventoryTransactionId,@Quantity AS IssuedQty,
         @AlreadyIssued AS TotalIssuedQty,@Requested-@AlreadyIssued AS RemainingQty,
         CASE WHEN @AlreadyIssued>=@Requested THEN 'ISSUED' ELSE 'PARTIAL' END AS RequestStatus,
         N'IFS outbox đang PENDING; cần integration worker/API để gửi MOVE sang IFS.' AS IfsSyncNotice,
         N'Hàng đang chuyển (BLOCKED tại slot FG); kho FG phải xác nhận nhận thì mới thành tồn khả dụng.' AS FgReceiveNotice;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;
GO
/* 3. Receive procedure. */
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIssue_Receive
 @IssueLineId bigint,
 @ReceivedQty decimal(19,6),
 @IdempotencyKey nvarchar(160),
 @ActorCode nvarchar(100),
 @Note nvarchar(200)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @IssueLineId<=0 OR @ReceivedQty<=0
  THROW 62810,N'Dòng xuất và số lượng nhận dương là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
  THROW 62811,N'IdempotencyKey và ActorCode là bắt buộc.',1;

 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @RequestId bigint,@Site nvarchar(30),@Part nvarchar(100),@Lot bigint,@Slot int,
          @Qty decimal(19,6),@Recv decimal(19,6),@Location nvarchar(100),
          @Txn bigint,@Existing bigint,@ReceiveLine bigint,@NewRecv decimal(19,6),@Ledger nvarchar(180);

  SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@Slot=DestinationSlotId,
         @Qty=Quantity,@Recv=ReceivedQty
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK)
  WHERE IssueLineId=@IssueLineId;
  IF @Site IS NULL THROW 62812,N'Không tìm thấy dòng xuất CORQ.',1;

  /* Idempotent replay is answered before any status check. */
  SELECT @Existing=ReceiveLineId,@Txn=InventoryTransactionId
  FROM MES.FVN_CustomerOrderPartReceiveLine WITH(UPDLOCK,HOLDLOCK)
  WHERE IdempotencyKey=@IdempotencyKey;
  IF @Existing IS NOT NULL
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartReceiveLine
     WHERE ReceiveLineId=@Existing AND IssueLineId=@IssueLineId AND ReceivedQty=@ReceivedQty)
    THROW 62813,N'IdempotencyKey đã được dùng cho lệnh nhận khác.',1;
   SELECT ReceiveLineId,InventoryTransactionId,ReceivedQty
   FROM MES.FVN_CustomerOrderPartReceiveLine WHERE ReceiveLineId=@Existing;
   COMMIT; RETURN;
  END;

  IF @Recv>=@Qty THROW 62814,N'Dòng xuất này đã nhận đủ.',1;
  IF @ReceivedQty>@Qty-@Recv THROW 62815,N'Số lượng nhận vượt số lượng còn chờ nhận.',1;

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot
    WHERE SiteCode=@Site AND SlotId=@Slot AND AreaCode='FG' AND IsActive=1)
   THROW 62816,N'Slot FG của dòng xuất không còn thuộc khu FG hoạt động.',1;
  SELECT @Location=LocationNo FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@Site AND SlotId=@Slot AND IsPrimary=1 AND IsActive=1;
  IF @Location IS NULL THROW 62817,N'Slot FG thiếu primary MES Location mapping.',1;

  SET @Ledger=N'CORQ-RCV|'+@IdempotencyKey;
  DECLARE @RefNoText302 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,
   @MovementType='MOVE',@Quantity=@ReceivedQty,@ReferenceType='CORQ_FG_RECEIVE',
   @IdempotencyKey=@Ledger,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@Slot,@ToSlotId=@Slot,
   @FromStockState='BLOCKED',@ToStockState='AVAILABLE',
   @ReferenceNo=@RefNoText302,@ReferenceLineNo=NULL;

  INSERT MES.FVN_CustomerOrderPartReceiveLine
   (IssueLineId,RequestId,SiteCode,PartNo,MaterialLotId,FgSlotId,ReceivedQty,IdempotencyKey,
    InventoryTransactionId,Note,ReceivedBy)
  VALUES(@IssueLineId,@RequestId,@Site,@Part,@Lot,@Slot,@ReceivedQty,@IdempotencyKey,
    @Txn,@Note,@ActorCode);
  SET @ReceiveLine=SCOPE_IDENTITY();

  SET @NewRecv=@Recv+@ReceivedQty;
  UPDATE MES.FVN_CustomerOrderPartRequestIssueLine
   SET ReceivedQty=@NewRecv,
       ReceiveStatus=CASE WHEN @NewRecv>=Quantity THEN 'RECEIVED' ELSE 'PARTIAL' END
  WHERE IssueLineId=@IssueLineId;

  COMMIT;
  SELECT @ReceiveLine AS ReceiveLineId,@Txn AS InventoryTransactionId,@ReceivedQty AS ReceivedQty,
         @NewRecv AS TotalReceivedQty,@Qty-@NewRecv AS OutstandingQty,
         CASE WHEN @NewRecv>=@Qty THEN 'RECEIVED' ELSE 'PARTIAL' END AS ReceiveStatus;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;
GO
/* 4. Worklist + reconciliation. */
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartReceiveWorklist',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartReceiveWorklist;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartReceiveWorklist
AS
SELECT l.IssueLineId,l.RequestId,q.RequestNo,l.SiteCode,q.CustomerNo,q.OrderNo,q.CustomerPartNo,
       l.PartNo AS StockPartNo,l.MaterialLotId,l.LotNo,
       l.DestinationSlotId AS FgSlotId,sm.LocationNo AS FgLocationNo,
       l.Quantity AS IssuedQty,l.ReceivedQty,l.Quantity-l.ReceivedQty AS OutstandingQty,
       l.ReceiveStatus,l.IssuedBy,l.IssuedAtUtc
FROM MES.FVN_CustomerOrderPartRequestIssueLine l
JOIN MES.FVN_CustomerOrderPartRequest q ON q.RequestId=l.RequestId
OUTER APPLY
(
 SELECT TOP (1) m.LocationNo FROM dbo.FVN_SlotMesLocation m
 WHERE m.SiteCode=l.SiteCode AND m.SlotId=l.DestinationSlotId AND m.IsPrimary=1 AND m.IsActive=1
) sm
WHERE l.ReceiveStatus<>'RECEIVED';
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
       ISNULL(t.ReceivedQty,0) AS ReceivedQty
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
 SELECT SUM(l.Quantity-l.ReceivedQty) AS InTransitQty,SUM(l.ReceivedQty) AS ReceivedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l WHERE l.RequestId=q.RequestId
) t;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='268')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('268',N'Customer order PART issue goes in transit (BLOCKED) until FG warehouse confirms receipt');
GO