/*
 Migration 269: trả hàng đang chuyển từ FG về PART và mở lại request (CORQ), tiếp theo migration 268.
 Hàng thiếu / hỏng / sai mã mà kho FG không nhận (đang BLOCKED tại slot FG, OutstandingQty trong worklist) nay có đường xử lý:
   MES.usp_FVN_CustomerOrderPartIssue_Return = MOVE slot FG (BLOCKED) -> slot PART (AVAILABLE), ghi MES.FVN_CustomerOrderPartReturnLine,
   cộng ReturnedQty vào dòng xuất, tạo event IFS MOVE ngược (Direction='RETURN') và MỞ LẠI request:
   REQUESTED / PARTIAL theo số lượng đã xuất thực (đã trừ phần trả). Xuất lại bằng màn quét như bình thường.
 Số lượng đã xuất thực của một dòng = Quantity - ReturnedQty. Các nơi dùng SUM(Quantity) được sửa: procedure xuất, hủy, danh sách request,
 view đối soát giao hàng / tồn. Procedure nhận (268) dùng số lượng thực.
 CHỈ trả được phần CHƯA NHẬN (BLOCKED). Hàng đã nhận vào FG (AVAILABLE) không trả bằng migration này (giao hàng / điều chuyển nội bộ xử lý).
 Thêm: cột ReturnedQty và trạng thái RETURNED trên dòng xuất, cột Direction (ISSUE / RETURN) trên outbox IFS, bảng ReturnLine,
 RBAC MES.CORQ_RETURN (sao quyền từ MES.CORQ_RECEIVE). View worklist chỉ còn dòng chưa nhận xong và chưa trả hết.
 Requires 264..268. THROW 62900-62925. SQL Server 2016 RTM. Re-runnable. Rollback: Rollback/269_ROLLBACK.sql (từ chối nếu đã có dữ liệu trả hàng).
 Chưa chạy trên SQL Server; cần thử trên bản sao: MOVE BLOCKED -> AVAILABLE khác Location, và các view mới.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62900,N'Migration 269 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 62901,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='268')
 THROW 62902,N'Cần áp dụng migration 268 trước migration 269.',1;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartReceiveLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Receive',N'P') IS NULL
 THROW 62903,N'Thiếu bảng / procedure nhận hàng của migration 268.',1;
IF NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='MES.CORQ_RECEIVE')
 THROW 62904,N'Thiếu function MES.CORQ_RECEIVE (migration 268).',1;
GO
/* 1. Columns, constraints, audit table, RBAC: one transaction. */
BEGIN TRY
 BEGIN TRANSACTION;

 IF COL_LENGTH(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'ReturnedQty') IS NULL
 BEGIN
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine ADD
          ReturnedQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_CORQIssue_ReturnedQty DEFAULT(0);');
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine DROP CONSTRAINT CK_FVN_CORQIssue_Receive;');
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartRequestIssueLine ADD CONSTRAINT CK_FVN_CORQIssue_Receive
          CHECK(ReturnedQty>=0 AND ReceivedQty>=0 AND ReceivedQty+ReturnedQty<=Quantity
                AND ReceiveStatus IN(''PENDING'',''PARTIAL'',''RECEIVED'',''RETURNED''));');
 END;

 IF COL_LENGTH(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'Direction') IS NULL
 BEGIN
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox ADD
          Direction varchar(10) NOT NULL CONSTRAINT DF_FVN_CORQIfsOutbox_Direction DEFAULT(''ISSUE'');');
  EXEC(N'ALTER TABLE MES.FVN_CustomerOrderPartIfsMoveOutbox ADD CONSTRAINT CK_FVN_CORQIfsOutbox_Direction
          CHECK(Direction IN(''ISSUE'',''RETURN''));');
 END;

 IF OBJECT_ID(N'MES.FVN_CustomerOrderPartReturnLine',N'U') IS NULL
 BEGIN
  CREATE TABLE MES.FVN_CustomerOrderPartReturnLine
  (
   ReturnLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_CustomerOrderPartReturnLine PRIMARY KEY,
   IssueLineId bigint NOT NULL,
   RequestId bigint NOT NULL,
   SiteCode nvarchar(30) NOT NULL,
   PartNo nvarchar(100) NOT NULL,
   MaterialLotId bigint NOT NULL,
   FgSlotId int NOT NULL,
   PartSlotId int NOT NULL,
   ReturnedQty decimal(19,6) NOT NULL,
   ReasonCode varchar(20) NOT NULL,
   IdempotencyKey nvarchar(180) NOT NULL,
   InventoryTransactionId bigint NOT NULL,
   Note nvarchar(200) NULL,
   ReturnedBy nvarchar(100) NOT NULL,
   ReturnedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_CORQReturn_At DEFAULT SYSUTCDATETIME(),
   CONSTRAINT UQ_FVN_CORQReturn_Idempotency UNIQUE(IdempotencyKey),
   CONSTRAINT UQ_FVN_CORQReturn_Txn UNIQUE(InventoryTransactionId),
   CONSTRAINT FK_FVN_CORQReturn_Issue FOREIGN KEY(IssueLineId) REFERENCES MES.FVN_CustomerOrderPartRequestIssueLine(IssueLineId),
   CONSTRAINT FK_FVN_CORQReturn_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
   CONSTRAINT CK_FVN_CORQReturn_Qty CHECK(ReturnedQty>0),
   CONSTRAINT CK_FVN_CORQReturn_Reason CHECK(ReasonCode IN('SHORT','DAMAGED','WRONG_ITEM','OTHER'))
  );
  CREATE INDEX IX_FVN_CORQReturn_Issue ON MES.FVN_CustomerOrderPartReturnLine(IssueLineId) INCLUDE(ReturnedQty,ReturnedAtUtc);
 END;

 DECLARE @f TABLE(FunctionCode varchar(100) PRIMARY KEY,FunctionName nvarchar(200),SortOffset int,GrantFrom varchar(100) NULL);
 INSERT @f VALUES('MES.CORQ_RETURN',N'Kho FG trả hàng chưa nhận về PART và mở lại request (đơn khách)',6,'MES.CORQ_RECEIVE');

 INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,ParentFunctionCode,SortOrder,IsActive)
 SELECT f.FunctionCode,s.ModuleCode,f.FunctionName,s.ParentFunctionCode,s.SortOrder+f.SortOffset,1
 FROM @f f CROSS JOIN (SELECT ModuleCode,ParentFunctionCode,SortOrder FROM SEC.FunctionCatalog WHERE FunctionCode='MES.CORQ_RECEIVE') s
 WHERE NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT r.RoleId,f.FunctionCode,a.ActionCode,1
 FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @f f
 WHERE r.RoleCode='SYSTEM_ADMIN'
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission p WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT p.RoleId,f.FunctionCode,p.ActionCode,p.IsAllowed
 FROM @f f JOIN SEC.RoleFunctionPermission p ON p.FunctionCode=f.GrantFrom AND p.IsAllowed=1
 WHERE NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode=f.FunctionCode AND x.ActionCode=p.ActionCode);

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIssue_Return',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIssue_Return AS RETURN 0;');
GO
/* 2. Return procedure. */
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIssue_Return
 @IssueLineId bigint,
 @ReturnedQty decimal(19,6),
 @ReasonCode varchar(20),
 @IdempotencyKey nvarchar(160),
 @ActorCode nvarchar(100),
 @Note nvarchar(200)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @IssueLineId<=0 OR @ReturnedQty<=0
  THROW 62910,N'Dòng xuất và số lượng trả dương là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
  THROW 62911,N'IdempotencyKey và ActorCode là bắt buộc.',1;
 IF @ReasonCode IS NULL OR @ReasonCode NOT IN('SHORT','DAMAGED','WRONG_ITEM','OTHER')
  THROW 62912,N'Lý do trả không hợp lệ (SHORT, DAMAGED, WRONG_ITEM, OTHER).',1;
 IF @ReasonCode='OTHER' AND NULLIF(LTRIM(RTRIM(@Note)),N'') IS NULL
  THROW 62913,N'Lý do OTHER phải kèm ghi chú.',1;

 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @RequestId bigint,@Site nvarchar(30),@Part nvarchar(100),@Lot bigint,@LotNo nvarchar(120),
          @PartSlot int,@FgSlot int,@Qty decimal(19,6),@Recv decimal(19,6),@Ret decimal(19,6),
          @PartLocation nvarchar(100),@FgLocation nvarchar(100),@Uom nvarchar(40),
          @Txn bigint,@Existing bigint,@ReturnLine bigint,@NewRet decimal(19,6),@Ledger nvarchar(180),
          @Requested decimal(19,6),@ReqStatus varchar(20),@Net decimal(19,6),@NewReqStatus varchar(20);

  SELECT @RequestId=RequestId,@Site=SiteCode,@Part=PartNo,@Lot=MaterialLotId,@LotNo=LotNo,
         @PartSlot=FromSlotId,@FgSlot=DestinationSlotId,@Qty=Quantity,@Recv=ReceivedQty,@Ret=ReturnedQty
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK)
  WHERE IssueLineId=@IssueLineId;
  IF @Site IS NULL THROW 62914,N'Không tìm thấy dòng xuất CORQ.',1;

  /* Idempotent replay is answered before any status check. */
  SELECT @Existing=ReturnLineId,@Txn=InventoryTransactionId
  FROM MES.FVN_CustomerOrderPartReturnLine WITH(UPDLOCK,HOLDLOCK)
  WHERE IdempotencyKey=@IdempotencyKey;
  IF @Existing IS NOT NULL
  BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartReturnLine
     WHERE ReturnLineId=@Existing AND IssueLineId=@IssueLineId AND ReturnedQty=@ReturnedQty)
    THROW 62915,N'IdempotencyKey đã được dùng cho lệnh trả khác.',1;
   SELECT ReturnLineId,InventoryTransactionId,ReturnedQty FROM MES.FVN_CustomerOrderPartReturnLine WHERE ReturnLineId=@Existing;
   COMMIT; RETURN;
  END;

  IF @ReturnedQty>@Qty-@Recv-@Ret
   THROW 62916,N'Chỉ trả được hàng CHƯA NHẬN (đang chuyển, BLOCKED). Số lượng trả vượt số còn chờ nhận.',1;

  SELECT @Requested=RequestedQty,@ReqStatus=Status
  FROM MES.FVN_CustomerOrderPartRequest WITH(UPDLOCK,HOLDLOCK) WHERE RequestId=@RequestId;
  IF @ReqStatus IS NULL OR @ReqStatus='CANCELLED' THROW 62917,N'Request không tồn tại hoặc đã hủy.',1;

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@Site AND SlotId=@PartSlot AND AreaCode='PART' AND IsActive=1)
   THROW 62918,N'Slot PART nguồn của dòng xuất không còn thuộc khu PART hoạt động.',1;
  SELECT @PartLocation=LocationNo FROM dbo.FVN_SlotMesLocation WHERE SiteCode=@Site AND SlotId=@PartSlot AND IsPrimary=1 AND IsActive=1;
  SELECT @FgLocation=LocationNo FROM dbo.FVN_SlotMesLocation WHERE SiteCode=@Site AND SlotId=@FgSlot AND IsPrimary=1 AND IsActive=1;
  IF @PartLocation IS NULL OR @FgLocation IS NULL THROW 62919,N'Slot PART/FG thiếu primary MES Location mapping.',1;

  SELECT @Uom=UnitMeas FROM IFS.FVN_InventoryPart WHERE SiteCode=@Site AND PartNo=@Part;
  IF @Uom IS NULL OR LEN(@Uom)>30 THROW 62923,N'IFS InventoryPart thiếu UOM hợp lệ.',1;

  SET @Ledger=N'CORQ-RET|'+@IdempotencyKey;
  DECLARE @RefNoText179 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,
   @MovementType='MOVE',@Quantity=@ReturnedQty,@ReferenceType='CORQ_FG_RETURN',
   @IdempotencyKey=@Ledger,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@FgSlot,@ToSlotId=@PartSlot,
   @FromStockState='BLOCKED',@ToStockState='AVAILABLE',
   @ReferenceNo=@RefNoText179,@ReferenceLineNo=NULL;

  INSERT MES.FVN_CustomerOrderPartReturnLine
   (IssueLineId,RequestId,SiteCode,PartNo,MaterialLotId,FgSlotId,PartSlotId,ReturnedQty,ReasonCode,
    IdempotencyKey,InventoryTransactionId,Note,ReturnedBy)
  VALUES(@IssueLineId,@RequestId,@Site,@Part,@Lot,@FgSlot,@PartSlot,@ReturnedQty,@ReasonCode,
    @IdempotencyKey,@Txn,@Note,@ActorCode);
  SET @ReturnLine=SCOPE_IDENTITY();

  SET @NewRet=@Ret+@ReturnedQty;
  UPDATE MES.FVN_CustomerOrderPartRequestIssueLine
   SET ReturnedQty=@NewRet,
       ReceiveStatus=CASE WHEN Quantity-@NewRet=0 THEN 'RETURNED'
                          WHEN ReceivedQty>=Quantity-@NewRet THEN 'RECEIVED'
                          WHEN ReceivedQty>0 THEN 'PARTIAL' ELSE 'PENDING' END
  WHERE IssueLineId=@IssueLineId;

  INSERT MES.FVN_CustomerOrderPartIfsMoveOutbox
   (EventKey,IssueLineId,InventoryTransactionId,SiteCode,PartNo,MaterialLotId,LotNo,
    Quantity,UomCode,FromLocationNo,ToLocationNo,MovementType,Status,Direction)
  VALUES(N'CORQ-RET-'+CONVERT(nvarchar(30),@Txn),@IssueLineId,@Txn,@Site,@Part,@Lot,@LotNo,
    @ReturnedQty,LEFT(@Uom,30),@FgLocation,@PartLocation,'MOVE','PENDING','RETURN');

  /* Reopen: the request follows the NET quantity that is still issued to FG. */
  SELECT @Net=ISNULL(SUM(Quantity-ReturnedQty),0)
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK) WHERE RequestId=@RequestId;
  SET @NewReqStatus=CASE WHEN @Net>=@Requested THEN 'ISSUED' WHEN @Net>0 THEN 'PARTIAL' ELSE 'REQUESTED' END;
  UPDATE MES.FVN_CustomerOrderPartRequest
   SET Status=@NewReqStatus,
       ClosedAtUtc=CASE WHEN @NewReqStatus='ISSUED' THEN ClosedAtUtc ELSE NULL END,
       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE RequestId=@RequestId;

  COMMIT;
  SELECT @ReturnLine AS ReturnLineId,@Txn AS InventoryTransactionId,@ReturnedQty AS ReturnedQty,
         @NewRet AS TotalReturnedQty,@Qty-@Recv-@NewRet AS OutstandingQty,
         @NewReqStatus AS RequestStatus,@Requested-@Net AS RemainingQty,
         N'IFS outbox (RETURN) đang PENDING; cần integration worker/API để gửi MOVE ngược sang IFS.' AS IfsSyncNotice;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;
