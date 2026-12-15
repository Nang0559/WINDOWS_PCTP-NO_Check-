IF DB_NAME()<>N'FVN_PCTP' THROW 58603,N'Rollback 207 chỉ chạy trong FVN_PCTP.',1;
GO
-- Đưa lại định nghĩa của 206 trước khi bỏ cột (hàm / view tham chiếu cột).
ALTER FUNCTION MES.fn_FVN_StocktakePolicy(@SiteCode nvarchar(30),@AreaCode varchar(8))
RETURNS TABLE
AS
RETURN
 SELECT TOP (1) x.RecountThresholdPct,x.RecountThresholdQty,x.ReasonRequiredAbovePct,x.RequireFreeze,x.RecountByDifferentPerson,x.EnforceSqlPermission
 FROM
 (
  SELECT p.RecountThresholdPct,p.RecountThresholdQty,p.ReasonRequiredAbovePct,p.RequireFreeze,p.RecountByDifferentPerson,p.EnforceSqlPermission,
   CASE WHEN p.AreaCode=@AreaCode THEN 0 ELSE 1 END AS ord
  FROM MES.FVN_StocktakePolicy p WHERE p.SiteCode=@SiteCode AND p.AreaCode IN(@AreaCode,'*')
  UNION ALL
  -- Built-in defaults when a Site has no policy row.
  SELECT CAST(2 AS decimal(9,4)),CAST(NULL AS decimal(19,6)),CAST(0 AS decimal(9,4)),CAST(1 AS bit),CAST(1 AS bit),CAST(1 AS bit),2
 ) x
 ORDER BY x.ord;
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
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.RecountThresholdPct*l.ExpectedQty THEN 1
       WHEN p.RecountThresholdQty IS NOT NULL AND ABS(l.VarianceQty)>=p.RecountThresholdQty THEN 1
       ELSE 0 END AS Exceeds,
  CASE WHEN l.CountedQty IS NULL OR l.VarianceQty=0 THEN 0
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.ReasonRequiredAbovePct*l.ExpectedQty THEN 1
       ELSE 0 END AS ReasonReq
) f;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetPolicy
 @SiteCode nvarchar(30),@AreaCode varchar(8)='*',@ActorCode nvarchar(100),
 @RecountThresholdPct decimal(9,4),@RecountThresholdQty decimal(19,6)=NULL,@ReasonRequiredAbovePct decimal(9,4)=0,
 @RequireFreeze bit=1,@RecountByDifferentPerson bit=1,@EnforceSqlPermission bit=1
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,'*'))));
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @SiteCode=N'' OR @ActorCode=N'' THROW 58550,N'SiteCode và ActorCode là bắt buộc.',1;
 IF @AreaCode NOT IN('*','PART','WIP','FG') THROW 58551,N'AreaCode chỉ nhận *, PART, WIP hoặc FG.',1;
 IF @RecountThresholdPct IS NULL OR @RecountThresholdPct<0 OR @RecountThresholdPct>1000 OR @ReasonRequiredAbovePct IS NULL OR @ReasonRequiredAbovePct<0 OR @ReasonRequiredAbovePct>1000
  OR (@RecountThresholdQty IS NOT NULL AND @RecountThresholdQty<=0)
  THROW 58552,N'Ngưỡng không hợp lệ (phần trăm 0..1000, số lượng > 0 hoặc NULL).',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 58553,N'Site không hoạt động.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccess @ActorCode,'WAREHOUSE.STOCKTAKE_POLICY','ADMIN',@SiteCode,NULL,NULL;
 BEGIN TRY
  BEGIN TRANSACTION;
  UPDATE MES.FVN_StocktakePolicy WITH(UPDLOCK,HOLDLOCK)
  SET RecountThresholdPct=@RecountThresholdPct,RecountThresholdQty=@RecountThresholdQty,ReasonRequiredAbovePct=@ReasonRequiredAbovePct,
   RequireFreeze=@RequireFreeze,RecountByDifferentPerson=@RecountByDifferentPerson,EnforceSqlPermission=@EnforceSqlPermission,
   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode;
  IF @@ROWCOUNT=0
   INSERT MES.FVN_StocktakePolicy(SiteCode,AreaCode,RecountThresholdPct,RecountThresholdQty,ReasonRequiredAbovePct,RequireFreeze,RecountByDifferentPerson,EnforceSqlPermission,UpdatedBy)
   VALUES(@SiteCode,@AreaCode,@RecountThresholdPct,@RecountThresholdQty,@ReasonRequiredAbovePct,@RequireFreeze,@RecountByDifferentPerson,@EnforceSqlPermission,@ActorCode);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF COL_LENGTH(N'MES.FVN_StocktakePolicy',N'ExemptAddedLines') IS NOT NULL
BEGIN
 DECLARE @Df sysname=(SELECT dc.name FROM sys.default_constraints dc JOIN sys.columns c ON c.object_id=dc.parent_object_id AND c.column_id=dc.parent_column_id
                      WHERE dc.parent_object_id=OBJECT_ID(N'MES.FVN_StocktakePolicy') AND c.name=N'ExemptAddedLines');
 IF @Df IS NOT NULL EXEC(N'ALTER TABLE MES.FVN_StocktakePolicy DROP CONSTRAINT '+QUOTENAME(@Df));
 ALTER TABLE MES.FVN_StocktakePolicy DROP COLUMN ExemptAddedLines;
END;
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='207';
GO
