/* 426 - khôi phục phần vá của 365 cho hai trigger và view giữ thùng. Đối tượng đã đúng thì bỏ qua.
   CHƯA chạy trên SQL Server. Rollback: Rollback/426_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66260,N'Migration 426 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='426' AND MigrationName<>N'Restore 365 LotPlan hold exemptions') THROW 66261,N'Số 426 đã dùng cho việc khác.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='382') OR OBJECT_ID(N'MES.FVN_LotPlanResult',N'U') IS NULL THROW 66271,N'Cần 382 và bảng MES.FVN_LotPlanResult (365).',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_MigrationBackup426',N'U') IS NULL
 CREATE TABLE MES.FVN_MigrationBackup426(ObjectName sysname NOT NULL PRIMARY KEY,Definition nvarchar(max) NOT NULL);
DECLARE @d nvarchar(max),@h int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.trg_FVN_HUOperationLine_LotPlanHold'));
IF @d IS NULL THROW 66262,N'Thiếu MES.trg_FVN_HUOperationLine_LotPlanHold.',1;
IF CHARINDEX(N'o.IdempotencyKey NOT LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''',@d)=0
BEGIN
 IF CHARINDEX(N'o.IdempotencyKey<>N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',@d)=0 THROW 66263,N'MES.trg_FVN_HUOperationLine_LotPlanHold khác bản dự kiến; không sửa gì.',1;
 INSERT MES.FVN_MigrationBackup426(ObjectName,Definition) VALUES(N'MES.trg_FVN_HUOperationLine_LotPlanHold',@d);
 SET @d=REPLACE(@d,N'o.IdempotencyKey<>N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',N'o.IdempotencyKey NOT LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''');
 SET @h=PATINDEX(N'%CREATE%TRIGGER%',@d);
 IF @h=0 THROW 66264,N'Không tìm thấy CREATE trong MES.trg_FVN_HUOperationLine_LotPlanHold.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold'));
IF @d IS NULL THROW 66265,N'Thiếu MES.trg_FVN_HUMaterialEvent_LotPlanHold.',1;
IF CHARINDEX(N'o.IdempotencyKey LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''',@d)=0
BEGIN
 IF CHARINDEX(N'o.IdempotencyKey=N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',@d)=0 THROW 66266,N'MES.trg_FVN_HUMaterialEvent_LotPlanHold khác bản dự kiến; không sửa gì.',1;
 INSERT MES.FVN_MigrationBackup426(ObjectName,Definition) VALUES(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold',@d);
 SET @d=REPLACE(@d,N'o.IdempotencyKey=N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-MERGE''',N'o.IdempotencyKey LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%''');
 SET @h=PATINDEX(N'%CREATE%TRIGGER%',@d);
 IF @h=0 THROW 66267,N'Không tìm thấy CREATE trong MES.trg_FVN_HUMaterialEvent_LotPlanHold.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_LotPlanHeldHu'));
IF @d IS NULL THROW 66268,N'Thiếu MES.vw_FVN_LotPlanHeldHu.',1;
IF CHARINDEX(N'FVN_LotPlanResult',@d)=0
BEGIN
 IF CHARINDEX(N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''',@d)=0 THROW 66269,N'MES.vw_FVN_LotPlanHeldHu khác bản dự kiến; không sửa gì.',1;
 INSERT MES.FVN_MigrationBackup426(ObjectName,Definition) VALUES(N'MES.vw_FVN_LotPlanHeldHu',@d);
 SET @d=REPLACE(@d,N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''',N'SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''
FROM MES.FVN_LotPlanResult r JOIN MES.FVN_LotPlan p ON p.LotPlanId=r.LotPlanId
JOIN MES.FVN_HandlingUnit h ON h.QrPayload=r.ResultQr AND h.SiteCode=p.SiteCode
WHERE p.PlanStatus=''LINKED''
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=h.HandlingUnitId
                 AND e.EventType IN(''ISSUE_TO_WIP'',''DIRECT_ISSUE'',''REPLACEMENT_ISSUE''))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>''RELEASED'')
UNION ALL
SELECT h.HandlingUnitId,p.LotPlanId,''RESULT''');
 SET @h=PATINDEX(N'%CREATE%VIEW%',@d);
 IF @h=0 THROW 66270,N'Không tìm thấy CREATE trong MES.vw_FVN_LotPlanHeldHu.',1;
 SET @d=STUFF(@d,@h,6,N'ALTER');
 EXEC sys.sp_executesql @d;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='426')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('426',N'Restore 365 LotPlan hold exemptions');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
