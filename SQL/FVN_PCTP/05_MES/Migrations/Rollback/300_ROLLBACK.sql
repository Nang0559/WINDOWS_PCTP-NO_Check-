/* Rollback 300 is permitted only before Phase 1 APIs or lifecycle integrations have written business data.
   The read-only legacy-evidence and WIP projection views are intentionally retained because they are compatible
   with migration 192/298 and preserve NG_RETURN / REPLACEMENT_ISSUE visibility. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60095,N'Chỉ rollback trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
   AND OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60096,N'Migration 300 chưa được ghi nhận và cũng không có đối tượng để rollback.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60097,N'Thiếu bảng Phase1Control; cần kiểm tra migration 300 đã chạy một phần.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE PhaseStatus='ACTIVE')
    THROW 60098,N'Phase 1 đã ACTIVE; không rollback, chỉ được migration tiến về phía trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey LIKE N'M300-%')
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE AddedBy IS NOT NULL)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation o
            CROSS JOIN MES.FVN_HandlingUnitPhase1Control c
            WHERE o.CreatedAtUtc>=c.UpdatedAtUtc)
 OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint WHERE IdempotencyKey LIKE N'M300-HU-ORIGINAL-%')
    THROW 60099,N'Migration 300 đã phát sinh chứng từ/tem/lifecycle event; không rollback để tránh mất dấu vết.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.tr_FVN_ComponentNgReturnLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentNgReturnLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionOutputReceipt_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_DeliveryAllocation_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ComponentReceiptLine_HULifecycle;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_LifecycleBaseline',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HandlingUnit_LifecycleBaseline;

    IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Phase1Activate',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnit_Phase1Activate;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Cancel',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Cancel;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Create',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Create;

    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitPhase1Readiness',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitPhase1Readiness;
    IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitInventoryReconciliation',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_HandlingUnitInventoryReconciliation;

    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='IN_STOCK' AND ToState='IN_STOCK' AND EventType='RECEIVED_INTO_STOCK';
    DELETE MES.FVN_HandlingUnitLifecycleTransition
    WHERE FromState='NONE' AND ToState='LEGACY_UNCLASSIFIED' AND EventType='STATUS_CORRECTED';

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperationLine DROP COLUMN AddedBy;

    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledBy') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledBy;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelledAtUtc') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelledAtUtc;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperation',N'CancelReason') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitOperation DROP COLUMN CancelReason;

    DROP TABLE MES.FVN_HandlingUnitPhase1Control;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='300';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300';
GO
