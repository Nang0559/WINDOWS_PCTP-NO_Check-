/* Rollback 289. Chỉ dữ liệu tạm (staging) và nhật ký in tem; không đụng tồn kho. Xóa nhật ký = mất lịch sử "ai tách tem nào". */
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 61920, N'Rollback 289 chỉ chạy trong FVN_PCTP.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.usp_FVN_Report_SplitLotLabel', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_Report_SplitLotLabel;
    IF OBJECT_ID(N'dbo.usp_FVN_Delivery_StageTachLotPrint', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_Delivery_StageTachLotPrint;
    IF TYPE_ID(N'dbo.FVN_TachLotPrintLineType') IS NOT NULL DROP TYPE dbo.FVN_TachLotPrintLineType;
    IF OBJECT_ID(N'dbo.FVN_DeliveryTachLotPrintTmp', N'U') IS NOT NULL DROP TABLE dbo.FVN_DeliveryTachLotPrintTmp;
    IF OBJECT_ID(N'dbo.FVN_DeliveryTachLotLog', N'U') IS NOT NULL DROP TABLE dbo.FVN_DeliveryTachLotLog;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '289';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
