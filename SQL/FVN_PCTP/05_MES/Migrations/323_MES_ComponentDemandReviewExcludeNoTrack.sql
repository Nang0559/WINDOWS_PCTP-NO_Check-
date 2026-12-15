/*
 Migration 323: linh kiện NO_TRACK không còn làm hỏng bước "Xác nhận và gửi kho".

 Lỗi gốc (ảnh chụp): linh kiện 22110-K1Y-J100-SEAL đã khai báo NO_TRACK nhưng nhu cầu / phiên rà soát được sinh TRƯỚC khi khai báo. Dòng nhu cầu vẫn
 SupplyMode=BUY, chưa có dòng khai triển NO_TRACK_LEAF, và dòng rà soát (snapshot) vẫn nằm trong phiên REVIEWING. Bước gửi tạo ComponentRequestLine cho
 cả dòng đó, trigger 58820 (188/318) chặn cả phiếu. Migration 198 (ApplyNoTrackPolicy) chỉ chạy tay; không có chỗ nào gọi nó và hai thủ tục rà soát
 không biết NO_TRACK, nên khai báo xong vẫn "không cập nhật".
 Sửa (không đổi trigger, không xóa dữ liệu):
  1. usp_FVN_ComponentDemandReview_Open: gọi usp_FVN_ComponentDemand_ApplyNoTrackPolicy @Apply=1 trước khi tạo / làm mới snapshot (dòng đã cấp hoặc đã có yêu cầu
     mở vẫn được bỏ qua như 198) để dòng chuyển sang NO_TRACK_LEAF và hiện ở màn Lập chứng từ kho linh kiện; không đưa dòng NO_TRACK (chính sách hiệu lực hôm nay,
     cùng điều kiện trigger) vào snapshot mới; với phiên đang mở, dòng NO_TRACK được đưa về ApprovedQty=0 / Outstanding=0 và ghi audit ADJUST_QTY; kết quả
     không liệt kê dòng NO_TRACK.
  2. usp_FVN_ComponentDemandReview_Submit: bỏ dòng NO_TRACK khỏi phiếu gửi (kể cả phiên mở trước khi sửa); SubmittedQty chỉ ghi cho dòng thật sự gửi.
 Cần 187, 191, 198, 318. THROW 63250-63259. SQL Server 2016, không CREATE OR ALTER. Chưa chạy trên SQL Server. Rollback: Rollback/323_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63250,N'Migration 323 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('187','191','198','318'))<>4 THROW 63251,N'Cần migration 187, 191, 198 và 318 trước 323.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='323') THROW 63252,N'Migration 323 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.vw_FVN_ComponentDemandLineTrackingPolicy',N'V') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Open',N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Submit',N'P') IS NULL
    THROW 63253,N'Thiếu đối tượng nền (view chính sách 318, ApplyNoTrackPolicy 198, thủ tục rà soát 187).',1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Open
  @SiteCode nvarchar(30),@ProductionPlanLineId bigint,@ActorCode nvarchar(100),@NeededAtUtc datetime2(0)=NULL,@Note nvarchar(500)=NULL
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL OR @ProductionPlanLineId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
   THROW 58720,'Plan line and actor are required.',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @DemandId bigint,@ReviewId bigint,@ReviewNo int;
   SELECT @DemandId=ComponentDemandId FROM MES.FVN_ComponentDemandHeader WITH(UPDLOCK,HOLDLOCK)
    WHERE SiteCode=@SiteCode AND ProductionPlanLineId=@ProductionPlanLineId AND Status<>'CANCELLED';
   IF @DemandId IS NULL THROW 58721,'Plan line has no FIRM component demand.',1;
   /* 323: nhu cầu sinh TRƯỚC khi khai báo NO_TRACK được chuyển sang cấp trực tiếp từ kho (NO_TRACK_LEAF). Bỏ qua dòng đã cấp / đã có yêu cầu mở. */
   DECLARE @NtApplied TABLE(ProductionPlanLineId bigint,ComponentDemandId bigint,ComponentDemandLineId bigint,ComponentPartNo nvarchar(100),
                            OldSupplyMode varchar(4),Action varchar(40),Applied bit);
   INSERT @NtApplied EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy @ProductionPlanLineId=@ProductionPlanLineId,@ActorCode=@ActorCode,@Apply=1;
   EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId=@DemandId;

   SELECT TOP(1) @ReviewId=ComponentDemandReviewId
   FROM MES.FVN_ComponentDemandReview WITH(UPDLOCK,HOLDLOCK)
   WHERE ComponentDemandId=@DemandId AND Status IN('PENDING_REVIEW','REVIEWING')
   ORDER BY ReviewNo DESC;
   IF @ReviewId IS NULL
   BEGIN
    SELECT @ReviewNo=ISNULL(MAX(ReviewNo),0)+1 FROM MES.FVN_ComponentDemandReview WITH(UPDLOCK,HOLDLOCK)
     WHERE ComponentDemandId=@DemandId;
    INSERT MES.FVN_ComponentDemandReview(ComponentDemandId,ProductionPlanLineId,ReviewNo,Status,NeededAtUtc,Note,CreatedBy)
    SELECT @DemandId,@ProductionPlanLineId,@ReviewNo,'PENDING_REVIEW',@NeededAtUtc,@Note,@ActorCode;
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
       ON r.ComponentRequestId=rl.ComponentRequestId AND r.Status IN('REQUESTED','PARTIAL')
      WHERE rl.ComponentDemandLineId=l.ComponentDemandLineId) rq
    WHERE l.ComponentDemandId=@DemandId AND l.SupplyMode='BUY'
      AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy nt WHERE nt.ComponentDemandLineId=l.ComponentDemandLineId AND nt.PolicyState='BLOCKS_REQUEST')
      AND l.NetRequiredQty-l.IssuedQty-ISNULL(rq.OpenQty,0)>0;
    INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ActionCode,Reason,ActorCode)
     VALUES(@ReviewId,'OPEN',N'Tạo phiên rà soát nhu cầu từ tồn WIP và request đang mở.',@ActorCode);
   END
   ELSE
   BEGIN
    /* Re-open refreshes the shortage snapshot after WIP / open requests changed,
       while preserving the controller's prior approved quantity for re-check. */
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
       ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN('REQUESTED','PARTIAL')
      WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
    WHERE rl.ComponentDemandReviewId=@ReviewId;
    /* 323: dòng đã có trong phiên rà soát nhưng nay là NO_TRACK -> đưa về 0 (không gửi kho), ghi vết. */
    DECLARE @NtDrop TABLE(ComponentDemandReviewLineId bigint PRIMARY KEY,OldQty decimal(19,6));
    UPDATE rl SET ApprovedQty=0,OutstandingQtyAtReview=0,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
    OUTPUT inserted.ComponentDemandReviewLineId,deleted.ApprovedQty INTO @NtDrop(ComponentDemandReviewLineId,OldQty)
    FROM MES.FVN_ComponentDemandReviewLine rl
    WHERE rl.ComponentDemandReviewId=@ReviewId AND rl.SubmittedQty=0
      AND EXISTS(SELECT 1 FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy nt WHERE nt.ComponentDemandLineId=rl.ComponentDemandLineId AND nt.PolicyState='BLOCKS_REQUEST')
      AND (rl.ApprovedQty>0 OR rl.OutstandingQtyAtReview>0);
    INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ComponentDemandReviewLineId,ActionCode,OldQty,NewQty,Reason,ActorCode)
    SELECT @ReviewId,d.ComponentDemandReviewLineId,'ADJUST_QTY',d.OldQty,0,
           N'Linh kiện đang khai báo NO_TRACK: loại khỏi yêu cầu linh kiện sản xuất, kho cấp trực tiếp bằng chứng từ kho linh kiện.',@ActorCode
    FROM @NtDrop d WHERE d.OldQty>0;
   END
   UPDATE MES.FVN_ComponentDemandReview SET Status='REVIEWING',
    NeededAtUtc=COALESCE(@NeededAtUtc,NeededAtUtc),Note=COALESCE(@Note,Note)
   WHERE ComponentDemandReviewId=@ReviewId AND Status='PENDING_REVIEW';
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandReviewLine x WHERE x.ComponentDemandReviewId=@ReviewId
        AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy nt WHERE nt.ComponentDemandLineId=x.ComponentDemandLineId AND nt.PolicyState='BLOCKS_REQUEST'))
    THROW 58722,N'Không có linh kiện BUY còn thiếu để gửi yêu cầu kho (linh kiện NO_TRACK do kho cấp trực tiếp bằng chứng từ kho linh kiện, không đưa vào yêu cầu).',1;
   COMMIT;
   SELECT dh.SiteCode,h.ComponentDemandReviewId,h.ReviewNo,h.Status,h.NeededAtUtc,h.Note,
    l.ComponentDemandReviewLineId,l.ComponentDemandLineId,l.ComponentPartNo,ip.Description ComponentDescription,
    l.UomCode,l.RequiredQtyAtReview,l.WipAvailableQtyAtReview,l.OutstandingQtyAtReview,
    l.ApprovedQty,l.SubmittedQty,l.AdjustmentReason,vp.VirtualParentPartNos
   FROM MES.FVN_ComponentDemandReview h
   JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=h.ComponentDemandId
   JOIN MES.FVN_ComponentDemandReviewLine l ON l.ComponentDemandReviewId=h.ComponentDemandReviewId
   LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=dh.SiteCode
    AND ip.PartNo=l.ComponentPartNo
   OUTER APPLY
   (
    SELECT STUFF((SELECT DISTINCT N', '+x.VirtualParentPartNo
     FROM MES.FVN_ComponentDemandExpansion x
     WHERE x.ComponentDemandId=h.ComponentDemandId AND x.ComponentPartNo=l.ComponentPartNo
      AND x.VirtualParentPartNo IS NOT NULL
      AND x.Disposition IN('BUY_LEAF','MAKE_TRACKED','NO_TRACK_LEAF')
     FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),1,2,N'') VirtualParentPartNos
   ) vp
   WHERE h.ComponentDemandReviewId=@ReviewId
     AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy nt WHERE nt.ComponentDemandLineId=l.ComponentDemandLineId AND nt.PolicyState='BLOCKS_REQUEST')
   ORDER BY l.ComponentPartNo;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END
