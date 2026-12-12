/*
 Migration 208: stocktake review fixes (follow-up of 204-207).
 1. Đóng kho tự mở: ApproveAndPost (-> POSTED) và Cancel (-> CANCELLED) nhả MES.FVN_StocktakeFreeze trong CÙNG transaction và ghi event UNFROZEN
    ("Tự mở kho ..."). Trước đây chỉ nút "Mở kho" nhả khoá, quên bấm thì trigger TR_FVN_InventoryTransaction_StocktakeFreeze chặn mọi nhập / xuất /
    di chuyển tại các Location đó (lỗi 58500). Dữ liệu cũ: đợt đã POSTED / CANCELLED mà kho còn đóng được nhả luôn trong migration này (UnfrozenBy='MIGRATION 208').
 2. @ActorCode được trim ở ApproveAndPost, Reject, Reopen, Cancel, Create, Rebase, AddLine (SetCount / Submit / Freeze ... đã trim). Trước đây một ActorCode có
    khoảng trắng đầu / cuối không khớp CountedBy / CreatedBy / SubmittedBy nên lọt kiểm tra four-eyes.
 3. Cancel: đợt SUBMITTED chỉ huỷ được bởi người có APPROVE (như Reject); COUNTING / REJECTED vẫn EDIT.
 4. Đếm mù phía SQL: proc mới MES.usp_FVN_Stocktake_ListLines. Tồn hệ thống (Expected / Variance / tồn hiện tại / drift / %) chỉ được trả cho ActorCode có
    STOCK_ADJUST.APPROVE trong phạm vi đợt và khi người gọi yêu cầu; người đếm không còn nhận các số này trong gói dữ liệu. ỨNG DỤNG CẦN 208 (RequiredMigration).
 5. Ngưỡng đếm lại nhất quán: ngưỡng % và ngưỡng số lượng đều là "vượt" (>). Trước đây số lượng dùng >=. Dòng đúng bằng ngưỡng số lượng không còn bị bắt đếm lại.
 Prerequisites: 204-207, schema SEC. SQL Server 2016 RTM, compat 130, không dùng cú pháp CREATE-OR-ALTER. NOT EXECUTED: viết từ review mã, chạy trên bản sao FVN_PCTP trước.
 Giới hạn không đổi: @ActorCode do client gửi (một SQL login), kiểm quyền SQL chứng minh tài khoản được nêu có quyền, không chứng minh người gọi là tài khoản đó.
 Rollback: Rollback/208_ROLLBACK.sql (trả lại định nghĩa 206/207; các khoá đã nhả ở bước dữ liệu KHÔNG được đóng lại).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58660,N'Migration 208 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='207') THROW 58661,N'Cần migration 207.',1;
IF OBJECT_ID(N'SEC.UserAccount',N'U') IS NULL OR OBJECT_ID(N'SEC.UserRole',N'U') IS NULL OR OBJECT_ID(N'SEC.Role',N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NULL OR OBJECT_ID(N'SEC.RoleDataScope',N'U') IS NULL OR OBJECT_ID(N'SEC.UserDataScope',N'U') IS NULL OR OBJECT_ID(N'SEC.UserFunctionOverride',N'U') IS NULL OR OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NULL OR OBJECT_ID(N'SEC.ActionCatalog',N'U') IS NULL
 THROW 58662,N'Thiếu bảng SEC cần cho kiểm quyền phía SQL (UserAccount, UserRole, Role, RoleFunctionPermission, RoleDataScope, UserDataScope, UserFunctionOverride, FunctionCatalog, ActionCatalog).',1;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58450,N'ActorCode là bắt buộc.',1;
 DECLARE @Site nvarchar(30),@No nvarchar(80),@Status varchar(16),@Txn bigint,@LineId bigint,@Delta decimal(19,6),
  @Part nvarchar(100),@LotId bigint,@Slot int,@State varchar(16),@Qty decimal(19,6),@LineNo int,@Type varchar(20),
  @Idem nvarchar(180),@FromSlot int,@ToSlot int,@FromState varchar(16),@ToState varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Site=SiteCode,@No=StocktakeNo,@Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Site IS NULL THROW 58451,N'Đợt kiểm kê không tồn tại.',1;
  IF @Status<>'SUBMITTED' THROW 58452,N'Đợt kiểm kê phải ở trạng thái SUBMITTED.',1;
  -- Four-eyes: the approver must not have created, counted (at any time, not only the last CountedBy), added lines to, or submitted this stocktake.
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
   OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED','CONFIRMED_MATCH','IMPORTED') AND ActorCode=@ActorCode)
   THROW 58453,N'Người duyệt phải khác người đã kiểm đếm (four-eyes).',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
   THROW 58456,N'Người duyệt phải khác người tạo và người nộp đợt kiểm kê.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58454,N'Còn dòng chưa kiểm đếm.',1;
  -- Policy gates (206). The freeze row is locked here until commit: no ledger movement can slip in between the drift check and the posting,
  -- and Unfreeze cannot run meanwhile. With RequireFreeze=0 in the policy this lock is skipped and the old drift-only protection remains.
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,1;
  DECLARE @RecountCount int,@ReasonMissing int,@PolicyMsg nvarchar(400);
  SELECT @RecountCount=SUM(CASE WHEN RecountRequired=1 THEN 1 ELSE 0 END),@ReasonMissing=SUM(CASE WHEN ReasonMissing=1 THEN 1 ELSE 0 END)
  FROM MES.vw_FVN_StocktakeLineControl WHERE StocktakeId=@StocktakeId;
  IF ISNULL(@RecountCount,0)>0
  BEGIN
   SET @PolicyMsg=N'Còn '+CONVERT(nvarchar(20),@RecountCount)+N' dòng phải đếm lại (lệch vượt ngưỡng). Từ chối / mở lại đợt để đếm lại.';
   THROW 58510,@PolicyMsg,1;
  END;
  IF ISNULL(@ReasonMissing,0)>0
  BEGIN
   SET @PolicyMsg=N'Còn '+CONVERT(nvarchar(20),@ReasonMissing)+N' dòng lệch chưa có lý do. Ghi lý do chênh lệch trước khi duyệt.';
   THROW 58520,@PolicyMsg,1;
  END;
  -- The adjustment is Counted-Expected, so it is only valid while the ledger still equals the snapshot (Expected).
  -- If stock moved after the snapshot, refuse to post; the stocktake must be rejected/reopened, rebased and recounted.
  DECLARE @DriftCount int,@DriftMsg nvarchar(400);
  SELECT @DriftCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineDrift WHERE StocktakeId=@StocktakeId AND DriftQty<>0;
  IF @DriftCount>0
  BEGIN
   SET @DriftMsg=N'Tồn MES đã thay đổi so với snapshot ở '+CONVERT(nvarchar(20),@DriftCount)+N' dòng. Từ chối/mở lại đợt, bấm "Đồng bộ lại tồn" rồi đếm lại.';
   THROW 58457,@DriftMsg,1;
  END;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine l JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
            WHERE l.StocktakeId=@StocktakeId AND l.CountedQty<d.CurrentReservedQty)
   THROW 58455,N'Số đếm thấp hơn lượng đã reserve hiện tại. Phải xử lý reservation trước khi điều chỉnh giảm.',1;
  UPDATE MES.FVN_StocktakeHeader SET Status='APPROVED',ApprovedAtUtc=SYSUTCDATETIME(),ApprovedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'APPROVED',@ActorCode);

  DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
   SELECT StocktakeLineId,PartNo,MaterialLotId,PostingSlotId,StockState,VarianceQty
   FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND VarianceQty<>0 ORDER BY StocktakeLineId;
  OPEN cur;
  FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  WHILE @@FETCH_STATUS=0
  BEGIN
   SET @Qty=ABS(@Delta); SET @Txn=NULL;
   SET @Type=CASE WHEN @Delta>0 THEN 'ADJUST_IN' ELSE 'ADJUST_OUT' END;
   SET @LineNo=CONVERT(int,@LineId % 2147483647);
   SET @Idem=N'STOCKTAKE:'+@Site+N':'+CONVERT(nvarchar(20),@StocktakeId)+N':'+CONVERT(nvarchar(20),@LineId);
   -- T-SQL does not allow expressions (CASE) as EXEC arguments; resolve them into variables first.
   SET @FromSlot=CASE WHEN @Delta<0 THEN @Slot ELSE NULL END;
   SET @ToSlot=CASE WHEN @Delta>0 THEN @Slot ELSE NULL END;
   SET @FromState=CASE WHEN @Delta<0 THEN @State ELSE NULL END;
   SET @ToState=CASE WHEN @Delta>0 THEN @State ELSE NULL END;
   EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@LotId,@MovementType=@Type,@Quantity=@Qty,
    @ReferenceType='STOCKTAKE',@IdempotencyKey=@Idem,
    @ActorCode=@ActorCode,@InventoryTransactionId=@Txn OUTPUT,
    @FromSlotId=@FromSlot,
    @ToSlotId=@ToSlot,
    @FromStockState=@FromState,
    @ToStockState=@ToState,
    @ReferenceNo=@No,@ReferenceLineNo=@LineNo,@TransactionAtUtc=NULL;
   UPDATE MES.FVN_StocktakeLine SET InventoryTransactionId=@Txn WHERE StocktakeLineId=@LineId;
   INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason,InventoryTransactionId)
   VALUES(@StocktakeId,@LineId,'POSTED',@ActorCode,N'Approved stocktake variance '+CONVERT(nvarchar(60),@Delta),@Txn);
   FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  END;
  CLOSE cur; DEALLOCATE cur;
  UPDATE MES.FVN_StocktakeHeader SET Status='POSTED',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;
  -- Đợt đã ghi sổ không còn lý do giữ khoá: mở kho trong CÙNG transaction để không bao giờ có trạng thái POSTED + kho còn đóng
  -- (trigger chỉ cho giao dịch của đợt APPROVED đi qua nên nếu quên mở kho thì mọi nhập / xuất / di chuyển tại Location đó bị chặn bằng lỗi 58500).
  UPDATE MES.FVN_StocktakeFreeze SET UnfrozenAtUtc=SYSUTCDATETIME(),UnfrozenBy=@ActorCode,UnfreezeReason=N'Tự mở kho sau ghi sổ kiểm kê'
  WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
  IF @@ROWCOUNT>0
   INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'UNFROZEN',@ActorCode,N'Tự mở kho sau ghi sổ kiểm kê');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF CURSOR_STATUS('local','cur')>=0 CLOSE cur;
  IF CURSOR_STATUS('local','cur')>-3 DEALLOCATE cur;
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Cancel
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58462,N'ActorCode là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58460,N'Lý do huỷ là bắt buộc.',1;
 DECLARE @Status varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Status IS NULL OR @Status NOT IN('COUNTING','REJECTED','SUBMITTED')
   THROW 58461,N'Không thể huỷ đợt đã duyệt/ghi sổ.',1;
  -- Đợt đã nộp là hồ sơ chờ duyệt: huỷ nó là quyết định của người duyệt (cùng quyền APPROVE như Reject), không phải của người đếm chỉ có EDIT.
  IF @Status='SUBMITTED'
   EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
  UPDATE MES.FVN_StocktakeHeader SET Status='CANCELLED',CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,CancelReason=@Reason WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'CANCELLED',@ActorCode,@Reason);
  -- Huỷ đợt cũng phải nhả khoá kho (cùng transaction).
  UPDATE MES.FVN_StocktakeFreeze SET UnfrozenAtUtc=SYSUTCDATETIME(),UnfrozenBy=@ActorCode,UnfreezeReason=LEFT(N'Tự mở kho khi huỷ đợt kiểm kê: '+@Reason,1000)
  WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
  IF @@ROWCOUNT>0
   INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'UNFROZEN',@ActorCode,LEFT(N'Tự mở kho khi huỷ đợt kiểm kê: '+@Reason,1000));
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reject
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58440,N'Lý do từ chối là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58444,N'ActorCode là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='SUBMITTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58441,N'Chỉ được từ chối đợt đã SUBMITTED.',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED','CONFIRMED_MATCH','IMPORTED') AND ActorCode=@ActorCode)
  BEGIN ROLLBACK TRANSACTION; THROW 58445,N'Người từ chối phải khác người tạo, người đếm và người nộp đợt kiểm kê.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='REJECTED',RejectedAtUtc=SYSUTCDATETIME(),RejectedBy=@ActorCode,RejectionReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REJECTED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reopen
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58442,N'Lý do mở lại là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='REJECTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58443,N'Chỉ được mở lại đợt REJECTED.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='COUNTING',SubmittedAtUtc=NULL,SubmittedBy=NULL,RejectedAtUtc=NULL,RejectedBy=NULL,RejectionReason=NULL
 WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REOPENED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Create
 @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int=NULL,@ActorCode nvarchar(100),@StocktakeId bigint OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,''))));
 IF @SiteCode=N'' OR @ActorCode IS NULL OR LTRIM(RTRIM(@ActorCode))=N'' THROW 58410,N'SiteCode và ActorCode là bắt buộc.',1;
 IF @AreaCode NOT IN('PART','WIP','FG') THROW 58411,N'AreaCode chỉ nhận PART, WIP hoặc FG.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 58412,N'Site không hoạt động.',1;
 IF @WarehouseId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId AND IsActive=1 AND AreaCode=@AreaCode)
  THROW 58413,N'Kho không hoạt động hoặc không thuộc Area đã chọn.',1;
 IF @AreaCode IN('PART','WIP') AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode AND IsActive=1)
  THROW 58414,N'Area chưa có Slot vật lý được gán; không thể tạo đợt kiểm kê.',1;
 IF @AreaCode='FG' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND AreaCode='FG' AND IsActive=1)
  THROW 58416,N'Site chưa có Warehouse FG hoạt động.',1;

 EXEC MES.usp_FVN_Stocktake_DemandAccess @ActorCode,'WAREHOUSE.STOCK_ADJUST','CREATE',@SiteCode,@AreaCode,@WarehouseId;
 BEGIN TRY
  BEGIN TRANSACTION;
  -- Serialize creation per Site/Area so two sessions cannot both pass the open-stocktake check.
  DECLARE @LockRes nvarchar(255)=N'STOCKTAKE:'+@SiteCode+N':'+@AreaCode,@LockRc int;
  EXEC @LockRc=sp_getapplock @Resource=@LockRes,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @LockRc<0 THROW 58417,N'Không khoá được Area để tạo đợt kiểm kê, thử lại sau.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader h
   WHERE h.SiteCode=@SiteCode AND h.AreaCode=@AreaCode AND h.Status IN('COUNTING','SUBMITTED','REJECTED','APPROVED')
    AND (@WarehouseId IS NULL OR h.WarehouseId IS NULL OR h.WarehouseId=@WarehouseId))
   THROW 58418,N'Đã có đợt kiểm kê đang mở cho Area/Kho này. Hoàn tất hoặc huỷ trước khi tạo đợt mới.',1;
  DECLARE @Now datetime2(3)=SYSUTCDATETIME(),@No nvarchar(80);
  INSERT MES.FVN_StocktakeHeader(SiteCode,StocktakeNo,AreaCode,WarehouseId,Status,SnapshotAtUtc,CreatedBy)
  VALUES(@SiteCode,N'PENDING',@AreaCode,@WarehouseId,'COUNTING',@Now,LTRIM(RTRIM(@ActorCode)));
  SET @StocktakeId=SCOPE_IDENTITY();
  SET @No=N'KK-'+@SiteCode+N'-'+CONVERT(nvarchar(20),@StocktakeId);
  UPDATE MES.FVN_StocktakeHeader SET StocktakeNo=@No WHERE StocktakeId=@StocktakeId;

  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0);

  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId)
   THROW 58415,N'Không có tồn MES tại các Location đã map của Area/Warehouse. A0 ảo không thuộc kiểm kê vật lý.',1;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
  VALUES(@StocktakeId,'CREATED',LTRIM(RTRIM(@ActorCode)),N'Snapshot canonical MES inventory; A0 virtual slots excluded.');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Rebase
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000),@RebasedLineCount int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58480,N'ActorCode là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58481,N'Lý do đồng bộ lại là bắt buộc.',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@Now datetime2(3)=SYSUTCDATETIME(),@Drifted int,@Added int;
 DECLARE @Drift TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY,PrevCountedQty decimal(19,6) NULL,NewOnHand decimal(19,6) NOT NULL,NewReserved decimal(19,6) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING';
  IF @SiteCode IS NULL THROW 58482,N'Chỉ đồng bộ lại được đợt đang ở trạng thái COUNTING.',1;

  INSERT @Drift(StocktakeLineId,PrevCountedQty,NewOnHand,NewReserved)
  SELECT d.StocktakeLineId,l.CountedQty,d.CurrentOnHandQty,d.CurrentReservedQty
  FROM MES.vw_FVN_StocktakeLineDrift d
  JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=d.StocktakeLineId
  WHERE d.StocktakeId=@StocktakeId AND (d.DriftQty<>0 OR d.CurrentReservedQty<>d.ReservedQty);
  SET @Drifted=@@ROWCOUNT;

  UPDATE l SET ExpectedQty=x.NewOnHand,ReservedQty=x.NewReserved,CountedQty=NULL,CountedBy=NULL,CountedAtUtc=NULL
  FROM MES.FVN_StocktakeLine l JOIN @Drift x ON x.StocktakeLineId=l.StocktakeLineId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  SELECT @StocktakeId,x.StocktakeLineId,'REBASED',LTRIM(RTRIM(@ActorCode)),x.PrevCountedQty,NULL,@Reason FROM @Drift x;

  -- Stock that appeared in the counted locations after the snapshot.
  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0)
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine x WHERE x.StocktakeId=@StocktakeId AND x.LocationNo=b.LocationNo
                  AND x.PartNo=b.PartNo AND x.MaterialLotId=b.MaterialLotId AND x.StockState=b.StockState);
  SET @Added=@@ROWCOUNT;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason)
  SELECT @StocktakeId,l.StocktakeLineId,'REBASED',LTRIM(RTRIM(@ActorCode)),@Reason
  FROM MES.FVN_StocktakeLine l WHERE l.StocktakeId=@StocktakeId AND l.IsUnexpected=0 AND l.CreatedAtUtc>=@Now
   AND NOT EXISTS(SELECT 1 FROM @Drift x WHERE x.StocktakeLineId=l.StocktakeLineId);

  UPDATE MES.FVN_StocktakeHeader SET SnapshotAtUtc=@Now WHERE StocktakeId=@StocktakeId;
  SET @RebasedLineCount=ISNULL(@Drifted,0)+ISNULL(@Added,0);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_AddLine
 @StocktakeId bigint,@LocationNo nvarchar(100),@PartNo nvarchar(100),@LotNo nvarchar(120),@StockState varchar(16),
 @CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000),@StocktakeLineId bigint=NULL OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 SET @LocationNo=LTRIM(RTRIM(ISNULL(@LocationNo,N'')));
 SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
 SET @LotNo=LTRIM(RTRIM(ISNULL(@LotNo,N'')));
 SET @StockState=UPPER(LTRIM(RTRIM(ISNULL(@StockState,''))));
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58470,N'ActorCode là bắt buộc.',1;
 IF @LocationNo=N'' OR @PartNo=N'' OR @LotNo=N'' THROW 58471,N'Location, PartNo và LotNo là bắt buộc.',1;
 IF @CountedQty IS NULL OR @CountedQty<0 THROW 58472,N'Số lượng kiểm đếm phải >= 0.',1;
 IF @StockState NOT IN('AVAILABLE','QUARANTINE','WIP','FG','BLOCKED') THROW 58473,N'StockState không hợp lệ.',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58474,N'Dòng ngoài snapshot bắt buộc có lý do / ghi chú.',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@SlotId int,@LotId bigint,@LotRows int,@OnHand decimal(19,6),@Reserved decimal(19,6);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING';
  IF @SiteCode IS NULL THROW 58475,N'Chỉ thêm dòng khi đợt ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
   THROW 58476,N'PartNo không tồn tại trong IFS.FVN_InventoryPart của Site.',1;
  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  SELECT @SlotId=ls.SlotId FROM LocationSlot ls WHERE ls.rn=1 AND ls.LocationNo=@LocationNo;
  IF @SlotId IS NULL THROW 58478,N'Location không thuộc phạm vi Area/Kho của đợt kiểm kê (hoặc chưa map Slot).',1;
  SELECT @LotRows=COUNT(*),@LotId=MIN(MaterialLotId) FROM MES.FVN_MaterialLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;
  IF @LotRows=0 THROW 58479,N'Lot chưa có trong MES (MaterialLot). Phải nhập/tạo lot trước khi ghi nhận hàng thừa.',1;
  IF @LotRows>1 THROW 58483,N'LotNo trùng nhiều MaterialLot cho PartNo này; không thể tự chọn.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND LocationNo=@LocationNo AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState)
   THROW 58484,N'Dòng đã có trong đợt kiểm kê; dùng "Ghi số đếm" thay vì thêm dòng.',1;
  SELECT @OnHand=ISNULL(SUM(OnHandQty),0),@Reserved=ISNULL(SUM(ReservedQty),0)
  FROM MES.FVN_InventoryBalance WHERE SiteCode=@SiteCode AND LocationNo=@LocationNo AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState;
  IF @CountedQty<@Reserved THROW 58485,N'Số đếm thấp hơn lượng đã reserve hiện tại.',1;
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty,CountedQty,CountedBy,CountedAtUtc,IsUnexpected)
  VALUES(@StocktakeId,@SiteCode,@LocationNo,@SlotId,@PartNo,@LotId,@LotNo,@StockState,@OnHand,@Reserved,@CountedQty,LTRIM(RTRIM(@ActorCode)),SYSUTCDATETIME(),1);
  SET @StocktakeLineId=SCOPE_IDENTITY();
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  VALUES(@StocktakeId,@StocktakeLineId,'LINE_ADDED',LTRIM(RTRIM(@ActorCode)),NULL,@CountedQty,@Reason);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER VIEW MES.vw_FVN_StocktakeLineControl
AS
SELECT l.StocktakeId,l.StocktakeLineId,f.EffPass AS EffCountPass,
 CASE WHEN l.CountedQty IS NULL THEN CAST(NULL AS decimal(19,4))
      WHEN l.ExpectedQty=0 THEN CASE WHEN l.CountedQty=0 THEN CAST(0 AS decimal(19,4)) ELSE CAST(100 AS decimal(19,4)) END
      ELSE CAST(ABS(l.VarianceQty)*100/l.ExpectedQty AS decimal(19,4)) END AS VariancePct,
 CAST(f.Exceeds AS bit) AS ExceedsRecountThreshold,
 -- Recount is owed only after the FIRST count exceeded the threshold; the second count is final.
 CAST(CASE WHEN f.Exceeds=1 AND f.EffPass=1 AND l.InventoryTransactionId IS NULL THEN 1 ELSE 0 END AS bit) AS RecountRequired,
 CAST(f.ReasonReq AS bit) AS ReasonRequired,
 CAST(CASE WHEN f.ReasonReq=1 AND NULLIF(LTRIM(RTRIM(l.VarianceReason)),N'') IS NULL AND l.InventoryTransactionId IS NULL THEN 1 ELSE 0 END AS bit) AS ReasonMissing
FROM MES.FVN_StocktakeLine l
JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=l.StocktakeId
CROSS APPLY MES.fn_FVN_StocktakePolicy(h.SiteCode,h.AreaCode) p
CROSS APPLY
(
 SELECT
  CASE WHEN l.CountedQty IS NULL THEN 0 WHEN l.CountPass=0 THEN 1 ELSE CONVERT(int,l.CountPass) END AS EffPass,
  CASE WHEN l.CountedQty IS NULL OR l.VarianceQty=0 THEN 0
       -- Dòng thêm bằng "Thêm dòng ngoài snapshot" luôn có Expected=0 (lệch 100%): chỉ miễn đếm lại khi chính sách cho phép; lý do vẫn bắt buộc.
       WHEN l.IsUnexpected=1 AND p.ExemptAddedLines=1 THEN 0
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.RecountThresholdPct*l.ExpectedQty THEN 1
       WHEN p.RecountThresholdQty IS NOT NULL AND ABS(l.VarianceQty)>p.RecountThresholdQty THEN 1   -- cùng chiều với ngưỡng %: "vượt" ngưỡng = lớn hơn hẳn
       ELSE 0 END AS Exceeds,
  CASE WHEN l.CountedQty IS NULL OR l.VarianceQty=0 THEN 0
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.ReasonRequiredAbovePct*l.ExpectedQty THEN 1
       ELSE 0 END AS ReasonReq
) f;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ListLines',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ListLines AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ListLines
 @StocktakeId bigint,@ActorCode nvarchar(100)=NULL,@IncludeSystemQty bit=0
AS
BEGIN
 SET NOCOUNT ON;
 -- Đếm mù ở phía SQL: tồn hệ thống (Expected / Variance / tồn hiện tại / drift) CHỈ được trả khi người gọi yêu cầu VÀ ActorCode có
 -- WAREHOUSE.STOCK_ADJUST / APPROVE trong phạm vi đợt. Còn lại các cột này là NULL (drift chỉ còn cờ 0/1 để người đếm biết cần đồng bộ lại).
 -- Giới hạn như mọi kiểm quyền SQL: ActorCode do client gửi; nhưng số liệu không còn nằm sẵn trong gói dữ liệu của người đếm.
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 DECLARE @Reveal bit=0;
 IF @IncludeSystemQty=1 AND @ActorCode<>N''
 BEGIN TRY
  EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
  SET @Reveal=1;
 END TRY
 BEGIN CATCH
  SET @Reveal=0;
 END CATCH;
 SELECT l.StocktakeLineId,l.LocationNo,l.PostingSlotId,l.PartNo,l.LotNo,l.StockState,
  p.UnitMeas AS UomCode,
  CASE WHEN @Reveal=1 THEN l.ExpectedQty END AS ExpectedQty,
  l.ReservedQty,l.CountedQty,
  CASE WHEN @Reveal=1 THEN l.VarianceQty END AS VarianceQty,
  l.CountedBy,l.CountedAtUtc,l.IsUnexpected,
  CASE WHEN @Reveal=1 THEN ISNULL(d.CurrentOnHandQty,l.ExpectedQty) END AS CurrentOnHandQty,
  CASE WHEN @Reveal=1 THEN ISNULL(d.DriftQty,0) WHEN ISNULL(d.DriftQty,0)<>0 THEN 1 ELSE 0 END AS DriftQty,
  ISNULL(d.CurrentReservedQty,l.ReservedQty) AS CurrentReservedQty,l.InventoryTransactionId,
  c.EffCountPass,
  CASE WHEN @Reveal=1 THEN c.VariancePct END AS VariancePct,
  c.RecountRequired,
  CAST(CASE WHEN @Reveal=1 THEN c.ReasonRequired ELSE 0 END AS bit) AS ReasonRequired,
  CAST(CASE WHEN @Reveal=1 THEN c.ReasonMissing ELSE 0 END AS bit) AS ReasonMissing,
  l.VarianceReason
 FROM MES.FVN_StocktakeLine l
 LEFT JOIN IFS.FVN_InventoryPart p ON p.SiteCode=l.SiteCode AND p.PartNo=l.PartNo
 LEFT JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
 LEFT JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId
 WHERE l.StocktakeId=@StocktakeId
 ORDER BY l.LocationNo,l.PartNo,l.LotNo,l.StockState;
END;
GO
/* ---------- Dữ liệu cũ: nhả khoá của đợt đã ghi sổ / huỷ ---------- */
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Released TABLE(StocktakeId bigint NOT NULL PRIMARY KEY,Status varchar(16) NOT NULL);
 UPDATE f SET UnfrozenAtUtc=SYSUTCDATETIME(),UnfrozenBy=N'MIGRATION 208',
  UnfreezeReason=N'Tự mở: đợt đã '+CASE h.Status WHEN 'POSTED' THEN N'ghi sổ' ELSE N'huỷ' END+N' nhưng kho còn đóng (trước migration 208)'
 OUTPUT inserted.StocktakeId,h.Status INTO @Released
 FROM MES.FVN_StocktakeFreeze f JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=f.StocktakeId
 WHERE f.UnfrozenAtUtc IS NULL AND h.Status IN('POSTED','CANCELLED');
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
 SELECT r.StocktakeId,'UNFROZEN',N'MIGRATION 208',N'Tự mở kho: đợt đã '+CASE r.Status WHEN 'POSTED' THEN N'ghi sổ' ELSE N'huỷ' END+N' nhưng kho còn đóng (trước migration 208)'
 FROM @Released r;
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='208')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('208',N'MES stocktake review: auto-unfreeze on post/cancel, ActorCode trim, cancel needs APPROVE when submitted, SQL blind ListLines, consistent thresholds');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='208';
GO
