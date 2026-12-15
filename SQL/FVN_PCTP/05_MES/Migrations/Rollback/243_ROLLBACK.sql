/*
 Rollback 243. Stop deploying the updated application before running this script.
 Removes only the per-part default-location sync objects and restores the entity
 allow-list that existed after migration 173.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 57970, N'Rollback 243 chỉ chạy trong FVN_PCTP.', 1;

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '243')
    RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_InventoryPartDefaultPutaway', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_InventoryPartDefaultPutaway;

    IF OBJECT_ID(N'IFS.usp_ApplyInventoryPartDefaultLocationBatch', N'P') IS NOT NULL
        DROP PROCEDURE IFS.usp_ApplyInventoryPartDefaultLocationBatch;

    IF OBJECT_ID(N'IFS.FVN_InventoryPartDefaultLocation', N'U') IS NOT NULL
        DROP TABLE IFS.FVN_InventoryPartDefaultLocation;

    IF EXISTS
    (
        SELECT 1 FROM sys.check_constraints
        WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncStageRow')
          AND name = N'CK_IFS_Stage_Entity'
    )
        ALTER TABLE IFS.FVN_SyncStageRow DROP CONSTRAINT CK_IFS_Stage_Entity;

    ALTER TABLE IFS.FVN_SyncStageRow WITH CHECK ADD CONSTRAINT CK_IFS_Stage_Entity CHECK
    (
        EntityName IN
        (
            'PART_CATALOG','INVENTORY_PART','BOM_HEADER','BOM_ALTERNATIVE','BOM_COMPONENT',
            'WAREHOUSE','SUPPLIER','PRODUCTION_LINE','SITE','WORK_CENTER','INVENTORY_LOCATION',
            'CUSTOMER','SALES_PART','SALES_PART_CROSS_REF','PRODUCTION_LINE_PART'
        )
    );

    IF COL_LENGTH(N'IFS.FVN_SyncBatch', N'InventoryPartDefaultLocationRows') IS NOT NULL
    BEGIN
        IF EXISTS
        (
            SELECT 1 FROM sys.default_constraints
            WHERE parent_object_id = OBJECT_ID(N'IFS.FVN_SyncBatch')
              AND name = N'DF_IFS_FVN_SyncBatch_PartDefLocRows_243'
        )
            ALTER TABLE IFS.FVN_SyncBatch DROP CONSTRAINT DF_IFS_FVN_SyncBatch_PartDefLocRows_243;

        ALTER TABLE IFS.FVN_SyncBatch DROP COLUMN InventoryPartDefaultLocationRows;
    END;

    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '243';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
