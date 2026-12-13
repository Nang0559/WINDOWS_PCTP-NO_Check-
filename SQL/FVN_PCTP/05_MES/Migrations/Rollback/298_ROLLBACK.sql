/* Rollback 298: refused once legacy HUs were reclassified by 298 (events are append-only evidence). */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59850,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298') THROW 59851,N'Migration 298 chưa được ghi nhận.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE IdempotencyKey LIKE N'M298-RECLASS-%')
    THROW 59852,N'Đã phân loại HU cũ bằng 298; không rollback, dùng migration tiến về phía trước.',1;
BEGIN TRY
    BEGIN TRANSACTION;
    DROP TRIGGER MES.tr_FVN_FgLotCombine_LegacyGuard;
    DROP TRIGGER MES.tr_FVN_ComponentLotCombine_LegacyGuard;
    DROP TRIGGER MES.tr_FVN_HUSplitMerge_LegacyGuard;
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_SetLegacyTransformMode;
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_ReclassifyLegacy;
    DROP VIEW MES.vw_FVN_HandlingUnitOperationHistory;
    DROP VIEW MES.vw_FVN_HandlingUnitLegacyEvidence;
    DROP TYPE MES.FVN_HandlingUnitStateAssignment;
    DROP TABLE MES.FVN_HandlingUnitLegacyTransformAudit;
    DROP TABLE MES.FVN_HandlingUnitFeatureFlag;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='298';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
