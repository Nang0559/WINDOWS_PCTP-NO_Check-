/*
 Rollback 252. A posted MOVE is an inventory fact and must not be removed by schema rollback.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58450,N'Rollback 252 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt)
    THROW 58451,N'Đã có receipt event (đặc biệt MOVE đã POSTED). Không rollback; cần nghiệp vụ đảo/đối soát riêng.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptComplete',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptComplete;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_ReceiptClaim',N'P') IS NOT NULL
    DROP PROCEDURE MES.usp_FVN_ProductionOutput_ReceiptClaim;
GO
IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputReceiptStatus',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputReceiptStatus;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ProductionOutputReceipt;
    IF EXISTS(SELECT 1 FROM sys.check_constraints
              WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputCarton')
                AND name=N'CK_FVN_OutputCarton_Received')
        ALTER TABLE MES.FVN_ProductionOutputCarton DROP CONSTRAINT CK_FVN_OutputCarton_Received;
    IF COL_LENGTH(N'MES.FVN_ProductionOutputCarton',N'ReceivedQty') IS NOT NULL
        ALTER TABLE MES.FVN_ProductionOutputCarton DROP COLUMN ReceivedQty;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='252';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
