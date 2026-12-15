/*
 Rollback of migration 181: drops the FIRM trigger and MES.usp_FVN_ProductionPlan_Firm and removes the '181' registry row.
 After this the "Chot ke hoach" button fails again with "Could not find stored procedure 'MES.usp_FVN_ProductionPlan_Firm'".
 MES.usp_FVN_GenerateComponentDemandV2 is intentionally left as the idempotent wrapper (the 034 / 096 version is not restored: the manual
 "sinh nhu cau" action in ComponentDemandRepository relies on it being safe to call twice). No data is touched. Run in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 53910, 'Rollback 181 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '181') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionPlan_GenerateComponentDemand', N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionPlan_GenerateComponentDemand;
    IF OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm', N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ProductionPlan_Firm;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '181';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
