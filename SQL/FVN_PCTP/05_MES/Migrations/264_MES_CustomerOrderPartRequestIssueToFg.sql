/*
 Migration 264: customer-order PART -> FG issue posting and IFS MOVE outbox.
 Requires customer-order request/import (260..262), canonical inventory posting (025),
 location balance/FIFO views (135/136), and slot/location mapping.
 This posts MES inventory only and creates a PENDING IFS outbox event. It does not
 call IFS directly; an authorized integration worker/API is still required.
 SQL Server 2016 RTM. No CREATE OR ALTER. No DDL on form open.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62400,N'Migration 264 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 62401,N'Thiếu MES migration registry.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='262')
 THROW 62402,N'Cần áp dụng migration 262 trước migration 264.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='136')
 THROW 62403,N'Cần canonical posting 025 và FIFO/balance views 135/136.',1;
IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_LocationArea',N'V') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NULL
 OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_CustomerOrderPartRequest',N'U') IS NULL
 THROW 62404,N'Thiếu canonical inventory, slot mapping hoặc customer-order request.',1;
GO
BEGIN TRY
 BEGIN TRANSACTION;

 IF OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'U') IS NULL
 BEGIN
  CREATE TABLE MES.FVN_CustomerOrderPartRequestIssueLine
  (
   IssueLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartRequestIssueLine PRIMARY KEY,
   RequestId bigint NOT NULL,
   SiteCode nvarchar(30) NOT NULL,
   PartNo nvarchar(100) NOT NULL,
   MaterialLotId bigint NOT NULL,
   LotNo nvarchar(120) NOT NULL,
   FromSlotId int NOT NULL,
   DestinationSlotId int NOT NULL,
   Quantity decimal(19,6) NOT NULL,
   IdempotencyKey nvarchar(180) NOT NULL,
   InventoryTransactionId bigint NOT NULL,
   IssuedBy nvarchar(100) NOT NULL,
   IssuedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CORQIssue_At DEFAULT SYSUTCDATETIME(),
   CONSTRAINT UQ_FVN_CORQIssue_Idempotency UNIQUE(IdempotencyKey),
   CONSTRAINT UQ_FVN_CORQIssue_InventoryTxn UNIQUE(InventoryTransactionId),
   CONSTRAINT FK_FVN_CORQIssue_Request FOREIGN KEY(RequestId) REFERENCES MES.FVN_CustomerOrderPartRequest(RequestId),
   CONSTRAINT FK_FVN_CORQIssue_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
   CONSTRAINT FK_FVN_CORQIssue_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
   CONSTRAINT CK_FVN_CORQIssue_Qty CHECK(Quantity>0)
  );
  CREATE INDEX IX_FVN_CORQIssue_Request ON MES.FVN_CustomerOrderPartRequestIssueLine(RequestId,IssuedAtUtc)
   INCLUDE(Quantity,MaterialLotId,LotNo,InventoryTransactionId);
 END;

 IF OBJECT_ID(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'U') IS NULL
 BEGIN
  CREATE TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox
  (
   OutboxId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CORQIfsMoveOutbox PRIMARY KEY,
   EventUid uniqueidentifier NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Uid DEFAULT NEWSEQUENTIALID(),
   EventKey nvarchar(180) NOT NULL,
   IssueLineId bigint NOT NULL,
   InventoryTransactionId bigint NOT NULL,
   SiteCode nvarchar(30) NOT NULL,
   PartNo nvarchar(100) NOT NULL,
   MaterialLotId bigint NOT NULL,
   LotNo nvarchar(120) NOT NULL,
   Quantity decimal(19,6) NOT NULL,
   UomCode nvarchar(30) NOT NULL,
   FromLocationNo nvarchar(100) NOT NULL,
   ToLocationNo nvarchar(100) NOT NULL,
   MovementType varchar(20) NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Move DEFAULT('MOVE'),
   Status varchar(16) NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Status DEFAULT('PENDING'),
   AttemptCount int NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Attempt DEFAULT(0),
   NextAttemptAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Next DEFAULT SYSUTCDATETIME(),
   LeaseToken uniqueidentifier NULL,
   LeaseUntilUtc datetime2(3) NULL,
   ExternalTransactionId nvarchar(120) NULL,
   LastError nvarchar(2000) NULL,
   CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Created DEFAULT SYSUTCDATETIME(),
   AcknowledgedAtUtc datetime2(3) NULL,
   CONSTRAINT UQ_FVN_CORQIfsOutbox_Uid UNIQUE(EventUid),
   CONSTRAINT UQ_FVN_CORQIfsOutbox_Key UNIQUE(EventKey),
   CONSTRAINT UQ_FVN_CORQIfsOutbox_Txn UNIQUE(InventoryTransactionId),
   CONSTRAINT FK_FVN_CORQIfsOutbox_Issue FOREIGN KEY(IssueLineId) REFERENCES MES.FVN_CustomerOrderPartRequestIssueLine(IssueLineId),
   CONSTRAINT CK_FVN_CORQIfsOutbox_Qty CHECK(Quantity>0 AND AttemptCount>=0),
   CONSTRAINT CK_FVN_CORQIfsOutbox_Status CHECK(Status IN('PENDING','PROCESSING','RETRY','ACKNOWLEDGED','DEAD'))
  );
  CREATE INDEX IX_FVN_CORQIfsOutbox_Claim
   ON MES.FVN_CustomerOrderPartIfsMoveOutbox(Status,NextAttemptAtUtc,OutboxId)
   INCLUDE(LeaseUntilUtc,AttemptCount);
 END;

 IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'P') IS NULL
  EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Issue AS RETURN 0;');

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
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
  IF @Status NOT IN('REQUESTED','PARTIAL') THROW 62413,N'Chỉ request REQUESTED/PARTIAL mới được xuất.',1;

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

  DECLARE @RefNoText199 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@MaterialLotId,
   @MovementType='MOVE',@Quantity=@Quantity,@ReferenceType='CUSTOMER_ORDER_PART',
   @IdempotencyKey=@IdempotencyKey,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@FromSlotId,@ToSlotId=@DestSlot,
   @FromStockState='AVAILABLE',@ToStockState='AVAILABLE',
   @ReferenceNo=@RefNoText199,@ReferenceLineNo=NULL;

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

IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NOT NULL
 DROP VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation
AS
SELECT q.RequestId,q.RequestNo,q.SiteCode,q.CustomerNo,q.OrderNo,
       q.CustomerPartNo,q.PartNo AS StockPartNo,q.RequestedQty,
       ISNULL(i.IssuedPartQty,0) AS IssuedPartQty,
       ISNULL(fg.FgOnHandQty,0) AS CurrentFgQty,
       CAST(0 AS decimal(19,6)) AS DeliveredQty,
       q.RequestedQty-ISNULL(i.IssuedPartQty,0) AS NotIssuedQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(fg.FgOnHandQty,0) AS IssuedMinusCurrentFgQty,
       q.Status AS RequestStatus,q.DestinationSlotId,
       N'DeliveredQty sẽ được liên kết khi migration giao hàng ghi nhận CORQ RequestId/IssueLineId.' AS DeliveryLinkStatus
FROM MES.FVN_CustomerOrderPartRequest q
OUTER APPLY
(
 SELECT SUM(x.Quantity) AS IssuedPartQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine x
 WHERE x.RequestId=q.RequestId
) i
OUTER APPLY
(
 SELECT SUM(b.OnHandQty-b.ReservedQty) AS FgOnHandQty
 FROM MES.FVN_InventoryBalance b
 JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo
  AND sm.SlotId=q.DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
 WHERE b.SiteCode=q.SiteCode AND b.PartNo=q.PartNo AND b.StockState='AVAILABLE'
) fg;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('264',N'Customer-order PART issue to FG with canonical ledger and IFS MOVE outbox');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264';
GO