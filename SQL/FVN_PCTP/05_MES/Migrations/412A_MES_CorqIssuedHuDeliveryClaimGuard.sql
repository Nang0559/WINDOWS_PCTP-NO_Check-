/* 412A - HU đã xuất CORQ (chưa trả hết) và HU đang/đã giao thành phẩm loại trừ lẫn nhau. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68424,N'Migration 412A chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='411')
    THROW 68425,N'Cần migration 411 trước 412A.',1;
BEGIN TRY
BEGIN TRANSACTION;
/* Chặn giao HU đã xuất CORQ. */
IF OBJECT_ID(N'MES.tr_FVN_HUDeliveryClaim_CorqGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUDeliveryClaim_CorqGuard ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUDeliveryClaim_CorqGuard
ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.FVN_CustomerOrderPartHuIssue i WITH(UPDLOCK,HOLDLOCK) ON i.HandlingUnitId=x.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine l WITH(UPDLOCK,HOLDLOCK) ON l.IssueLineId=i.IssueLineId
   WHERE x.ClaimStatus=''RESERVED'' AND l.Quantity>l.ReturnedQty)
  THROW 68426,N''HU đã xuất theo CORQ (chưa trả hết), không được giao thành phẩm.'',1;
END;');
/* Chặn xuất CORQ HU đang/đã giao. */
IF OBJECT_ID(N'MES.tr_FVN_CorqHuIssue_DeliveryClaimGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_CorqHuIssue_DeliveryClaimGuard ON MES.FVN_CustomerOrderPartHuIssue AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_CorqHuIssue_DeliveryClaimGuard
ON MES.FVN_CustomerOrderPartHuIssue AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   JOIN MES.FVN_HandlingUnitDeliveryClaim c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=x.HandlingUnitId
   WHERE c.ClaimStatus<>''RELEASED'')
  THROW 68427,N''HU đang hoặc đã giao thành phẩm, không được xuất CORQ.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='412A')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('412A',N'Block delivery claim and CORQ issue on same HU');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
