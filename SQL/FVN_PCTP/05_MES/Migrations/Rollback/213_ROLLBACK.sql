/* Rollback of migration 213: un-maps the A0 Kho from the virtual Location and switches the virtual rows off. NOT EXECUTED: test on a disposable copy first.
   Stock already posted to A0-PART / A0-WIP / A0-FG keeps its Location (foreign keys); those rows are deactivated, never deleted.
   The IFS.usp_ApplyInventoryLocationBatch guard is left in place on purpose (harmless without virtual rows). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 59745,N'Rollback 213 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='213') THROW 59746,N'Migration 213 chưa được áp dụng.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Ids TABLE (SiteCode nvarchar(30), WarehouseId int);
    INSERT @Ids SELECT w.SiteCode, w.WarehouseId FROM dbo.FVN_Warehouse w
     JOIN MES.FVN_IfsInventoryLocation l ON l.SiteCode = w.SiteCode AND l.LocationNo = w.IfsLocationNo AND l.SourceRowKey = N'VIRTUAL_A0';
    UPDATE w SET IfsLocationNo = NULL, IfsWarehouseCode = NULL, ModifiedAtUtc = SYSUTCDATETIME(), ModifiedBy = N'ROLLBACK:213'
    FROM dbo.FVN_Warehouse w JOIN @Ids i ON i.SiteCode = w.SiteCode AND i.WarehouseId = w.WarehouseId;
    DECLARE @Site nvarchar(30), @Wh int;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT SiteCode, WarehouseId FROM @Ids;
    OPEN c; FETCH NEXT FROM c INTO @Site, @Wh;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC MES.usp_FVN_Warehouse_SyncSlotLocations @SiteCode = @Site, @WarehouseId = @Wh, @ActorCode = N'ROLLBACK:213';
        FETCH NEXT FROM c INTO @Site, @Wh;
    END;
    CLOSE c; DEALLOCATE c;
    UPDATE MES.FVN_IfsInventoryLocation SET IsActive = 0 WHERE SourceRowKey = N'VIRTUAL_A0';
    UPDATE MES.FVN_IfsWarehouse SET IsActive = 0 WHERE SourceRowKey = N'VIRTUAL_A0';
    DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '213';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
