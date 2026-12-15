/*
 Migration 187: production review gate + effective TRACKED/VIRTUAL policy.
 FIRM continues to create Demand only. ComponentRequest is created only after
 production control reviews and submits an approved quantity set.
 SQL Server 2016 compatible; no CREATE OR ALTER.
 Requires 034, 038, 183, 184 and canonical MES inventory model.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58700,'Migration 187 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 58701,'MES migration registry is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='034')
 THROW 58702,'Migration 034 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='038')
 THROW 58703,'Migration 038 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='183')
 THROW 58704,'Migration 183 is required.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='184')
 THROW 58705,'Migration 184 is required.',1;
IF OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentDemandLine',N'U') IS NULL
 THROW 58706,'Component demand/request tables are required.',1;
IF OBJECT_ID(N'IFS.FVN_ProductionLine',N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NULL
 THROW 58707,'IFS production line and inventory part snapshots are required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='187') RETURN;
GO
BEGIN TRY
 BEGIN TRANSACTION;

 /* Tracking policy is independent of line eligibility (175). A missing policy
    means "not explicitly tracked"; recursive BOM resolution decides whether
    the part is a virtual assembly (has an effective BOM) or a purchased leaf. */
 IF OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy',N'U') IS NULL
 CREATE TABLE MES.FVN_ProductionPartTrackingPolicy
 (
  TrackingPolicyId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ProductionPartTrackingPolicy PRIMARY KEY,
  SiteCode nvarchar(30) NOT NULL,
  ProductionLineCode nvarchar(30) NULL,
  OperationNo nvarchar(40) NULL,
  PartNo nvarchar(100) NOT NULL,
  TrackingMode varchar(8) NOT NULL,
  EffectiveFrom date NOT NULL,
  EffectiveTo date NULL,
  IsActive bit NOT NULL CONSTRAINT DF_FVN_PartTrackingPolicy_Active DEFAULT(1),
  Reason nvarchar(400) NOT NULL,
  CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_PartTrackingPolicy_Created DEFAULT(SYSUTCDATETIME()),
  CreatedBy nvarchar(100) NOT NULL,
  UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_PartTrackingPolicy_Updated DEFAULT(SYSUTCDATETIME()),
  UpdatedBy nvarchar(100) NOT NULL,
  CONSTRAINT FK_FVN_PartTrackingPolicy_Part FOREIGN KEY(SiteCode,PartNo) REFERENCES IFS.FVN_InventoryPart(SiteCode,PartNo),
  CONSTRAINT FK_FVN_PartTrackingPolicy_Line FOREIGN KEY(SiteCode,ProductionLineCode) REFERENCES IFS.FVN_ProductionLine(SiteCode,ProductionLineCode),
  CONSTRAINT CK_FVN_PartTrackingPolicy_Mode CHECK(TrackingMode IN('TRACKED','VIRTUAL')),
  CONSTRAINT CK_FVN_PartTrackingPolicy_Dates CHECK(EffectiveTo IS NULL OR EffectiveTo>=EffectiveFrom)
 );
 IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy') AND name=N'IX_FVN_PartTrackingPolicy_Resolve')
 CREATE INDEX IX_FVN_PartTrackingPolicy_Resolve
 ON MES.FVN_ProductionPartTrackingPolicy(SiteCode,PartNo,IsActive,EffectiveFrom)
 INCLUDE(ProductionLineCode,OperationNo,EffectiveTo,TrackingMode);
 IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy') AND name=N'UX_FVN_PartTrackingPolicy_ScopeStart')
 CREATE UNIQUE INDEX UX_FVN_PartTrackingPolicy_ScopeStart
 ON MES.FVN_ProductionPartTrackingPolicy(SiteCode,PartNo,ProductionLineCode,OperationNo,EffectiveFrom);

 IF OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicyAudit',N'U') IS NULL
 CREATE TABLE MES.FVN_ProductionPartTrackingPolicyAudit
 (
  AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_PartTrackingPolicyAudit PRIMARY KEY,
  TrackingPolicyId bigint NOT NULL,
  ChangeType varchar(12) NOT NULL,
  OldTrackingMode varchar(8) NULL,
  NewTrackingMode varchar(8) NULL,
  OldEffectiveFrom date NULL,
  OldEffectiveTo date NULL,
  NewEffectiveFrom date NULL,
  NewEffectiveTo date NULL,
  Reason nvarchar(400) NOT NULL,
  ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_PartTrackingPolicyAudit_At DEFAULT(SYSUTCDATETIME()),
  ChangedBy nvarchar(100) NOT NULL,
  CONSTRAINT FK_FVN_PartTrackingPolicyAudit_Policy FOREIGN KEY(TrackingPolicyId) REFERENCES MES.FVN_ProductionPartTrackingPolicy(TrackingPolicyId),
  CONSTRAINT CK_FVN_PartTrackingPolicyAudit_Type CHECK(ChangeType IN('SET','DEACTIVATE'))
 );

 /* Resolve exact line+operation first, then line, then site-wide. Operation-
    specific policy is never applied to another operation. */
 IF OBJECT_ID(N'MES.fn_FVN_ProductionPartTrackingMode',N'IF') IS NOT NULL
  DROP FUNCTION MES.fn_FVN_ProductionPartTrackingMode;
 EXEC(N'
 CREATE FUNCTION MES.fn_FVN_ProductionPartTrackingMode
 (
  @SiteCode nvarchar(30),@ProductionLineCode nvarchar(30),@OperationNo nvarchar(40),
  @PartNo nvarchar(100),@AsOfDate date
 )
 RETURNS TABLE
 AS
 RETURN
 (
  SELECT TOP(1) p.TrackingMode,p.TrackingPolicyId
  FROM MES.FVN_ProductionPartTrackingPolicy p
  WHERE p.SiteCode=@SiteCode AND p.PartNo=@PartNo AND p.IsActive=1
    AND p.EffectiveFrom<=@AsOfDate AND (p.EffectiveTo IS NULL OR p.EffectiveTo>=@AsOfDate)
    AND (p.ProductionLineCode IS NULL OR p.ProductionLineCode=@ProductionLineCode)
    AND (p.OperationNo IS NULL OR p.OperationNo=@OperationNo)
  ORDER BY CASE WHEN p.ProductionLineCode IS NOT NULL THEN 2 ELSE 0 END
          +CASE WHEN p.OperationNo IS NOT NULL THEN 1 ELSE 0 END DESC,
          p.EffectiveFrom DESC,p.TrackingPolicyId DESC
 );');

 /* One review revision represents one approval/submission cycle. A reduced
    approved quantity leaves the unrequested balance for a later revision. */
 IF OBJECT_ID(N'MES.FVN_ComponentDemandReview',N'U') IS NULL
 CREATE TABLE MES.FVN_ComponentDemandReview
 (
  ComponentDemandReviewId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentDemandReview PRIMARY KEY,
  ComponentDemandId bigint NOT NULL,
  ProductionPlanLineId bigint NOT NULL,
  ReviewNo int NOT NULL,
  Status varchar(20) NOT NULL CONSTRAINT DF_FVN_DemandReview_Status DEFAULT('PENDING_REVIEW'),
  NeededAtUtc datetime2(0) NULL,
  Note nvarchar(500) NULL,
  ReviewedBy nvarchar(100) NULL,
  ReviewedAtUtc datetime2(3) NULL,
  SubmittedBy nvarchar(100) NULL,
  SubmittedAtUtc datetime2(3) NULL,
  ComponentRequestId bigint NULL,
  CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DemandReview_Created DEFAULT(SYSUTCDATETIME()),
  CreatedBy nvarchar(100) NOT NULL,
  CONSTRAINT FK_FVN_DemandReview_Demand FOREIGN KEY(ComponentDemandId) REFERENCES MES.FVN_ComponentDemandHeader(ComponentDemandId),
  CONSTRAINT FK_FVN_DemandReview_PlanLine FOREIGN KEY(ProductionPlanLineId) REFERENCES MES.FVN_ProductionPlanLine(ProductionPlanLineId),
  CONSTRAINT FK_FVN_DemandReview_Request FOREIGN KEY(ComponentRequestId) REFERENCES MES.FVN_ComponentRequest(ComponentRequestId),
  CONSTRAINT UQ_FVN_DemandReview_Revision UNIQUE(ComponentDemandId,ReviewNo),
  CONSTRAINT CK_FVN_DemandReview_Status CHECK(Status IN('PENDING_REVIEW','REVIEWING','SUBMITTED','CANCELLED'))
 );
 IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ComponentDemandReview') AND name=N'IX_FVN_DemandReview_Status')
 CREATE INDEX IX_FVN_DemandReview_Status ON MES.FVN_ComponentDemandReview(Status,CreatedAtUtc)
 INCLUDE(ComponentDemandId,ProductionPlanLineId,ReviewNo);

 IF OBJECT_ID(N'MES.FVN_ComponentDemandReviewLine',N'U') IS NULL
 CREATE TABLE MES.FVN_ComponentDemandReviewLine
 (
  ComponentDemandReviewLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentDemandReviewLine PRIMARY KEY,
  ComponentDemandReviewId bigint NOT NULL,
  ComponentDemandLineId bigint NOT NULL,
  ComponentPartNo nvarchar(100) NOT NULL,
  UomCode nvarchar(40) NOT NULL,
  RequiredQtyAtReview decimal(19,6) NOT NULL,
  WipAvailableQtyAtReview decimal(19,6) NOT NULL,
  OutstandingQtyAtReview decimal(19,6) NOT NULL,
  ApprovedQty decimal(19,6) NOT NULL,
  SubmittedQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_DemandReviewLine_Submitted DEFAULT(0),
  AdjustmentReason nvarchar(400) NULL,
  UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DemandReviewLine_Updated DEFAULT(SYSUTCDATETIME()),
  UpdatedBy nvarchar(100) NOT NULL,
  CONSTRAINT FK_FVN_DemandReviewLine_Header FOREIGN KEY(ComponentDemandReviewId) REFERENCES MES.FVN_ComponentDemandReview(ComponentDemandReviewId),
  CONSTRAINT FK_FVN_DemandReviewLine_DemandLine FOREIGN KEY(ComponentDemandLineId) REFERENCES MES.FVN_ComponentDemandLine(ComponentDemandLineId),
  CONSTRAINT UQ_FVN_DemandReviewLine_DemandLine UNIQUE(ComponentDemandReviewId,ComponentDemandLineId),
  CONSTRAINT CK_FVN_DemandReviewLine_Qty CHECK(RequiredQtyAtReview>=0 AND WipAvailableQtyAtReview>=0 AND OutstandingQtyAtReview>=0 AND ApprovedQty>=0 AND SubmittedQty>=0)
 );

 IF OBJECT_ID(N'MES.FVN_ComponentDemandReviewAudit',N'U') IS NULL
 CREATE TABLE MES.FVN_ComponentDemandReviewAudit
 (
  ReviewAuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DemandReviewAudit PRIMARY KEY,
  ComponentDemandReviewId bigint NOT NULL,
  ComponentDemandReviewLineId bigint NULL,
  ActionCode varchar(16) NOT NULL,
  OldQty decimal(19,6) NULL,
  NewQty decimal(19,6) NULL,
  Reason nvarchar(400) NULL,
  ActorCode nvarchar(100) NOT NULL,
  ActionAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DemandReviewAudit_At DEFAULT(SYSUTCDATETIME()),
  CONSTRAINT FK_FVN_DemandReviewAudit_Header FOREIGN KEY(ComponentDemandReviewId) REFERENCES MES.FVN_ComponentDemandReview(ComponentDemandReviewId),
  CONSTRAINT FK_FVN_DemandReviewAudit_Line FOREIGN KEY(ComponentDemandReviewLineId) REFERENCES MES.FVN_ComponentDemandReviewLine(ComponentDemandReviewLineId),
  CONSTRAINT CK_FVN_DemandReviewAudit_Action CHECK(ActionCode IN('OPEN','ADJUST_QTY','SUBMIT','CANCEL'))
 );

 /* Configure tracking mode. Existing rows are append-only by effective start;
    changing an existing row writes an audit record before update. */
 IF OBJECT_ID(N'MES.usp_FVN_ProductionPartTrackingPolicy_Set',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_Set;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_Set
  @SiteCode nvarchar(30),@ProductionLineCode nvarchar(30)=NULL,@OperationNo nvarchar(40)=NULL,
  @PartNo nvarchar(100),@TrackingMode varchar(8),@EffectiveFrom date,@EffectiveTo date=NULL,
  @Reason nvarchar(400),@ActorCode nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  SET @SiteCode=NULLIF(LTRIM(RTRIM(@SiteCode)),N'''');
  SET @ProductionLineCode=NULLIF(LTRIM(RTRIM(@ProductionLineCode)),N'''');
  SET @OperationNo=NULLIF(LTRIM(RTRIM(@OperationNo)),N'''');
  SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'''');
  SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'''');
  SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'''');
  IF @SiteCode IS NULL OR @PartNo IS NULL OR @TrackingMode NOT IN(''TRACKED'',''VIRTUAL'')
    OR @EffectiveFrom IS NULL OR (@EffectiveTo IS NOT NULL AND @EffectiveTo<@EffectiveFrom)
    OR @Reason IS NULL OR @ActorCode IS NULL
   THROW 58710,''Site, Part, mode, effective date, reason and actor are required.'',1;
  IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
   THROW 58711,''Part is not an IFS inventory part of this Site.'',1;
  IF @ProductionLineCode IS NOT NULL AND NOT EXISTS(SELECT 1 FROM IFS.FVN_ProductionLine
    WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND IsActive=1)
   THROW 58712,''Production line is not active in IFS for this Site.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   IF EXISTS(SELECT 1 FROM MES.FVN_ProductionPartTrackingPolicy WITH(UPDLOCK,HOLDLOCK)
     WHERE SiteCode=@SiteCode AND PartNo=@PartNo
      AND ISNULL(ProductionLineCode,N'''')=ISNULL(@ProductionLineCode,N'''')
      AND ISNULL(OperationNo,N'''')=ISNULL(@OperationNo,N'''')
      AND IsActive=1 AND EffectiveFrom<=ISNULL(@EffectiveTo,CONVERT(date,''99991231''))
      AND ISNULL(EffectiveTo,CONVERT(date,''99991231''))>=@EffectiveFrom
      AND EffectiveFrom<>@EffectiveFrom)
    THROW 58713,''Overlapping effective period exists for the same Site/Line/Operation/Part scope.'',1;

   DECLARE @Id bigint,@OldMode varchar(8),@OldTo date;
   SELECT @Id=TrackingPolicyId,@OldMode=TrackingMode,@OldTo=EffectiveTo
   FROM MES.FVN_ProductionPartTrackingPolicy WITH(UPDLOCK,HOLDLOCK)
   WHERE SiteCode=@SiteCode AND PartNo=@PartNo
    AND ISNULL(ProductionLineCode,N'''')=ISNULL(@ProductionLineCode,N'''')
    AND ISNULL(OperationNo,N'''')=ISNULL(@OperationNo,N'''')
    AND EffectiveFrom=@EffectiveFrom;
   IF @Id IS NULL
   BEGIN
    INSERT MES.FVN_ProductionPartTrackingPolicy
     (SiteCode,ProductionLineCode,OperationNo,PartNo,TrackingMode,EffectiveFrom,EffectiveTo,Reason,CreatedBy,UpdatedBy)
    VALUES(@SiteCode,@ProductionLineCode,@OperationNo,@PartNo,@TrackingMode,@EffectiveFrom,@EffectiveTo,@Reason,@ActorCode,@ActorCode);
    SET @Id=SCOPE_IDENTITY();
    INSERT MES.FVN_ProductionPartTrackingPolicyAudit
     (TrackingPolicyId,ChangeType,NewTrackingMode,NewEffectiveFrom,NewEffectiveTo,Reason,ChangedBy)
    VALUES(@Id,''SET'',@TrackingMode,@EffectiveFrom,@EffectiveTo,@Reason,@ActorCode);
   END
   ELSE
   BEGIN
    INSERT MES.FVN_ProductionPartTrackingPolicyAudit
     (TrackingPolicyId,ChangeType,OldTrackingMode,NewTrackingMode,OldEffectiveFrom,OldEffectiveTo,
      NewEffectiveFrom,NewEffectiveTo,Reason,ChangedBy)
    SELECT @Id,''SET'',TrackingMode,@TrackingMode,EffectiveFrom,EffectiveTo,@EffectiveFrom,@EffectiveTo,@Reason,@ActorCode
    FROM MES.FVN_ProductionPartTrackingPolicy WHERE TrackingPolicyId=@Id;
    UPDATE MES.FVN_ProductionPartTrackingPolicy
     SET TrackingMode=@TrackingMode,EffectiveTo=@EffectiveTo,Reason=@Reason,
         UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode,IsActive=1
     WHERE TrackingPolicyId=@Id;
   END;
   COMMIT;
   SELECT @Id TrackingPolicyId;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');

 IF OBJECT_ID(N'MES.usp_FVN_ProductionPartTrackingPolicy_List',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_List;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_List
  @SiteCode nvarchar(30),@AsOfDate date=NULL
 AS
 BEGIN
  SET NOCOUNT ON;
  SET @AsOfDate=ISNULL(@AsOfDate,CONVERT(date,SYSUTCDATETIME()));
  SELECT p.TrackingPolicyId,p.SiteCode,p.ProductionLineCode,p.OperationNo,p.PartNo,
   ip.Description PartDescription,p.TrackingMode,p.EffectiveFrom,p.EffectiveTo,p.IsActive,
   p.Reason,p.UpdatedAtUtc,p.UpdatedBy
  FROM MES.FVN_ProductionPartTrackingPolicy p
  LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=p.SiteCode AND ip.PartNo=p.PartNo
  WHERE p.SiteCode=@SiteCode
  ORDER BY p.PartNo,p.ProductionLineCode,p.OperationNo,p.EffectiveFrom DESC;
 END');

 /* Review opening materializes the current shortage snapshot. No ComponentRequest
    is created by FIRM or by opening this screen. */
 IF OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Open',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemandReview_Open;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ComponentDemandReview_Open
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

 IF OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_SetLine',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemandReview_SetLine;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ComponentDemandReview_SetLine
  @SiteCode nvarchar(30),@ComponentDemandReviewLineId bigint,@ApprovedQty decimal(19,6),@Reason nvarchar(400),@ActorCode nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR @ComponentDemandReviewLineId<=0 OR @ApprovedQty<0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
   THROW 58730,''Review line, non-negative quantity and actor are required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @ReviewId bigint,@OldQty decimal(19,6),@MaxQty decimal(19,6),@Status varchar(20);
   SELECT @ReviewId=l.ComponentDemandReviewId,@OldQty=l.ApprovedQty,@MaxQty=l.OutstandingQtyAtReview,@Status=h.Status
   FROM MES.FVN_ComponentDemandReviewLine l WITH(UPDLOCK,HOLDLOCK)
   JOIN MES.FVN_ComponentDemandReview h WITH(UPDLOCK,HOLDLOCK) ON h.ComponentDemandReviewId=l.ComponentDemandReviewId
   WHERE l.ComponentDemandReviewLineId=@ComponentDemandReviewLineId AND EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandHeader dh WHERE dh.ComponentDemandId=h.ComponentDemandId AND dh.SiteCode=@SiteCode);
   IF @ReviewId IS NULL THROW 58731,''Review line not found.'',1;
   IF @Status NOT IN(''PENDING_REVIEW'',''REVIEWING'') THROW 58732,''Review is no longer editable.'',1;
   IF @ApprovedQty>@MaxQty THROW 58733,''Approved quantity cannot exceed the shortage snapshot.'',1;
   IF @ApprovedQty<>@OldQty AND NULLIF(LTRIM(RTRIM(@Reason)),N'''') IS NULL
    THROW 58734,''A reason is required when adjusting the requested quantity.'',1;
   UPDATE MES.FVN_ComponentDemandReviewLine SET ApprovedQty=@ApprovedQty,
    AdjustmentReason=CASE WHEN @ApprovedQty<>@OldQty THEN @Reason ELSE AdjustmentReason END,
    UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
   WHERE ComponentDemandReviewLineId=@ComponentDemandReviewLineId;
   IF @ApprovedQty<>@OldQty
    INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ComponentDemandReviewLineId,ActionCode,OldQty,NewQty,Reason,ActorCode)
    VALUES(@ReviewId,@ComponentDemandReviewLineId,''ADJUST_QTY'',@OldQty,@ApprovedQty,@Reason,@ActorCode);
   UPDATE MES.FVN_ComponentDemandReview SET Status=''REVIEWING'',ReviewedBy=@ActorCode,ReviewedAtUtc=SYSUTCDATETIME()
    WHERE ComponentDemandReviewId=@ReviewId;
   COMMIT;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');

 /* The submit gate re-nets WIP and open requests under locks. The approved
    amount may be less than shortage, but never more than the current shortage. */
 IF OBJECT_ID(N'MES.usp_FVN_ComponentDemandReview_Submit',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit
  @SiteCode nvarchar(30),@ComponentDemandReviewId bigint,@SubmittedBy nvarchar(100),@NeededAtUtc datetime2(0)=NULL,@Note nvarchar(500)=NULL
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR @ComponentDemandReviewId<=0 OR NULLIF(LTRIM(RTRIM(@SubmittedBy)),N'''') IS NULL
   THROW 58740,''Review ID and submitter are required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @DemandId bigint,@PlanLineId bigint,@Site nvarchar(30),@RequestId bigint,@RequestNo nvarchar(40);
   SELECT @DemandId=h.ComponentDemandId,@PlanLineId=h.ProductionPlanLineId
   FROM MES.FVN_ComponentDemandReview h WITH(UPDLOCK,HOLDLOCK)
   JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=h.ComponentDemandId
   WHERE h.ComponentDemandReviewId=@ComponentDemandReviewId AND dh.SiteCode=@SiteCode AND h.Status IN(''PENDING_REVIEW'',''REVIEWING'');
   IF @DemandId IS NULL THROW 58741,''Review not found or already submitted/cancelled.'',1;
   SELECT @Site=SiteCode FROM MES.FVN_ComponentDemandHeader WITH(UPDLOCK,HOLDLOCK) WHERE ComponentDemandId=@DemandId;
   EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId=@DemandId;

   DECLARE @Approved TABLE(ComponentDemandLineId bigint PRIMARY KEY,PartNo nvarchar(100),UomCode nvarchar(40),Qty decimal(19,6));
   INSERT @Approved(ComponentDemandLineId,PartNo,UomCode,Qty)
   SELECT rl.ComponentDemandLineId,dl.ComponentPartNo,dl.UomCode,rl.ApprovedQty
   FROM MES.FVN_ComponentDemandReviewLine rl WITH(UPDLOCK,HOLDLOCK)
   JOIN MES.FVN_ComponentDemandLine dl WITH(UPDLOCK,HOLDLOCK) ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
   OUTER APPLY(SELECT SUM(x.RequestedQty-x.IssuedQty) OpenQty
    FROM MES.FVN_ComponentRequestLine x JOIN MES.FVN_ComponentRequest r
     ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN(''REQUESTED'',''PARTIAL'')
    WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
   WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId AND rl.ApprovedQty>0
    AND dl.SupplyMode=''BUY''
    AND rl.ApprovedQty<=CASE WHEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0)>0
      THEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END;
   IF EXISTS(
    SELECT 1 FROM MES.FVN_ComponentDemandReviewLine rl
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=rl.ComponentDemandLineId
    OUTER APPLY(SELECT SUM(x.RequestedQty-x.IssuedQty) OpenQty
     FROM MES.FVN_ComponentRequestLine x JOIN MES.FVN_ComponentRequest r
      ON r.ComponentRequestId=x.ComponentRequestId AND r.Status IN(''REQUESTED'',''PARTIAL'')
     WHERE x.ComponentDemandLineId=dl.ComponentDemandLineId) rq
    WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId AND rl.ApprovedQty>
     CASE WHEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0)>0
      THEN dl.NetRequiredQty-dl.IssuedQty-ISNULL(rq.OpenQty,0) ELSE 0 END)
    THROW 58742,''Tồn WIP hoặc request đang mở đã thay đổi; số lượng duyệt vượt phần thiếu hiện tại. Hãy tải lại và rà soát.'',1;
   IF NOT EXISTS(SELECT 1 FROM @Approved) THROW 58743,''Không có số lượng nào được duyệt để gửi kho.'',1;

   INSERT MES.FVN_ComponentRequest(RequestNo,SiteCode,ComponentDemandId,ProductionPlanLineId,NeededAtUtc,Note,RequestedBy)
   VALUES(N''TMP-''+CONVERT(nvarchar(36),NEWID()),@Site,@DemandId,@PlanLineId,
    COALESCE(@NeededAtUtc,(SELECT NeededAtUtc FROM MES.FVN_ComponentDemandReview WHERE ComponentDemandReviewId=@ComponentDemandReviewId)),
    COALESCE(@Note,(SELECT Note FROM MES.FVN_ComponentDemandReview WHERE ComponentDemandReviewId=@ComponentDemandReviewId)),@SubmittedBy);
   SET @RequestId=SCOPE_IDENTITY();
   SET @RequestNo=N''RQ''+CONVERT(nvarchar(8),SYSUTCDATETIME(),112)+N''-''+RIGHT(N''00000''+CONVERT(nvarchar(12),@RequestId),5);
   UPDATE MES.FVN_ComponentRequest SET RequestNo=@RequestNo WHERE ComponentRequestId=@RequestId;
   INSERT MES.FVN_ComponentRequestLine(ComponentRequestId,ComponentDemandLineId,ComponentPartNo,UomCode,RequestedQty)
   SELECT @RequestId,ComponentDemandLineId,PartNo,UomCode,Qty FROM @Approved;

   UPDATE rl SET SubmittedQty=ApprovedQty
   FROM MES.FVN_ComponentDemandReviewLine rl
   WHERE rl.ComponentDemandReviewId=@ComponentDemandReviewId;
   UPDATE MES.FVN_ComponentDemandReview SET Status=''SUBMITTED'',ComponentRequestId=@RequestId,
    SubmittedBy=@SubmittedBy,SubmittedAtUtc=SYSUTCDATETIME(),
    NeededAtUtc=COALESCE(@NeededAtUtc,NeededAtUtc),Note=COALESCE(@Note,Note)
   WHERE ComponentDemandReviewId=@ComponentDemandReviewId;
   INSERT MES.FVN_ComponentDemandReviewAudit(ComponentDemandReviewId,ActionCode,Reason,ActorCode)
   VALUES(@ComponentDemandReviewId,''SUBMIT'',N''Điều hành sản xuất xác nhận và gửi ComponentRequest sang kho.'',@SubmittedBy);
   COMMIT;
   SELECT @RequestId ComponentRequestId,@RequestNo RequestNo,
    (SELECT COUNT(*) FROM @Approved) LineCount,(SELECT SUM(Qty) FROM @Approved) TotalQty;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');

 /* Close the legacy direct-create entry point: callers must go through the
    reviewed submission procedure. The warehouse allocation/issue procedures
    and existing request rows remain unchanged. */
 IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Create;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ComponentRequest_Create
  @ProductionPlanLineId bigint,@RequestedBy nvarchar(100),@NeededAtUtc datetime2(0)=NULL,@Note nvarchar(500)=NULL
 AS
 BEGIN
  SET NOCOUNT ON;
  THROW 58750,''Direct ComponentRequest creation is disabled. Production must open, review and submit ComponentDemandReview.'',1;
 END');

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('187',N'Production review and approval gate before ComponentRequest submission; effective TRACKED/VIRTUAL policy');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK;
 THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='187';
GO
