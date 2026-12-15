/*
 Rollback of migration 185. Re-installs the 048 gate (order insert requires fully issued demand). Roll back 186-190 first if their orders exist.
 Run in FVN_PCTP. NOT EXECUTED: written from reading the code; test on a disposable copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 51850, 'Rollback 185 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '185') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.tr_FVN_ProductionOrder_RequireFulfilledDemand', N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionOrder_RequireFulfilledDemand;
    EXEC(N'
    CREATE TRIGGER MES.tr_FVN_ProductionOrder_RequireFulfilledDemand
    ON MES.FVN_ProductionOrder
    AFTER INSERT
    AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS
        (
            SELECT 1 FROM inserted i
            WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandHeader h
                              WHERE h.ProductionPlanLineId=i.ProductionPlanLineId AND h.Status<>''CANCELLED'')
               OR EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandHeader h
                          JOIN MES.FVN_ComponentDemandLine l ON l.ComponentDemandId=h.ComponentDemandId
                          WHERE h.ProductionPlanLineId=i.ProductionPlanLineId AND h.Status<>''CANCELLED''
                            AND l.NetRequiredQty>l.IssuedQty)
        )
            THROW 54810,''Production order cannot be created until its FIRM plan component demand is fully fulfilled.'',1;
    END');
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '185';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
