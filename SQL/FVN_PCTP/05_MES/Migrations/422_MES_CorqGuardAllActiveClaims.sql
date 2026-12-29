/* 422 (M-03) - CORQ guard covers every non-released delivery claim. Chạy lại được. CHƯA CHẠY: thử trên bản sao. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68530,N'Migration 422 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='412A') THROW 68531,N'Cần migration 412A.',1;
BEGIN TRY
BEGIN TRANSACTION;
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUDeliveryClaim_CorqGuard
ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.FVN_CustomerOrderPartHuIssue i WITH(UPDLOCK,HOLDLOCK) ON i.HandlingUnitId=x.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine l WITH(UPDLOCK,HOLDLOCK) ON l.IssueLineId=i.IssueLineId
   WHERE x.ClaimStatus<>''RELEASED'' AND l.Quantity>l.ReturnedQty)
  THROW 68426,N''HU đã xuất theo CORQ (chưa trả hết), không được giao thành phẩm.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='422')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('422',N'CORQ guard covers every non-released delivery claim');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
