/*
 Rollback 248. Deploy the application build that still receives NHAP_TP straight into the FG slot FIRST.
 Restores the 217/247 definitions is NOT automatic for modules patched by the generic step:
 the MOVE/NHAP_TP tolerance is harmless (no MOVE/NHAP_TP rows exist after rollback of the app), so only the
 final-operation behaviour is reverted here (output WIP slot optional again for finished-product LOTs).
 Existing PROD_RECEIPT OPERATION_WIP_OUTPUT rows of finished LOTs stay in the ledger (append-only) and keep their WIP
 balance until adjusted manually.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58030, N'Rollback 248 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '248')
    RETURN;
GO

DECLARE @d nvarchar(max) = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'));
IF @d LIKE N'%G248FinalWip%'
BEGIN
    SET @d = REPLACE(@d, N'(@NextStepId IS NULL /*G248FinalWip*/))', N'(@NextStepId IS NULL AND @IsFinishedProduct=0))');
    DECLARE @s int = CHARINDEX(N'    IF @NextStepId IS NULL AND EXISTS(SELECT 1 FROM MES.vw_FVN_PartProductionReceiptDestination d0', @d);
    DECLARE @e int = CHARINDEX(N'THROW 53446,', @d);
    IF @s > 0 AND @e > @s
    BEGIN
        DECLARE @eEnd int = CHARINDEX(N'1;', @d, @e) + 2;
        SET @d = STUFF(@d, @s - 1, @eEnd - @s + 1, N'');
    END
    SET @d = STUFF(@d, CHARINDEX(N'ALTER', @d), 5, N'ALTER');
    EXEC (@d);
END
GO

DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '248';
GO
