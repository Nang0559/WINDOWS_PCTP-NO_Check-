/*
 Migration 266: fix usp_FVN_CustomerOrderPartRequest_Issue idempotent replay.
 In 264 the status check (62413) ran before the IdempotencyKey lookup, so retrying the
 scan that turned a request ISSUED returned an error instead of the original result.
 The lookup now runs first; a new key on a non-REQUESTED/PARTIAL request is still rejected.
 Requires 264. SQL Server 2016 RTM. No CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62430,N'Migration 266 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL
 OR OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'U') IS NULL
    THROW 62431,N'Cần chạy migration 264 trước.',1;
GO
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

  DECLARE @RefNoText108 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@MaterialLotId,
   @MovementType='MOVE',@Quantity=@Quantity,@ReferenceType='CUSTOMER_ORDER_PART',
   @IdempotencyKey=@IdempotencyKey,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@FromSlotId,@ToSlotId=@DestSlot,
   @FromStockState='AVAILABLE',@ToStockState='AVAILABLE',
   @ReferenceNo=@RefNoText108,@ReferenceLineNo=NULL;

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
         N'IFS outbox đang PENDING; cần integration worker/API để gửi MOVE sang IFS.' AS IfsSyncNotice;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='266')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('266',N'Customer order PART issue: idempotency lookup before status check');
GO