IF DB_NAME() <> N'FVN_PCTP' THROW 59493, N'Rollback 203 may run only in FVN_PCTP.', 1;
UPDATE MES.FVN_UiScreen SET Title = N'Lệnh sản xuất (in tem)'
 WHERE ScreenCode = 'PRODUCTION_ORDER' AND Title = N'In tem thành phẩm';
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '203';
GO
