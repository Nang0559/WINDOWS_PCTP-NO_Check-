/*
 Guarded rollback entry point for migration 300.
 This file deliberately performs NO DDL or DML.
 Migration 300 overwrites existing procedures (including Delivery_Confirm,
 ComponentReceipt_Post, ComponentLot_SyncTemHandlingUnit and the lifecycle transition API)
 without persisting their complete pre-migration definitions. The previous rollback draft
 did not restore every overwritten procedure and could leave a mixed-version database.
 Therefore it is unsafe to execute as an automatic rollback.
 Restore only from a verified pre-300 database backup, or create a forward repair after
 comparing live definitions and data against an approved audit snapshot.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 60100,N'Chỉ kiểm tra rollback 300 trong FVN_PCTP.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
BEGIN
    PRINT N'Migration 300 chưa được ghi nhận; không có thao tác rollback.';
    RETURN;
END;

IF OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE PhaseStatus='ACTIVE')
    THROW 60101,N'ROLLBACK BLOCKED: Phase 1 đã ACTIVE. Chỉ được tiến về phía trước.',1;

THROW 60102,N'ROLLBACK BLOCKED: migration 300 đã ghi đè các procedure hiện hữu nhưng không lưu snapshot định nghĩa trước migration. Rollback cũ không phục hồi Delivery_Confirm và có thể tạo database trộn phiên bản. Restore backup đã xác minh hoặc thực hiện forward-fix có kiểm soát.',1;