GO
ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit
  @SiteCode nvarchar(30),@ComponentDemandReviewId bigint,@SubmittedBy nvarchar(100),@NeededAtUtc datetime2(0)=NULL,@Note nvarchar(500)=NULL
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'') IS NULL OR @ComponentDemandReviewId<=0 OR NULLIF(LTRIM(RTRIM(@SubmittedBy)),N'') IS NULL
   THROW 58740,'Review ID and submitter are required.',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @DemandId bigint,@PlanLineId bigint,@Site nvarchar(30),@RequestId bigint,@RequestNo nvarchar(40);
   SELECT @DemandId=h.ComponentDemandId,@PlanLineId=h.ProductionPlanLineId
   FROM MES.FVN_ComponentDemandReview h WITH(UPDLOCK,HOLDLOCK)
   JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=h.ComponentDemandId
   WHERE h.ComponentDemandReviewId=@ComponentDemandReviewId AND dh.SiteCode=@SiteCode AND h.Status IN('PENDING_REVIEW','REVIEWING');
   IF @DemandId IS NULL THROW 58741,'Review not found or already submitted/cancelled.',1;
   SELECT @Site=SiteCode FROM MES.FVN_ComponentDemandHeader WITH(UPDLOCK,HOLDLOCK) WHERE ComponentDemandId=@DemandId;
   EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId=@DemandId;

   DECLARE @Approved TABLE(ComponentDemandLineId bigint PRIMARY KEY,PartNo nvarchar(100),UomCode nvarchar(40),Qty decimal(19,6));
   INSERT @Approved(ComponentDemandLineId,PartNo,UomCode,Qty)
   SELECT rl.ComponentDemandLineId,dl.ComponentPartNo,dl.UomCode,rl.ApprovedQty
   FROM MES.FVN_ComponentDemandReviewLine rl WITH(UPDLOCK,HOLDLOCK)
   JOIN MES.FVN_ComponentDemandLine dl WITH(UPDLOCK,HOLDLOCK) ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
   OUTER APPLY(SELECT SUM(x.RequestedQty-x.IssuedQty) OpenQty
    FROM MES.FVN_ComponentRequestLine x JOIN MES.FVN_ComponentRequest r
     ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN('REQUESTED','PARTIAL')
    WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
   WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId AND rl.ApprovedQty>0
    AND dl.SupplyMode='BUY'
    AND NOT EXISTS(SELECT 1 FROM MES.vw_FVN_ComponentDemandLineTrackingPolicy nt WHERE nt.ComponentDemandLineId=dl.ComponentDemandLineId AND nt.PolicyState='BLOCKS_REQUEST')
    AND rl.ApprovedQty<=CASE WHEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0)>0
      THEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END;
   IF EXISTS(
    SELECT 1 FROM MES.FVN_ComponentDemandReviewLine rl
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
    OUTER APPLY(SELECT SUM(x.RequestedQty-x.IssuedQty) OpenQty
     FROM MES.FVN_ComponentRequestLine x JOIN MES.FVN_ComponentRequest r
      ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN('REQUESTED','PARTIAL')
     WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
    WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId AND rl.ApprovedQty>
     CASE WHEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0)>0
      THEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END)
    THROW 58742,'Tồn WIP hoặc request đang mở đã thay đổi; số lượng duyệt vượt phần thiếu hiện tại. Hãy tải lại và rà soát.',1;
   IF NOT EXISTS(SELECT 1 FROM @Approved)
    THROW 58743,N'Không có số lượng nào được duyệt để gửi kho (linh kiện NO_TRACK được loại khỏi yêu cầu; kho cấp trực tiếp bằng chứng từ kho linh kiện).',1;

   INSERT MES.FVN_ComponentRequest(RequestNo,SiteCode,ComponentDemandId,ProductionPlanLineId,NeededAtUtc,Note,RequestedBy)
   VALUES(N'TMP-'+CONVERT(nvarchar(36),NEWID()),@Site,@DemandId,@PlanLineId,
    COALESCE(@NeededAtUtc,(SELECT NeededAtUtc FROM MES.FVN_ComponentDemandReview WHERE ComponentDemandReviewId=@ComponentDemandReviewId)),
    COALESCE(@Note,(SELECT Note FROM MES.FVN_ComponentDemandReview WHERE ComponentDemandReviewId=@ComponentDemandReviewId)),@SubmittedBy);
   SET @RequestId=SCOPE_IDENTITY();
   SET @RequestNo=N'RQ'+CONVERT(nvarchar(8),SYSUTCDATETIME(),112)+N'-'+RIGHT(N'00000'+CONVERT(nvarchar(12),@RequestId),5);
   UPDATE MES.FVN_ComponentRequest SET RequestNo=@RequestNo WHERE ComponentRequestId=@RequestId;
   INSERT MES.FVN_ComponentRequestLine(ComponentRequestId,ComponentDemandLineId,ComponentPartNo,UomCode,RequestedQty)
   SELECT @RequestId,ComponentDemandLineId,PartNo,UomCode,Qty FROM @Approved;

   UPDATE rl SET SubmittedQty=ApprovedQty
   FROM MES.FVN_ComponentDemandReviewLine rl
   WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId
     AND rl.ComponentDemandLineId IN(SELECT ComponentDemandLineId FROM @Approved);
   UPDATE MES.FVN_ComponentDemandReview SET Status='SUBMITTED',ComponentRequestId=@RequestId,
    SubmittedBy=@SubmittedBy,SubmittedAtUtc=SYSUTCDATETIME(),
    NeededAtUtc=COALESCE(@NeededAtUtc,NeededAtUtc),Note=COALESCE(@Note,Note)
   WHERE ComponentDemandReviewId=@ComponentDemandReviewId;
   INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ActionCode,Reason,ActorCode)
   VALUES(@ComponentDemandReviewId,'SUBMIT',N'Điều hành sản xuất xác nhận và gửi ComponentRequest sang kho.',@SubmittedBy);
   COMMIT;
   SELECT @RequestId ComponentRequestId,@RequestNo RequestNo,
    (SELECT COUNT(*) FROM @Approved) LineCount,(SELECT SUM(Qty) FROM @Approved) TotalQty;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END
GO
IF CHARINDEX(N'vw_FVN_ComponentDemandLineTrackingPolicy',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Open',N'P')))=0
   OR CHARINDEX(N'vw_FVN_ComponentDemandLineTrackingPolicy',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Submit',N'P')))=0
    THROW 63254,N'Hậu kiểm 323 thất bại; không ghi sổ migration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='323')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('323',N'Component demand review: exclude NO_TRACK lines, apply NO_TRACK policy to already-generated demand when reviewing');
GO
