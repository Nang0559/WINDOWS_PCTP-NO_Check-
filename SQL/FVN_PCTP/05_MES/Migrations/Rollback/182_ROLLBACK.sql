/*
 Rollback of migration 182: puts the 002 CHECK constraints back (plan without 'FIRM', order without 'PAUSED'). Refuses to run while a
 plan is FIRM or an order is PAUSED, because the old constraints would reject those rows. Run in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 54010, 'Rollback 182 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '182') RETURN;
IF EXISTS (SELECT 1 FROM MES.FVN_ProductionPlan WHERE Status = 'FIRM')
    THROW 54011, 'Cannot roll back 182: a production plan is FIRM.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_ProductionOrder WHERE Status = 'PAUSED')
    THROW 54012, 'Cannot roll back 182: a production order is PAUSED.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    ALTER TABLE MES.FVN_ProductionPlan DROP CONSTRAINT CK_MES_Plan_Status;
    ALTER TABLE MES.FVN_ProductionPlan WITH CHECK ADD CONSTRAINT CK_MES_Plan_Status
        CHECK (Status IN ('IMPORTED','VALIDATED','RELEASED','CLOSED','CANCELLED'));
    ALTER TABLE MES.FVN_ProductionOrder DROP CONSTRAINT CK_MES_Order_Status;
    ALTER TABLE MES.FVN_ProductionOrder WITH CHECK ADD CONSTRAINT CK_MES_Order_Status
        CHECK (Status IN ('CREATED','RELEASED','RUNNING','COMPLETED','CLOSED','CANCELLED'));
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '182';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
