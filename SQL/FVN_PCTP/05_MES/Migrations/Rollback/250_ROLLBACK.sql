/*
 Rollback 250. Destructive only when no production distribution data or destination rules exist.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 58280,N'Rollback 250 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistribution)
    THROW 58281,N'Không rollback 250 khi đã có allocation records; cần migration forward để bảo toàn lịch sử.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputDestinationRule',N'U') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule)
    THROW 58282,N'Không rollback 250 khi đã cấu hình destination rules.',1;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputDistribution',N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ProductionOutputDistribution;
    IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Save;
    IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_DestinationCandidates',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionOutput_DestinationCandidates;
    IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_CustomerCandidates',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionOutput_CustomerCandidates;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ProductionOutputDistributionLine;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ProductionOutputDistribution;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputDestinationRule',N'U') IS NOT NULL
        DROP TABLE MES.FVN_ProductionOutputDestinationRule;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='250';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
