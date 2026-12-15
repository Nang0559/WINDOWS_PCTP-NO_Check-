/*
 Migration 205: stocktake hardening (follow-up to 204).
 - Snapshot drift guard: ApproveAndPost refuses to post when the ledger moved after the snapshot; Submit refuses too.
   New MES.usp_FVN_Stocktake_Rebase refreshes drifted lines (and picks up stock that appeared) in a COUNTING stocktake and clears their counts.
 - Unexpected stock: MES.usp_FVN_Stocktake_AddLine adds a counted line for a lot/location that was not in the snapshot (flag IsUnexpected).
 - Four-eyes: approver and rejecter must not be creator, submitter, or have counted / added lines at any time (event history, not only last CountedBy).
 Prerequisite: 204. SQL Server 2016 RTM, compatibility level 130. No CREATE OR ALTER.
 Not a global freeze: movements are not blocked during counting; drift is detected and forces a recount instead.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58470,N'Migration 205 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204') THROW 58471,N'Cần migration 204.',1;
IF OBJECT_ID(N'MES.FVN_StocktakeLine',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_StocktakeEvent',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_StocktakeHeader',N'U') IS NULL
 THROW 58477,N'Thiếu bảng kiểm kê của migration 204.',1;
GO
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'IsUnexpected') IS NULL
 ALTER TABLE MES.FVN_StocktakeLine ADD IsUnexpected bit NOT NULL CONSTRAINT DF_FVN_StocktakeLine_Unexpected DEFAULT(0);
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_StocktakeEvent_Type' AND parent_object_id=OBJECT_ID(N'MES.FVN_StocktakeEvent') AND definition LIKE N'%LINE_ADDED%')
BEGIN
 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_StocktakeEvent_Type' AND parent_object_id=OBJECT_ID(N'MES.FVN_StocktakeEvent'))
  ALTER TABLE MES.FVN_StocktakeEvent DROP CONSTRAINT CK_FVN_StocktakeEvent_Type;
 ALTER TABLE MES.FVN_StocktakeEvent ADD CONSTRAINT CK_FVN_StocktakeEvent_Type
  CHECK(EventType IN('CREATED','COUNTED','SUBMITTED','REJECTED','REOPENED','APPROVED','POSTED','CANCELLED','REBASED','LINE_ADDED'));
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeLineDrift',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeLineDrift AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_StocktakeLineDrift
AS
SELECT l.StocktakeId,l.StocktakeLineId,l.SiteCode,l.LocationNo,l.PartNo,l.MaterialLotId,l.LotNo,l.StockState,
 l.ExpectedQty,l.ReservedQty,
 ISNULL(cur.OnHandQty,0) AS CurrentOnHandQty,
 ISNULL(cur.ReservedQty,0) AS CurrentReservedQty,
 ISNULL(cur.OnHandQty,0)-l.ExpectedQty AS DriftQty
FROM MES.FVN_StocktakeLine l
OUTER APPLY
(
 SELECT SUM(b.OnHandQty) AS OnHandQty,SUM(b.ReservedQty) AS ReservedQty
 FROM MES.FVN_InventoryBalance b
 WHERE b.SiteCode=l.SiteCode AND b.LocationNo=l.LocationNo AND b.PartNo=l.PartNo
  AND b.MaterialLotId=l.MaterialLotId AND b.StockState=l.StockState
) cur
WHERE l.InventoryTransactionId IS NULL;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Submit',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Submit AS RETURN 0;');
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
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Reject',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Reject AS RETURN 0;');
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
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Rebase',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Rebase AS RETURN 0;');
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
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_AddLine',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_AddLine AS RETURN 0;');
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
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ApproveAndPost',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost AS RETURN 0;');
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='205')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('205',N'MES stocktake hardening: drift guard, unexpected lines, four-eyes');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='205';
GO
