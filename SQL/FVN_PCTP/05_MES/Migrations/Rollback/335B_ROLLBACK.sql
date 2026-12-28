SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59495,N'Rollback 335B chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='335B')
 THROW 59496,N'Migration 335B chưa được ghi nhận; không rollback.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 IF OBJECT_ID(N'MES.tr_FVN_InventoryTransaction_StocktakeFreeze',N'TR') IS NOT NULL
  DROP TRIGGER MES.tr_FVN_InventoryTransaction_StocktakeFreeze;
 EXEC(N'
 CREATE TRIGGER MES.tr_FVN_InventoryTransaction_StocktakeFreeze ON MES.FVN_InventoryTransaction AFTER INSERT
 AS
 BEGIN
  SET NOCOUNT ON;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze WHERE UnfrozenAtUtc IS NULL) RETURN;
  IF EXISTS(SELECT 1 FROM inserted i
            JOIN MES.vw_FVN_StocktakeFrozenLocation z ON z.SiteCode=i.SiteCode
             AND (z.LocationNo=i.FromLocationNo OR z.LocationNo=i.ToLocationNo)
            WHERE NOT (i.ReferenceType=''STOCKTAKE'' AND EXISTS(
              SELECT 1 FROM MES.FVN_StocktakeHeader h
              WHERE h.StocktakeId=z.StocktakeId AND h.StocktakeNo=i.ReferenceNo AND h.Status=''APPROVED'')))
   THROW 58500,N''Kho đang đóng để kiểm kê: không ghi được giao dịch tồn tại Location này cho đến khi mở kho (MES.usp_FVN_Stocktake_Unfreeze).'',1;
 END;');
 IF OBJECT_ID(N'MES.vw_FVN_StocktakeFrozenSlot',N'V') IS NOT NULL
  DROP VIEW MES.vw_FVN_StocktakeFrozenSlot;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='335B';
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
