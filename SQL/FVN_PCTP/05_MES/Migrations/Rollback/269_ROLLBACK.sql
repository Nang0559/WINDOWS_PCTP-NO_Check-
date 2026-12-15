/* Rollback 269: gỡ trả hàng FG -> PART. Từ chối nếu đã có dữ liệu trả hàng (sổ cái đã ghi, không hoàn tác được ở đây). */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62900,N'Rollback 269 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartReturnLine',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartReturnLine)
 THROW 62930,N'Đã có dữ liệu trả hàng; không rollback 269.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation;
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartIssueDelivery',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartIssueDelivery;
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartReceiveWorklist',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartReceiveWorklist;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartIssueDelivery
AS
WITH deliv AS
(
 SELECT a.SiteCode,a.PartNo,a.MaterialLotId,a.LocationNo,SUM(a.AllocatedQty) AS LotLocationDeliveredQty
 FROM MES.FVN_DeliveryAllocation a
 WHERE a.AllocationStatus='POSTED'
 GROUP BY a.SiteCode,a.PartNo,a.MaterialLotId,a.LocationNo
),
iss AS
(
 SELECT l.IssueLineId,l.RequestId,l.SiteCode,l.PartNo,l.MaterialLotId,l.LotNo,l.Quantity,l.IssuedAtUtc,
        o.ToLocationNo AS FgLocationNo,
        SUM(l.Quantity) OVER(PARTITION BY l.SiteCode,l.PartNo,l.MaterialLotId,o.ToLocationNo
                             ORDER BY l.IssuedAtUtc,l.IssueLineId ROWS UNBOUNDED PRECEDING)-l.Quantity AS PriorIssuedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l
 JOIN MES.FVN_CustomerOrderPartIfsMoveOutbox o ON o.IssueLineId=l.IssueLineId
)
SELECT i.IssueLineId,i.RequestId,i.SiteCode,i.PartNo,i.MaterialLotId,i.LotNo,i.FgLocationNo,
       i.Quantity AS IssuedQty,i.IssuedAtUtc,
       ISNULL(d.LotLocationDeliveredQty,0) AS LotLocationDeliveredQty,
       CAST(CASE WHEN ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty<=0 THEN 0
                 WHEN ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty>=i.Quantity THEN i.Quantity
                 ELSE ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty END AS decimal(19,6)) AS DeliveredQty
FROM iss i
LEFT JOIN deliv d ON d.SiteCode=i.SiteCode AND d.PartNo=i.PartNo
 AND d.MaterialLotId=i.MaterialLotId AND d.LocationNo=i.FgLocationNo;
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
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1),ProcName nvarchar(200),OldText nvarchar(400),NewText nvarchar(400));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'ISNULL(SUM(Quantity-ReturnedQty),0)',N'ISNULL(SUM(Quantity),0)'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Cancel',N'ISNULL(SUM(Quantity-ReturnedQty),0)',N'ISNULL(SUM(Quantity),0)'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',N'SUM(l.Quantity-l.ReturnedQty) AS IssuedQty',N'SUM(l.Quantity) AS IssuedQty');
    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(400),@New nvarchar(400),@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,OldText,NewText FROM @Patch ORDER BY Id;
    OPEN p;
    FETCH NEXT FROM p INTO @Proc,@Old,@New;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 62920,@Msg,1; END;
        IF CHARINDEX(N'ReturnedQty',@Def)>0
        BEGIN
            IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>1
            BEGIN SET @Msg=CONCAT(@Proc,N' không có đúng 1 đoạn "',@Old,N'". Dừng để tránh sửa nhầm.'); THROW 62921,@Msg,1; END;
            SET @Def=REPLACE(@Def,@Old,@New);
            SET @At=CHARINDEX(N'CREATE',@Def);
            IF @At=0 BEGIN SET @Msg=CONCAT(N'Không tìm thấy CREATE trong ',@Proc,N'.'); THROW 62922,@Msg,1; END;
            SET @Def=STUFF(@Def,@At,6,N'ALTER');
            EXEC sys.sp_executesql @Def;
        END;
        FETCH NEXT FROM p INTO @Proc,@Old,@New;
    END;
    CLOSE p; DEALLOCATE p;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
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
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,
   @MovementType='MOVE',@Quantity=@ReceivedQty,@ReferenceType='CORQ_FG_RECEIVE',
   @IdempotencyKey=@Ledger,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@Slot,@ToSlotId=@Slot,
   @FromStockState='BLOCKED',@ToStockState='AVAILABLE',
   @ReferenceNo=CONVERT(nvarchar(100),@RequestId),@ReferenceLineNo=NULL;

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
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Return',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_CustomerOrderPartIssue_Return;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartReturnLine',N'U') IS NOT NULL DROP TABLE MES.FVN_CustomerOrderPartReturnLine;
GO
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'Direction') IS NOT NULL
BEGIN
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox DROP CONSTRAINT CK_FVN_CORQIfsOutbox_Direction;');
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox DROP CONSTRAINT DF_FVN_CORQIfsOutbox_Direction;');
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox DROP COLUMN Direction;');
END;
IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'ReturnedQty') IS NOT NULL
BEGIN
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine DROP CONSTRAINT CK_FVN_CORQIssue_Receive;');
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine DROP CONSTRAINT DF_FVN_CORQIssue_ReturnedQty;');
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine DROP COLUMN ReturnedQty;');
 EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine ADD CONSTRAINT CK_FVN_CORQIssue_Receive
         CHECK(ReceivedQty>=0 AND ReceivedQty<=Quantity AND ReceiveStatus IN(''PENDING'',''PARTIAL'',''RECEIVED''));');
END;
GO
DELETE FROM SEC.RoleFunctionPermission WHERE FunctionCode='MES.CORQ_RETURN';
DELETE FROM SEC.FunctionCatalog WHERE FunctionCode='MES.CORQ_RETURN';
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269';
GO
