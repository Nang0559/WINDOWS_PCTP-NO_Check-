/* 412B - Guard tách/ghép (L2-01, L2-02, L2-03). Chỉ thêm trigger; không sửa proc, không đổi trạng thái HU. Chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68438,N'Migration 412B chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='411')
    THROW 68437,N'Cần migration 411 trước 412B.',1;
BEGIN TRY
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_PostSourceGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUOperation_PostSourceGuard ON MES.FVN_HandlingUnitOperation AFTER UPDATE AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUOperation_PostSourceGuard
ON MES.FVN_HandlingUnitOperation AFTER UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
   WHERE i.OperationType IN(''SPLIT'',''MERGE'') AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED'') RETURN;
 DECLARE @src TABLE(HandlingUnitId bigint,MaterialLotId bigint);
 INSERT @src SELECT l.HandlingUnitId,l.MaterialLotId
 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
 JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=i.OperationId AND l.LineRole=''SOURCE''
 WHERE i.OperationType IN(''SPLIT'',''MERGE'') AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED'';

 IF EXISTS(SELECT 1 FROM @src s
   JOIN MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) ON h.HandlingUnitId=s.HandlingUnitId
   LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=s.HandlingUnitId
   WHERE h.HandlingUnitStatus<>''SEALED'' OR ISNULL(lc.LifecycleState,'''')<>''IN_STOCK'')
  THROW 68431,N''HU nguồn không còn IN_STOCK; không được ghi sổ tách/ghép.'',1;
 IF EXISTS(SELECT 1 FROM @src s
   JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=s.HandlingUnitId AND b.MaterialLotId=s.MaterialLotId
   WHERE b.OpeningWipQty+b.IssuedToWipQty-b.DirectReturnedQty>0)
  THROW 68432,N''HU nguồn đã xuất hoặc đang ở WIP; không được ghi sổ tách/ghép.'',1;
 IF EXISTS(SELECT 1 FROM @src s
   JOIN MES.FVN_CustomerOrderPartHuIssue ci ON ci.HandlingUnitId=s.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine rl ON rl.IssueLineId=ci.IssueLineId
   WHERE rl.Quantity>rl.ReturnedQty)
  THROW 68433,N''HU nguồn đã xuất theo CORQ (chưa trả hết); không được ghi sổ tách/ghép.'',1;
END;');
IF OBJECT_ID(N'MES.tr_FVN_HUEvent_DraftOutputGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUEvent_DraftOutputGuard ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUEvent_DraftOutputGuard
ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x
   WHERE x.EventType IN(''ISSUE_TO_WIP'',''DIRECT_ISSUE'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine ol
      JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId
      WHERE ol.HandlingUnitId=x.HandlingUnitId AND ol.LineRole=''OUTPUT'' AND o.OperationStatus<>''POSTED''))
  THROW 68434,N''HU đầu ra của chứng từ tách/ghép chưa ghi sổ; không được xuất.'',1;
END;');
IF OBJECT_ID(N'MES.tr_FVN_HUClaim_DraftOutputGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUClaim_DraftOutputGuard ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUClaim_DraftOutputGuard
ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x WHERE x.ClaimStatus<>''RELEASED'' AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine ol
      JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId
      WHERE ol.HandlingUnitId=x.HandlingUnitId AND ol.LineRole=''OUTPUT'' AND o.OperationStatus<>''POSTED''))
  THROW 68435,N''HU đầu ra của chứng từ tách/ghép chưa ghi sổ; không được giữ cho giao hàng.'',1;
END;');
IF OBJECT_ID(N'MES.tr_FVN_HUCorq_DraftOutputGuard',N'TR') IS NULL EXEC(N'CREATE TRIGGER MES.tr_FVN_HUCorq_DraftOutputGuard ON MES.FVN_CustomerOrderPartHuIssue AFTER INSERT AS RETURN;');
EXEC(N'ALTER TRIGGER MES.tr_FVN_HUCorq_DraftOutputGuard
ON MES.FVN_CustomerOrderPartHuIssue AFTER INSERT AS
BEGIN
 SET NOCOUNT ON;
 IF EXISTS(SELECT 1 FROM inserted x WHERE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine ol
      JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId
      WHERE ol.HandlingUnitId=x.HandlingUnitId AND ol.LineRole=''OUTPUT'' AND o.OperationStatus<>''POSTED''))
  THROW 68436,N''HU đầu ra của chứng từ tách/ghép chưa ghi sổ; không được xuất CORQ.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='412B')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('412B',N'HU split/merge source and draft output guards');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
