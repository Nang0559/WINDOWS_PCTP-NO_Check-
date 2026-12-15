/*
 Migration 188: explicit NO_TRACK mode, with TRACKED as the automatic fallback.
 NO_TRACK is NOT VIRTUAL: it must never be interpreted as virtual consumption.
 SQL Server 2016 compatible; no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58800,'Migration 188 may run only in FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='187')
 THROW 58801,'Migration 187 is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='188') RETURN;
GO
BEGIN TRY
 BEGIN TRANSACTION;

 /* Expand the policy domain. */
 IF EXISTS(SELECT 1 FROM sys.check_constraints
   WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy')
     AND name=N'CK_FVN_PartTrackingPolicy_Mode')
  ALTER TABLE MES.FVN_ProductionPartTrackingPolicy DROP CONSTRAINT CK_FVN_PartTrackingPolicy_Mode;
 ALTER TABLE MES.FVN_ProductionPartTrackingPolicy WITH CHECK
  ADD CONSTRAINT CK_FVN_PartTrackingPolicy_Mode CHECK(TrackingMode IN('TRACKED','VIRTUAL','NO_TRACK'));

 /* Resolver always returns a row. No matching active policy means TRACKED.
    This is the critical reversion behavior after a NO_TRACK policy expires or is deactivated. */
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
  SELECT TOP(1) x.TrackingMode,x.TrackingPolicyId,x.IsExplicit
  FROM
  (
   SELECT p.TrackingMode,p.TrackingPolicyId,CONVERT(bit,1) IsExplicit,
    CASE WHEN p.ProductionLineCode IS NOT NULL THEN 2 ELSE 0 END
      +CASE WHEN p.OperationNo IS NOT NULL THEN 1 ELSE 0 END Specificity,
    p.EffectiveFrom
   FROM MES.FVN_ProductionPartTrackingPolicy p
   WHERE p.SiteCode=@SiteCode AND p.PartNo=@PartNo AND p.IsActive=1
    AND p.EffectiveFrom<=@AsOfDate AND (p.EffectiveTo IS NULL OR p.EffectiveTo>=@AsOfDate)
    AND (p.ProductionLineCode IS NULL OR p.ProductionLineCode=@ProductionLineCode)
    AND (p.OperationNo IS NULL OR p.OperationNo=@OperationNo)
   UNION ALL
   SELECT ''TRACKED'',CONVERT(bigint,NULL),CONVERT(bit,0),-1,CONVERT(date,''19000101'')
  ) x
  ORDER BY x.Specificity DESC,x.EffectiveFrom DESC,x.TrackingPolicyId DESC
 );');

 /* Update the existing validated policy setter to accept NO_TRACK. */
 DECLARE @Setter nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPartTrackingPolicy_Set'));
 IF @Setter IS NULL THROW 58802,'Policy setter is missing.',1;
 SET @Setter=REPLACE(@Setter,
   'IN(''TRACKED'',''VIRTUAL'')',
   'IN(''TRACKED'',''VIRTUAL'',''NO_TRACK'')');
 IF @Setter=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPartTrackingPolicy_Set'))
  THROW 58803,'Could not locate the policy mode validation anchor.',1;
 SET @Setter=REPLACE(@Setter,'CREATE PROCEDURE','ALTER PROCEDURE');
 EXEC(@Setter);

 /* Deactivation preserves history and makes the resolver fall back to TRACKED.
    EffectiveTo is not rewritten: IsActive=0 closes the policy immediately from now on. */
 IF OBJECT_ID(N'MES.usp_FVN_ProductionPartTrackingPolicy_Deactivate',N'P') IS NOT NULL
  DROP PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_Deactivate;
 EXEC(N'
 CREATE PROCEDURE MES.usp_FVN_ProductionPartTrackingPolicy_Deactivate
  @TrackingPolicyId bigint,@Reason nvarchar(400),@ActorCode nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF @TrackingPolicyId<=0 OR NULLIF(LTRIM(RTRIM(@Reason)),N'''') IS NULL
   OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
   THROW 58810,''Policy, reason and actor are required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @Mode varchar(8),@From date,@To date;
   SELECT @Mode=TrackingMode,@From=EffectiveFrom,@To=EffectiveTo
   FROM MES.FVN_ProductionPartTrackingPolicy WITH(UPDLOCK,HOLDLOCK)
   WHERE TrackingPolicyId=@TrackingPolicyId AND IsActive=1;
   IF @Mode IS NULL THROW 58811,''Active tracking policy was not found.'',1;
   UPDATE MES.FVN_ProductionPartTrackingPolicy
    SET IsActive=0,UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
    WHERE TrackingPolicyId=@TrackingPolicyId;
   INSERT MES.FVN_ProductionPartTrackingPolicyAudit
    (TrackingPolicyId,ChangeType,OldTrackingMode,OldEffectiveFrom,OldEffectiveTo,
     NewEffectiveFrom,NewEffectiveTo,Reason,ChangedBy)
   VALUES(@TrackingPolicyId,''DEACTIVATE'',@Mode,@From,@To,@From,@To,@Reason,@ActorCode);
   COMMIT;
   SELECT @TrackingPolicyId TrackingPolicyId,''TRACKED'' EffectiveFallback;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');

 /* Fail closed: NO_TRACK material may not enter the production-controller
    ComponentRequest channel. Warehouse-owned replenishment is a separate flow,
    implemented in the next migration; it must post real inventory movements. */
 IF OBJECT_ID(N'MES.tr_FVN_ComponentRequestLine_BlockNoTrack',N'TR') IS NOT NULL
  DROP TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack;
 EXEC(N'
 CREATE TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack
 ON MES.FVN_ComponentRequestLine
 AFTER INSERT,UPDATE
 AS
 BEGIN
  SET NOCOUNT ON;
  IF EXISTS
  (
   SELECT 1
   FROM inserted i
   JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=i.ComponentDemandLineId
   JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
   JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
   CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode
    (dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) pm
   WHERE pm.TrackingMode=''NO_TRACK''
  )
   THROW 58820,''NO_TRACK part cannot be requested through production ComponentRequest. Warehouse must create a direct replenishment issue.'',1;
 END');

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('188',N'Explicit NO_TRACK policy; no-policy fallback TRACKED; block production ComponentRequest for NO_TRACK');
 COMMIT;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK;
 THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='188';
GO
