SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRANSACTION;
IF OBJECT_ID(N'dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard',N'TR') IS NOT NULL DROP TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_SessionShippedGuard;
IF OBJECT_ID(N'MES.tr_FVN_DeliverySession_ConfirmGuard',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_DeliverySession_ConfirmGuard;
IF OBJECT_ID(N'MES.tr_FVN_DeliverySessionLine_LegacyShippedGuard',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_DeliverySessionLine_LegacyShippedGuard;
IF OBJECT_ID(N'MES.vw_FVN_DeliveryLineLegacyShipped',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_DeliveryLineLegacyShipped;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='413A';
COMMIT TRANSACTION;
GO
