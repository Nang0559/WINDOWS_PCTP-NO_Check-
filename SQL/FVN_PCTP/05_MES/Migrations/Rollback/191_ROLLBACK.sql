/*
 Rollback of migration 191. Restores usp_FVN_ComponentDemandReview_Open to the 187 body (no VirtualParentPartNos column).
 The C# dialog tolerates the missing column. Run in FVN_PCTP. NOT EXECUTED: test on a disposable copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 51910, 'Rollback 191 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '191') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC(N'
 ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Open
  @SiteCode nvarchar(30),@ProductionPlanLineId bigint,@ActorCode nvarchar(100),@NeededAtUtc datetime2(0)=NULL,@Note nvarchar(500)=NULL
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR @ProductionPlanLineId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
   THROW 58720,''Plan line and actor are required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @DemandId bigint,@ReviewId bigint,@ReviewNo int;
   SELECT @DemandId=ComponentDemandId FROM MES.FVN_ComponentDemandHeader WITH(UPDLOCK,HOLDLOCK)
    WHERE SiteCode=@SiteCode AND ProductionPlanLineId=@ProductionPlanLineId AND Status<>''CANCELLED'';
   IF @DemandId IS NULL THROW 58721,''Plan line has no FIRM component demand.'',1;
   EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId=@DemandId;

   SELECT TOP(1) @ReviewId=ComponentDemandReviewId
   FROM MES.FVN_ComponentDemandReview WITH(UPDLOCK,HOLDLOCK)
   WHERE ComponentDemandId=@DemandId AND Status IN(''PENDING_REVIEW'',''REVIEWING'')
   ORDER BY ReviewNo DESC;
   IF @ReviewId IS NULL
   BEGIN
    SELECT @ReviewNo=ISNULL(MAX(ReviewNo),0)+1 FROM MES.FVN_ComponentDemandReview WITH(UPDLOCK,HOLDLOCK)
     WHERE ComponentDemandId=@DemandId;
    INSERT MES.FVN_ComponentDemandReview(ComponentDemandId,ProductionPlanLineId,ReviewNo,Status,NeededAtUtc,Note,CreatedBy)
    SELECT @DemandId,@ProductionPlanLineId,@ReviewNo,''PENDING_REVIEW'',@NeededAtUtc,@Note,@ActorCode;
    SET @ReviewId=SCOPE_IDENTITY();
    INSERT MES.FVN_ComponentDemandReviewLine
     (ComponentDemandReviewId,ComponentDemandLineId,ComponentPartNo,UomCode,RequiredQtyAtReview,
      WipAvailableQtyAtReview,OutstandingQtyAtReview,ApprovedQty,UpdatedBy)
    SELECT @ReviewId,l.ComponentDemandLineId,l.ComponentPartNo,l.UomCode,l.RequiredQty,
      ISNULL(l.WipAvailableQty,0),
      CASE WHEN l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0)>0
        THEN l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END,
      CASE WHEN l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0)>0
        THEN l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END,@ActorCode
    FROM MES.FVN_ComponentDemandLine l
    OUTER APPLY(SELECT SUM(rl.RequestedQty-rl.IssuedQty) OpenQty
      FROM MES.FVN_ComponentRequestLine rl JOIN MES.FVN_ComponentRequest r
       ON r.ComponentRequestId=rl.ComponentRequestId AND r.Status IN(''REQUESTED'',''PARTIAL'')
      WHERE rl.ComponentDemandLineId=l.ComponentDemandLineId) rq
    WHERE l.ComponentDemandId=@DemandId AND l.SupplyMode=''BUY''
      AND l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0)>0;
    INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ActionCode,Reason,ActorCode)
     VALUES(@ReviewId,''OPEN'',N''Tạo phiên rà soát nhu cầu từ tồn WIP và request đang mở.'',@ActorCode);
   END
   ELSE
   BEGIN
    /* Re-open refreshes the shortage snapshot after WIP / open requests changed,
       while preserving the controller''s prior approved quantity for re-check. */
    UPDATE rl
     SET RequiredQtyAtReview=dl.RequiredQty,
         WipAvailableQtyAtReview=ISNULL(dl.WipAvailableQty,0),
         OutstandingQtyAtReview=CASE WHEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0)>0
           THEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END,
         UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
    FROM MES.FVN_ComponentDemandReviewLine rl
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
    OUTER APPLY(SELECT SUM(x.RequestedQty-x.IssuedQty) OpenQty
      FROM MES.FVN_ComponentRequestLine x JOIN MES.FVN_ComponentRequest r
       ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN(''REQUESTED'',''PARTIAL'')
      WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
    WHERE rl.ComponentDemandReviewId=@ReviewId;
   END
   UPDATE MES.FVN_ComponentDemandReview SET Status=''REVIEWING'',
    NeededAtUtc=COALESCE(@NeededAtUtc,NeededAtUtc),Note=COALESCE(@Note,Note)
   WHERE ComponentDemandReviewId=@ReviewId AND Status=''PENDING_REVIEW'';
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandReviewLine WHERE ComponentDemandReviewId=@ReviewId)
    THROW 58722,''Không có linh kiện BUY còn thiếu để gửi yêu cầu kho.'',1;
   COMMIT;
   SELECT dh.SiteCode,h.ComponentDemandReviewId,h.ReviewNo,h.Status,h.NeededAtUtc,h.Note,
    l.ComponentDemandReviewLineId,l.ComponentDemandLineId,l.ComponentPartNo,ip.Description ComponentDescription,
    l.UomCode,l.RequiredQtyAtReview,l.WipAvailableQtyAtReview,l.OutstandingQtyAtReview,
    l.ApprovedQty,l.SubmittedQty,l.AdjustmentReason
   FROM MES.FVN_ComponentDemandReview h
   JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=h.ComponentDemandId
   JOIN MES.FVN_ComponentDemandReviewLine l ON l.ComponentDemandReviewId=h.ComponentDemandReviewId
   LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=dh.SiteCode
    AND ip.PartNo=l.ComponentPartNo
   WHERE h.ComponentDemandReviewId=@ReviewId
   ORDER BY l.ComponentPartNo;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '191';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
