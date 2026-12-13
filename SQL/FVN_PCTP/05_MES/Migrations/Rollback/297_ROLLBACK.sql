/* Rollback 297: only before multi-LOT HUs, RETIRED HUs or HU operations exist. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59780,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THROW 59781,N'Migration 297 chưa được ghi nhận.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='RETIRED')
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleEvent WHERE ToState='RETIRED' OR FromState='RETIRED')
    THROW 59782,N'Đã có dữ liệu dùng tính năng 297 (HU nhiều LOT, RETIRED hoặc chứng từ HU). Dùng migration tiến về phía trước.',1;
BEGIN TRY
    BEGIN TRANSACTION;
    DROP TRIGGER MES.tr_FVN_HUOperation_Guard;
    DROP TRIGGER MES.tr_FVN_HUOperationLine_Guard;
    DROP TRIGGER MES.tr_FVN_HUContent_Guard;
    DROP TRIGGER MES.tr_FVN_HULifecycle_Guard;
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr;
    DROP PROCEDURE MES.usp_FVN_HandlingUnitOperation_Post;
    DROP PROCEDURE MES.usp_FVN_HandlingUnit_Transition;
    DROP VIEW MES.vw_FVN_HandlingUnitCurrent;
    DROP TABLE MES.FVN_HandlingUnitLifecycleTransition;
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent DROP CONSTRAINT CK_FVN_HULifecycleEvent_ToState;
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent DROP CONSTRAINT CK_FVN_HULifecycleEvent_FromState;
    ALTER TABLE MES.FVN_HandlingUnitLifecycle DROP CONSTRAINT CK_FVN_HULifecycle_State;
    ALTER TABLE MES.FVN_HandlingUnitLifecycle ADD CONSTRAINT CK_FVN_HULifecycle_State CHECK(LifecycleState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID'));
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent ADD CONSTRAINT CK_FVN_HULifecycleEvent_FromState CHECK(FromState IS NULL OR FromState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID'));
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent ADD CONSTRAINT CK_FVN_HULifecycleEvent_ToState CHECK(ToState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID'));
    ALTER TABLE MES.FVN_HandlingUnitContent DROP CONSTRAINT UQ_FVN_HUContent_HuLot;
    ALTER TABLE MES.FVN_HandlingUnitContent ADD CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot UNIQUE(HandlingUnitId);
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='297';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
