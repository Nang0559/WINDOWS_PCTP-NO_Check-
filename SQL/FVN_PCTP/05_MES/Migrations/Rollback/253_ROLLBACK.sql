/*
 Rollback 253. Refuses to remove pending or acknowledged IFS integration events.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58550,N'Rollback 253 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputIfsMoveOutbox',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputIfsMoveOutbox)
    THROW 58551,N'IFS outbox có event. Không rollback làm mất event/reconciliation; cần xử lý hết outbox trước.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputIfsReconciliation',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputIfsReconciliation;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxFail',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxFail;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxClaim',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxClaim;
GO
IF OBJECT_ID(N'MES.TR_FVN_ProductionOutputReceipt_IfsOutbox',N'TR') IS NOT NULL
    DROP TRIGGER MES.TR_FVN_ProductionOutputReceipt_IfsOutbox;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputIfsMoveOutbox',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ProductionOutputIfsMoveOutbox;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='253';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