GO
/* 3. Issue / cancel / queue count the NET issued quantity (Quantity - ReturnedQty). */
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Patch TABLE(Id int IDENTITY(1,1),ProcName nvarchar(200),OldText nvarchar(400),NewText nvarchar(400));
    INSERT @Patch(ProcName,OldText,NewText) VALUES
    (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',N'ISNULL(SUM(Quantity),0)',N'ISNULL(SUM(Quantity-ReturnedQty),0)'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Cancel',N'ISNULL(SUM(Quantity),0)',N'ISNULL(SUM(Quantity-ReturnedQty),0)'),
    (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',N'SUM(l.Quantity) AS IssuedQty',N'SUM(l.Quantity-l.ReturnedQty) AS IssuedQty');
    DECLARE @Proc nvarchar(200),@Def nvarchar(max),@Old nvarchar(400),@New nvarchar(400),@At int,@Msg nvarchar(2048);
    DECLARE p CURSOR LOCAL STATIC FOR SELECT ProcName,OldText,NewText FROM @Patch ORDER BY Id;
    OPEN p;
    FETCH NEXT FROM p INTO @Proc,@Old,@New;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Proc,N'P'));
        IF @Def IS NULL
        BEGIN SET @Msg=CONCAT(N'Không đọc được định nghĩa ',@Proc,N'.'); THROW 62920,@Msg,1; END;
        IF CHARINDEX(N'ReturnedQty',@Def)=0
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
/* 4. Receive procedure works on the NET quantity. */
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
         @Qty=Quantity-ReturnedQty,@Recv=ReceivedQty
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

  IF @Recv>=@Qty THROW 62814,N'Dòng xuất này đã nhận đủ hoặc đã trả lại hết.',1;
  IF @ReceivedQty>@Qty-@Recv THROW 62815,N'Số lượng nhận vượt số lượng còn chờ nhận.',1;

  IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot
    WHERE SiteCode=@Site AND SlotId=@Slot AND AreaCode='FG' AND IsActive=1)
   THROW 62816,N'Slot FG của dòng xuất không còn thuộc khu FG hoạt động.',1;
  SELECT @Location=LocationNo FROM dbo.FVN_SlotMesLocation
   WHERE SiteCode=@Site AND SlotId=@Slot AND IsPrimary=1 AND IsActive=1;
  IF @Location IS NULL THROW 62817,N'Slot FG thiếu primary MES Location mapping.',1;

  SET @Ledger=N'CORQ-RCV|'+@IdempotencyKey;
  DECLARE @RefNoText319 nvarchar(100)=CONVERT(nvarchar(100),@RequestId);
  EXEC dbo.usp_FVN_PCTP_PostStockMovement
   @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@Lot,
   @MovementType='MOVE',@Quantity=@ReceivedQty,@ReferenceType='CORQ_FG_RECEIVE',
   @IdempotencyKey=@Ledger,@ActorCode=@ActorCode,
   @InventoryTransactionId=@Txn OUTPUT,@FromSlotId=@Slot,@ToSlotId=@Slot,
   @FromStockState='BLOCKED',@ToStockState='AVAILABLE',
   @ReferenceNo=@RefNoText319,@ReferenceLineNo=NULL;

  INSERT MES.FVN_CustomerOrderPartReceiveLine
   (IssueLineId,RequestId,SiteCode,PartNo,MaterialLotId,FgSlotId,ReceivedQty,IdempotencyKey,
    InventoryTransactionId,Note,ReceivedBy)
  VALUES(@IssueLineId,@RequestId,@Site,@Part,@Lot,@Slot,@ReceivedQty,@IdempotencyKey,
    @Txn,@Note,@ActorCode);
  SET @ReceiveLine=SCOPE_IDENTITY();

  SET @NewRecv=@Recv+@ReceivedQty;
  UPDATE MES.FVN_CustomerOrderPartRequestIssueLine
   SET ReceivedQty=@NewRecv,
       ReceiveStatus=CASE WHEN @NewRecv>=Quantity-ReturnedQty THEN 'RECEIVED' ELSE 'PARTIAL' END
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
/* 5. Views. */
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
 SELECT l.IssueLineId,l.RequestId,l.SiteCode,l.PartNo,l.MaterialLotId,l.LotNo,l.Quantity-l.ReturnedQty AS Quantity,l.IssuedAtUtc,
        o.ToLocationNo AS FgLocationNo,
        SUM(l.Quantity-l.ReturnedQty) OVER(PARTITION BY l.SiteCode,l.PartNo,l.MaterialLotId,o.ToLocationNo
                             ORDER BY l.IssuedAtUtc,l.IssueLineId ROWS UNBOUNDED PRECEDING)-(l.Quantity-l.ReturnedQty) AS PriorIssuedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l
 JOIN MES.FVN_CustomerOrderPartIfsMoveOutbox o ON o.IssueLineId=l.IssueLineId AND o.Direction='ISSUE'
 WHERE l.Quantity-l.ReturnedQty>0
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
       ISNULL(t.ReceivedQty,0) AS ReceivedQty,
       ISNULL(t.ReturnedQty,0) AS ReturnedQty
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
CREATE VIEW MES.vw_FVN_CustomerOrderPartReceiveWorklist
AS
SELECT l.IssueLineId,l.RequestId,q.RequestNo,q.Status AS RequestStatus,l.SiteCode,q.CustomerNo,q.OrderNo,q.CustomerPartNo,
       l.PartNo AS StockPartNo,l.MaterialLotId,l.LotNo,
       l.DestinationSlotId AS FgSlotId,sm.LocationNo AS FgLocationNo,l.FromSlotId AS PartSlotId,
       l.Quantity AS IssuedQty,l.ReturnedQty,l.ReceivedQty,
       l.Quantity-l.ReturnedQty-l.ReceivedQty AS OutstandingQty,
       l.ReceiveStatus,l.IssuedBy,l.IssuedAtUtc
FROM MES.FVN_CustomerOrderPartRequestIssueLine l
JOIN MES.FVN_CustomerOrderPartRequest q ON q.RequestId=l.RequestId
OUTER APPLY
(
 SELECT TOP (1) m.LocationNo FROM dbo.FVN_SlotMesLocation m
 WHERE m.SiteCode=l.SiteCode AND m.SlotId=l.DestinationSlotId AND m.IsPrimary=1 AND m.IsActive=1
) sm
WHERE l.ReceiveStatus NOT IN('RECEIVED','RETURNED')
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('269',N'Customer order PART: return goods in transit from FG to PART and reopen the request');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269';
-- Hàng đang chờ kho FG nhận (BLOCKED) theo Site.
SELECT SiteCode,COUNT(*) AS PendingLines,SUM(OutstandingQty) AS OutstandingQty FROM MES.vw_FVN_CustomerOrderPartReceiveWorklist GROUP BY SiteCode;
GO