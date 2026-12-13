/*
 Rollback 293 — destructive only for the unused Phase 1 foundation.
 Refuses to run after any operational lifecycle, operation, or label-print evidence has been written.
 Never use this rollback after Phase 2 adoption; create a forward repair migration instead.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 59350,N'Rollback 293 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
    THROW 59351,N'Migration 293 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
    THROW 59352,N'Thiếu một phần schema migration 293; dừng để kiểm tra thủ công.',1;

IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE EventType<>'BASELINE_IMPORTED')
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState<>'LEGACY_UNCLASSIFIED')
    THROW 59353,N'Đã có dữ liệu nghiệp vụ Phase 1/2. Không được rollback; hãy dùng migration tiến về phía trước.',1;

BEGIN TRY
    BEGIN TRANSACTION;

    DELETE FROM MES.FVN_HandlingUnitLifecycleEvent
    WHERE EventType='BASELINE_IMPORTED'
      AND SourceDocumentType=N'MIGRATION_293_BASELINE';

    DELETE FROM MES.FVN_HandlingUnitLifecycle
    WHERE LifecycleState='LEGACY_UNCLASSIFIED';

    IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_QrSnapshot',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot;
    IF OBJECT_ID(N'MES.tr_FVN_HULifecycleEvent_Immutable',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HULifecycleEvent_Immutable;

    DROP TABLE MES.FVN_HandlingUnitLabelPrint;
    DROP TABLE MES.FVN_HandlingUnitLifecycleEvent;
    DROP TABLE MES.FVN_HandlingUnitOperationLine;
    DROP TABLE MES.FVN_HandlingUnitLifecycle;
    DROP TABLE MES.FVN_HandlingUnitOperation;

    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
