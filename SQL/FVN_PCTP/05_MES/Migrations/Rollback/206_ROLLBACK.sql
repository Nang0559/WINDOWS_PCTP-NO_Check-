/*
 Rollback of migration 206. Restores the 204/205 definitions of the stocktake procedures and the summary view, removes the ledger trigger
 and the objects added by 206. Data tables (MES.FVN_StocktakeFreeze / FVN_StocktakePolicy / FVN_StocktakeImportBatch), the extra columns on
 MES.FVN_StocktakeLine and the widened event CHECK are kept so history is not lost. SEC function rows are left in place.
 Run in FVN_PCTP. NOT EXECUTED: test on a disposable copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58560,N'Rollback 206 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206') THROW 58561,N'Migration 206 chưa được áp dụng.',1;
GO
IF OBJECT_ID(N'MES.TR_FVN_InventoryTransaction_StocktakeFreeze',N'TR') IS NOT NULL DROP TRIGGER MES.TR_FVN_InventoryTransaction_StocktakeFreeze;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Create
 @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int=NULL,@ActorCode nvarchar(100),@StocktakeId bigint OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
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
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetCount
 @StocktakeId bigint,@StocktakeLineId bigint,@CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @PreviousQty decimal(19,6);
 IF @CountedQty<0 OR @CountedQty IS NULL THROW 58420,N'Số lượng kiểm đếm phải >= 0.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58421,N'ActorCode là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
  BEGIN ROLLBACK TRANSACTION; THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1; END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId AND InventoryTransactionId IS NULL)
  BEGIN ROLLBACK TRANSACTION; THROW 58423,N'Dòng kiểm kê không tồn tại hoặc đã được ghi sổ.',1; END;
 SELECT @PreviousQty=CountedQty FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK)
 WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId;
 UPDATE MES.FVN_StocktakeLine SET CountedQty=@CountedQty,CountedBy=LTRIM(RTRIM(@ActorCode)),CountedAtUtc=SYSUTCDATETIME()
 WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
 VALUES(@StocktakeId,@StocktakeLineId,'COUNTED',LTRIM(RTRIM(@ActorCode)),@PreviousQty,@CountedQty,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reopen
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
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
ALTER PROCEDURE MES.usp_FVN_Stocktake_Cancel
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58460,N'Lý do huỷ là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status IN('COUNTING','REJECTED','SUBMITTED'))
  BEGIN ROLLBACK TRANSACTION; THROW 58461,N'Không thể huỷ đợt đã duyệt/ghi sổ.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='CANCELLED',CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,CancelReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'CANCELLED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Submit
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @DriftCount int,@Msg nvarchar(400);
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
  BEGIN ROLLBACK TRANSACTION; THROW 58430,N'Đợt kiểm kê không ở trạng thái COUNTING.',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
  BEGIN ROLLBACK TRANSACTION; THROW 58431,N'Còn dòng chưa kiểm đếm.',1; END;
 SELECT @DriftCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineDrift WHERE StocktakeId=@StocktakeId AND DriftQty<>0;
 IF @DriftCount>0
 BEGIN
  ROLLBACK TRANSACTION;
  SET @Msg=N'Tồn MES đã thay đổi so với snapshot ở '+CONVERT(nvarchar(20),@DriftCount)+N' dòng. Bấm "Đồng bộ lại tồn" rồi đếm lại các dòng đó trước khi nộp.';
  THROW 58432,@Msg,1;
 END;
 UPDATE MES.FVN_StocktakeHeader SET Status='SUBMITTED',SubmittedAtUtc=SYSUTCDATETIME(),SubmittedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'SUBMITTED',@ActorCode);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reject
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58440,N'Lý do từ chối là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58444,N'ActorCode là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='SUBMITTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58441,N'Chỉ được từ chối đợt đã SUBMITTED.',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED') AND ActorCode=@ActorCode)
  BEGIN ROLLBACK TRANSACTION; THROW 58445,N'Người từ chối phải khác người tạo, người đếm và người nộp đợt kiểm kê.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='REJECTED',RejectedAtUtc=SYSUTCDATETIME(),RejectedBy=@ActorCode,RejectionReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REJECTED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Rebase
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000),@RebasedLineCount int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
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
ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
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
   OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED') AND ActorCode=@ActorCode)
   THROW 58453,N'Người duyệt phải khác người đã kiểm đếm (four-eyes).',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
   THROW 58456,N'Người duyệt phải khác người tạo và người nộp đợt kiểm kê.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58454,N'Còn dòng chưa kiểm đếm.',1;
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
ALTER VIEW MES.vw_FVN_StocktakeSummary
AS
SELECT h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name AS WarehouseName,
 h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc,
 COUNT(l.StocktakeLineId) AS LineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL THEN 1 ELSE 0 END) AS CountedLineCount,
 SUM(CASE WHEN l.StocktakeLineId IS NOT NULL AND l.CountedQty IS NULL THEN 1 ELSE 0 END) AS PendingLineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty<>0 THEN 1 ELSE 0 END) AS VarianceLineCount
FROM MES.FVN_StocktakeHeader h
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=h.SiteCode AND w.WarehouseId=h.WarehouseId
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
GROUP BY h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name,h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,
 h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_SetPolicy',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_SetPolicy;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_SetVarianceReason',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_SetVarianceReason;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ConfirmMatch',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_ConfirmMatch;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ImportCounts',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_ImportCounts;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Unfreeze',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_Unfreeze;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Freeze',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_Freeze;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ApplyCounts',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_ApplyCounts;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_RequireFreeze',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_RequireFreeze;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_DemandAccessById',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_DemandAccessById;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_DemandAccess',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Stocktake_DemandAccess;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeLineControl',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_StocktakeLineControl;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeFrozenLocation',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_StocktakeFrozenLocation;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_ResolveActor',N'FN') IS NOT NULL DROP FUNCTION MES.fn_FVN_Stocktake_ResolveActor;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_HasPermission',N'FN') IS NOT NULL DROP FUNCTION MES.fn_FVN_Stocktake_HasPermission;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_HasDataScope',N'FN') IS NOT NULL DROP FUNCTION MES.fn_FVN_Stocktake_HasDataScope;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_EffectiveScope',N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_Stocktake_EffectiveScope;
GO
IF OBJECT_ID(N'MES.fn_FVN_StocktakePolicy',N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_StocktakePolicy;
GO
IF TYPE_ID(N'MES.FVN_StocktakeCountImportRow') IS NOT NULL DROP TYPE MES.FVN_StocktakeCountImportRow;
GO
IF TYPE_ID(N'MES.FVN_StocktakeLineIdList') IS NOT NULL DROP TYPE MES.FVN_StocktakeLineIdList;
GO
IF TYPE_ID(N'MES.FVN_StocktakeLineReason') IS NOT NULL DROP TYPE MES.FVN_StocktakeLineReason;
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='206';
GO
SELECT N'206 rolled back' AS Result;
GO
