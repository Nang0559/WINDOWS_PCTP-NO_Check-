/* 425 (bản 2) - so người theo tài khoản. Chạy trong MỘT transaction: lỗi ở bất kỳ đối tượng nào thì không đổi gì.
   CHƯA chạy trên SQL Server. Rollback: Rollback/425_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66250,N'Migration 425 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='425' AND MigrationName<>N'Stocktake role separation by account, not actor string') THROW 66251,N'Số 425 đã dùng cho việc khác.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('206','208'))<>2 THROW 66252,N'Cần 206 và 208 trước 425.',1;
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_ResolveActor') IS NULL THROW 66253,N'Thiếu MES.fn_FVN_Stocktake_ResolveActor.',1;
BEGIN TRANSACTION;
/* Stub trả 1 (chặn hết): không bao giờ để lại hàm cho qua. */
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_IsSameActor',N'FN') IS NULL
 EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_IsSameActor(@StoredActor nvarchar(100),@ActorCode nvarchar(100)) RETURNS bit AS BEGIN RETURN 1; END;');
EXEC(N'ALTER FUNCTION MES.fn_FVN_Stocktake_IsSameActor(@StoredActor nvarchar(100),@ActorCode nvarchar(100))
RETURNS bit
AS
BEGIN
 /* Cùng người nếu trùng chuỗi, hoặc chuỗi đã lưu là EmployeeCode / UserName của tài khoản đang thao tác
    (tài khoản được gán EmployeeCode giữa đợt thì ActorCode đổi từ UserName sang EmployeeCode). */
 DECLARE @Stored nvarchar(100)=LTRIM(RTRIM(ISNULL(@StoredActor,N''''))),@Id bigint;
 IF @Stored=N'''' RETURN 0;
 IF @Stored=LTRIM(RTRIM(@ActorCode)) RETURN 1;
 SET @Id=MES.fn_FVN_Stocktake_ResolveActor(@ActorCode);
 IF EXISTS(SELECT 1 FROM SEC.UserAccount WHERE UserId=@Id
           AND (LTRIM(RTRIM(EmployeeCode))=@Stored OR UserNameNormalized=UPPER(@Stored)))
  RETURN 1;
 RETURN 0;
END;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'''')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,''WAREHOUSE.STOCK_ADJUST'',''APPROVE'';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 58450,N''ActorCode là bắt buộc.'',1;
 DECLARE @Site nvarchar(30),@No nvarchar(80),@Status varchar(16),@Txn bigint,@LineId bigint,@Delta decimal(19,6),
  @Part nvarchar(100),@LotId bigint,@Slot int,@State varchar(16),@Qty decimal(19,6),@LineNo int,@Type varchar(20),
  @Idem nvarchar(180),@FromSlot int,@ToSlot int,@FromState varchar(16),@ToState varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Site=SiteCode,@No=StocktakeNo,@Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Site IS NULL THROW 58451,N''Đợt kiểm kê không tồn tại.'',1;
  IF @Status<>''SUBMITTED'' THROW 58452,N''Đợt kiểm kê phải ở trạng thái SUBMITTED.'',1;
  -- Four-eyes: the approver must not have created, counted (at any time, not only the last CountedBy), added lines to, or submitted this stocktake.
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND MES.fn_FVN_Stocktake_IsSameActor(CountedBy,@ActorCode)=1)
   OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN(''COUNTED'',''LINE_ADDED'',''CONFIRMED_MATCH'',''IMPORTED'') AND MES.fn_FVN_Stocktake_IsSameActor(ActorCode,@ActorCode)=1)
   THROW 58453,N''Người duyệt phải khác người đã kiểm đếm (four-eyes).'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (MES.fn_FVN_Stocktake_IsSameActor(CreatedBy,@ActorCode)=1 OR MES.fn_FVN_Stocktake_IsSameActor(SubmittedBy,@ActorCode)=1))
   THROW 58456,N''Người duyệt phải khác người tạo và người nộp đợt kiểm kê.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58454,N''Còn dòng chưa kiểm đếm.'',1;
  -- Policy gates (206). The freeze row is locked here until commit: no ledger movement can slip in between the drift check and the posting,
  -- and Unfreeze cannot run meanwhile. With RequireFreeze=0 in the policy this lock is skipped and the old drift-only protection remains.
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,1;
  DECLARE @RecountCount int,@ReasonMissing int,@PolicyMsg nvarchar(400);
  SELECT @RecountCount=SUM(CASE WHEN RecountRequired=1 THEN 1 ELSE 0 END),@ReasonMissing=SUM(CASE WHEN ReasonMissing=1 THEN 1 ELSE 0 END)
  FROM MES.vw_FVN_StocktakeLineControl WHERE StocktakeId=@StocktakeId;
  IF ISNULL(@RecountCount,0)>0
  BEGIN
   SET @PolicyMsg=N''Còn ''+CONVERT(nvarchar(20),@RecountCount)+N'' dòng phải đếm lại (lệch vượt ngưỡng). Từ chối / mở lại đợt để đếm lại.'';
   THROW 58510,@PolicyMsg,1;
  END;
  IF ISNULL(@ReasonMissing,0)>0
  BEGIN
   SET @PolicyMsg=N''Còn ''+CONVERT(nvarchar(20),@ReasonMissing)+N'' dòng lệch chưa có lý do. Ghi lý do chênh lệch trước khi duyệt.'';
   THROW 58520,@PolicyMsg,1;
  END;
  -- The adjustment is Counted-Expected, so it is only valid while the ledger still equals the snapshot (Expected).
  -- If stock moved after the snapshot, refuse to post; the stocktake must be rejected/reopened, rebased and recounted.
  DECLARE @DriftCount int,@DriftMsg nvarchar(400);
  SELECT @DriftCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineDrift WHERE StocktakeId=@StocktakeId AND DriftQty<>0;
  IF @DriftCount>0
  BEGIN
   SET @DriftMsg=N''Tồn MES đã thay đổi so với snapshot ở ''+CONVERT(nvarchar(20),@DriftCount)+N'' dòng. Từ chối/mở lại đợt, bấm "Đồng bộ lại tồn" rồi đếm lại.'';
   THROW 58457,@DriftMsg,1;
  END;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine l JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
            WHERE l.StocktakeId=@StocktakeId AND l.CountedQty<d.CurrentReservedQty)
   THROW 58455,N''Số đếm thấp hơn lượng đã reserve hiện tại. Phải xử lý reservation trước khi điều chỉnh giảm.'',1;
  UPDATE MES.FVN_StocktakeHeader SET Status=''APPROVED'',ApprovedAtUtc=SYSUTCDATETIME(),ApprovedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,''APPROVED'',@ActorCode);

  DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
   SELECT StocktakeLineId,PartNo,MaterialLotId,PostingSlotId,StockState,VarianceQty
   FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND VarianceQty<>0 ORDER BY StocktakeLineId;
  OPEN cur;
  FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  WHILE @@FETCH_STATUS=0
  BEGIN
   SET @Qty=ABS(@Delta); SET @Txn=NULL;
   SET @Type=CASE WHEN @Delta>0 THEN ''ADJUST_IN'' ELSE ''ADJUST_OUT'' END;
   SET @LineNo=CONVERT(int,@LineId % 2147483647);
   SET @Idem=N''STOCKTAKE:''+@Site+N'':''+CONVERT(nvarchar(20),@StocktakeId)+N'':''+CONVERT(nvarchar(20),@LineId);
   -- T-SQL does not allow expressions (CASE) as EXEC arguments; resolve them into variables first.
   SET @FromSlot=CASE WHEN @Delta<0 THEN @Slot ELSE NULL END;
   SET @ToSlot=CASE WHEN @Delta>0 THEN @Slot ELSE NULL END;
   SET @FromState=CASE WHEN @Delta<0 THEN @State ELSE NULL END;
   SET @ToState=CASE WHEN @Delta>0 THEN @State ELSE NULL END;
   EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@LotId,@MovementType=@Type,@Quantity=@Qty,
    @ReferenceType=''STOCKTAKE'',@IdempotencyKey=@Idem,
    @ActorCode=@ActorCode,@InventoryTransactionId=@Txn OUTPUT,
    @FromSlotId=@FromSlot,
    @ToSlotId=@ToSlot,
    @FromStockState=@FromState,
    @ToStockState=@ToState,
    @ReferenceNo=@No,@ReferenceLineNo=@LineNo,@TransactionAtUtc=NULL;
   UPDATE MES.FVN_StocktakeLine SET InventoryTransactionId=@Txn WHERE StocktakeLineId=@LineId;
   INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason,InventoryTransactionId)
   VALUES(@StocktakeId,@LineId,''POSTED'',@ActorCode,N''Approved stocktake variance ''+CONVERT(nvarchar(60),@Delta),@Txn);
   FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  END;
  CLOSE cur; DEALLOCATE cur;
  UPDATE MES.FVN_StocktakeHeader SET Status=''POSTED'',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;
  -- Đợt đã ghi sổ không còn lý do giữ khoá: mở kho trong CÙNG transaction để không bao giờ có trạng thái POSTED + kho còn đóng
  -- (trigger chỉ cho giao dịch của đợt APPROVED đi qua nên nếu quên mở kho thì mọi nhập / xuất / di chuyển tại Location đó bị chặn bằng lỗi 58500).
  UPDATE MES.FVN_StocktakeFreeze SET UnfrozenAtUtc=SYSUTCDATETIME(),UnfrozenBy=@ActorCode,UnfreezeReason=N''Tự mở kho sau ghi sổ kiểm kê''
  WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
  IF @@ROWCOUNT>0
   INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,''UNFROZEN'',@ActorCode,N''Tự mở kho sau ghi sổ kiểm kê'');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF CURSOR_STATUS(''local'',''cur'')>=0 CLOSE cur;
  IF CURSOR_STATUS(''local'',''cur'')>-3 DEALLOCATE cur;
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_Reject
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'''')));   -- so sánh four-eyes / người tạo / người đếm phải dùng giá trị đã trim
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,''WAREHOUSE.STOCK_ADJUST'',''APPROVE'';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'''') IS NULL THROW 58440,N''Lý do từ chối là bắt buộc.'',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 58444,N''ActorCode là bắt buộc.'',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status=''SUBMITTED'')
  BEGIN ROLLBACK TRANSACTION; THROW 58441,N''Chỉ được từ chối đợt đã SUBMITTED.'',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (MES.fn_FVN_Stocktake_IsSameActor(CreatedBy,@ActorCode)=1 OR MES.fn_FVN_Stocktake_IsSameActor(SubmittedBy,@ActorCode)=1))
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND MES.fn_FVN_Stocktake_IsSameActor(CountedBy,@ActorCode)=1)
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN(''COUNTED'',''LINE_ADDED'',''CONFIRMED_MATCH'',''IMPORTED'') AND MES.fn_FVN_Stocktake_IsSameActor(ActorCode,@ActorCode)=1)
  BEGIN ROLLBACK TRANSACTION; THROW 58445,N''Người từ chối phải khác người tạo, người đếm và người nộp đợt kiểm kê.'',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status=''REJECTED'',RejectedAtUtc=SYSUTCDATETIME(),RejectedBy=@ActorCode,RejectionReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,''REJECTED'',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_Stocktake_ApplyCounts
 @StocktakeId bigint,@ActorCode nvarchar(100),@EventType varchar(20),@Reason nvarchar(1000)=NULL,@Applied int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 -- Caller owns the transaction and creates:
 --   #CountInput(StocktakeLineId bigint PRIMARY KEY, Qty decimal(19,6) NOT NULL, Note nvarchar(1000) NULL)
 --   #CountRejected(StocktakeLineId bigint NOT NULL, ErrorCode int NOT NULL, Message nvarchar(400) NOT NULL)
 -- Two-pass rule: the first count that exceeds the policy threshold must be repeated, by another person when the policy says so.
 DECLARE @Site nvarchar(30),@Area varchar(8),@DiffPerson bit;
 SELECT @Site=SiteCode,@Area=AreaCode FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId;
 SELECT @DiffPerson=p.RecountByDifferentPerson FROM MES.fn_FVN_StocktakePolicy(@Site,@Area) p;
 CREATE TABLE #Apply(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,PrevQty decimal(19,6) NULL,PrevBy nvarchar(100) NULL,
  PrevPass int NOT NULL,NeedsRecount bit NOT NULL,NewPass tinyint NOT NULL,Note nvarchar(1000) NULL);
 INSERT #Apply(StocktakeLineId,Qty,PrevQty,PrevBy,PrevPass,NeedsRecount,NewPass,Note)
 SELECT i.StocktakeLineId,i.Qty,l.CountedQty,l.CountedBy,c.EffCountPass,c.RecountRequired,0,i.Note
 FROM #CountInput i
 JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=i.StocktakeLineId AND l.StocktakeId=@StocktakeId
 JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId;

 INSERT #CountRejected(StocktakeLineId,ErrorCode,Message)
 SELECT a.StocktakeLineId,58511,N''Dòng này phải đếm lại và người đếm lại phải khác người đếm lần đầu.''
 FROM #Apply a WHERE a.NeedsRecount=1 AND @DiffPerson=1 AND MES.fn_FVN_Stocktake_IsSameActor(a.PrevBy,@ActorCode)=1;
 DELETE a FROM #Apply a WHERE EXISTS(SELECT 1 FROM #CountRejected r WHERE r.StocktakeLineId=a.StocktakeLineId);

 UPDATE #Apply SET NewPass=CASE WHEN NeedsRecount=1 THEN 2 WHEN PrevPass>=2 THEN PrevPass ELSE 1 END;

 UPDATE l SET CountedQty=a.Qty,CountedBy=@ActorCode,CountedAtUtc=SYSUTCDATETIME(),CountPass=a.NewPass,
  FirstCountedQty=CASE WHEN a.NewPass=1 THEN a.Qty ELSE ISNULL(l.FirstCountedQty,a.PrevQty) END,
  FirstCountedBy=CASE WHEN a.NewPass=1 THEN @ActorCode ELSE ISNULL(l.FirstCountedBy,a.PrevBy) END,
  -- A reason belongs to a specific count: drop it when the counted quantity changes.
  VarianceReason=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReason ELSE NULL END,
  VarianceReasonBy=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReasonBy ELSE NULL END,
  VarianceReasonAtUtc=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReasonAtUtc ELSE NULL END
 FROM MES.FVN_StocktakeLine l JOIN #Apply a ON a.StocktakeLineId=l.StocktakeLineId;
 SET @Applied=@@ROWCOUNT;

 INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
 SELECT @StocktakeId,a.StocktakeLineId,@EventType,@ActorCode,a.PrevQty,a.Qty,
  LEFT(CASE WHEN a.NeedsRecount=1 THEN N''[RECOUNT] '' ELSE N'''' END+ISNULL(NULLIF(a.Note,N''''),ISNULL(@Reason,N'''')),1000)
 FROM #Apply a;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='425')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('425',N'Stocktake role separation by account, not actor string');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
