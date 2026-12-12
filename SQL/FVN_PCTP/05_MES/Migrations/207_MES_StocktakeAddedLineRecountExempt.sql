/*
 Migration 207: cờ chính sách kiểm kê "miễn đếm lại cho dòng ngoài snapshot" (follow-up của 206).
 Vấn đề: dòng thêm bằng "Thêm dòng ngoài snapshot" có tồn kỳ vọng = 0 nên lệch 100% và luôn bị đánh RecountRequired (người khác phải đếm lại).
 Giải pháp: MES.FVN_StocktakePolicy.ExemptAddedLines (mặc định 0 = giữ nguyên hành vi chặt của 206). Khi = 1, dòng IsUnexpected=1 không bị bắt đếm lại;
 lý do chênh lệch vẫn bắt buộc ở bước duyệt và four-eyes vẫn áp dụng.
 Đổi: cột mới; MES.fn_FVN_StocktakePolicy; MES.vw_FVN_StocktakeLineControl; MES.usp_FVN_Stocktake_SetPolicy (thêm @ExemptAddedLines bit=NULL ở CUỐI, NULL = giữ giá trị hiện có).
 Ứng dụng chỉ cần 206 để chạy; 207 chỉ thêm tuỳ chọn chính sách.
 Prerequisite: 206. SQL Server 2016 RTM, compat 130, không dùng cú pháp CREATE-OR-ALTER. NOT EXECUTED: viết từ review mã, chạy trên bản sao FVN_PCTP trước.
 Bật cho một Site/Area: EXEC MES.usp_FVN_Stocktake_SetPolicy @SiteCode=N'VN2W',@AreaCode='*',@ActorCode=N'<admin>',@RecountThresholdPct=2,@ExemptAddedLines=1;
 (SetPolicy ghi đè các tham số còn lại bằng giá trị truyền vào: truyền lại đúng ngưỡng đang dùng, xem MES.fn_FVN_StocktakePolicy.)
 Rollback: Rollback/207_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58600,N'Migration 207 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206') THROW 58601,N'Cần migration 206.',1;
IF OBJECT_ID(N'MES.FVN_StocktakePolicy',N'U') IS NULL THROW 58602,N'Thiếu MES.FVN_StocktakePolicy (206).',1;
GO
IF COL_LENGTH(N'MES.FVN_StocktakePolicy',N'ExemptAddedLines') IS NULL
 ALTER TABLE MES.FVN_StocktakePolicy ADD ExemptAddedLines bit NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_ExemptAdded DEFAULT(0);
GO
ALTER FUNCTION MES.fn_FVN_StocktakePolicy(@SiteCode nvarchar(30),@AreaCode varchar(8))
RETURNS TABLE
AS
RETURN
 SELECT TOP (1) x.RecountThresholdPct,x.RecountThresholdQty,x.ReasonRequiredAbovePct,x.RequireFreeze,x.RecountByDifferentPerson,x.EnforceSqlPermission,x.ExemptAddedLines
 FROM
 (
  SELECT p.RecountThresholdPct,p.RecountThresholdQty,p.ReasonRequiredAbovePct,p.RequireFreeze,p.RecountByDifferentPerson,p.EnforceSqlPermission,p.ExemptAddedLines,
   CASE WHEN p.AreaCode=@AreaCode THEN 0 ELSE 1 END AS ord
  FROM MES.FVN_StocktakePolicy p WHERE p.SiteCode=@SiteCode AND p.AreaCode IN(@AreaCode,'*')
  UNION ALL
  -- Built-in defaults when a Site has no policy row.
  SELECT CAST(2 AS decimal(9,4)),CAST(NULL AS decimal(19,6)),CAST(0 AS decimal(9,4)),CAST(1 AS bit),CAST(1 AS bit),CAST(1 AS bit),CAST(0 AS bit),2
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
       -- Dòng thêm bằng "Thêm dòng ngoài snapshot" luôn có Expected=0 (lệch 100%): chỉ miễn đếm lại khi chính sách cho phép; lý do vẫn bắt buộc.
       WHEN l.IsUnexpected=1 AND p.ExemptAddedLines=1 THEN 0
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
 @RequireFreeze bit=1,@RecountByDifferentPerson bit=1,@EnforceSqlPermission bit=1,
 @ExemptAddedLines bit=NULL   -- NULL = giữ giá trị hiện có (mặc định chặt: 0)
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
   RequireFreeze=@RequireFreeze,RecountByDifferentPerson=@RecountByDifferentPerson,EnforceSqlPermission=@EnforceSqlPermission,ExemptAddedLines=ISNULL(@ExemptAddedLines,ExemptAddedLines),
   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode;
  IF @@ROWCOUNT=0
   INSERT MES.FVN_StocktakePolicy(SiteCode,AreaCode,RecountThresholdPct,RecountThresholdQty,ReasonRequiredAbovePct,RequireFreeze,RecountByDifferentPerson,EnforceSqlPermission,ExemptAddedLines,UpdatedBy)
   VALUES(@SiteCode,@AreaCode,@RecountThresholdPct,@RecountThresholdQty,@ReasonRequiredAbovePct,@RequireFreeze,@RecountByDifferentPerson,@EnforceSqlPermission,ISNULL(@ExemptAddedLines,0),@ActorCode);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='207')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('207',N'MES stocktake: policy flag to exempt added (outside-snapshot) lines from recount');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='207';
GO
