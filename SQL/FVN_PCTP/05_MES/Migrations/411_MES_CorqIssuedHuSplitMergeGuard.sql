/* 411 - HU còn số lượng đã xuất CORQ (chưa trả hết) thì không được tách/ghép. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68420,N'Migration 411 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='410')
    THROW 68421,N'Cần migration 410 trước 411.',1;
BEGIN TRY
BEGIN TRANSACTION;
/* Chặn ngay khi lập chứng từ. */
IF OBJECT_ID(N'MES.tr_FVN_HUOperationLine_CorqGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUOperationLine_CorqGuard ON MES.FVN_HandlingUnitOperationLine AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUOperationLine_CorqGuard
ON MES.FVN_HandlingUnitOperationLine AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.FVN_CustomerOrderPartHuIssue i ON i.HandlingUnitId=x.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine l ON l.IssueLineId=i.IssueLineId
   WHERE x.LineRole=''SOURCE'' AND l.Quantity>l.ReturnedQty)
  THROW 68422,N''HU đã xuất theo CORQ (chưa trả hết), không được tách/ghép.'',1;
END;');
/* Chặn lúc ghi sổ: chứng từ DRAFT lập trước khi CORQ xuất. */
IF OBJECT_ID(N'MES.tr_FVN_HUMaterialEvent_CorqSplitMergeGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUMaterialEvent_CorqSplitMergeGuard ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUMaterialEvent_CorqSplitMergeGuard
ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.FVN_CustomerOrderPartHuIssue i ON i.HandlingUnitId=x.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine l ON l.IssueLineId=i.IssueLineId
   WHERE x.EventType IN(''SPLIT_OUT'',''MERGE_OUT'') AND l.Quantity>l.ReturnedQty)
  THROW 68423,N''HU đã xuất theo CORQ (chưa trả hết), không được ghi sổ tách/ghép.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='411')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('411',N'Block split/merge of CORQ-issued HU');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
