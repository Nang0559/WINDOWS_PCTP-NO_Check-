/*
 Migration 203: doi ten man hinh PRODUCTION_ORDER tu "Lenh san xuat (in tem)" thanh "In tem thanh pham".
 Ly do: man hinh nay chi con in tem thung / palet (cac nut chuyen trang thai lenh da bo khoi man hinh, chi thao tac o
 Dieu hanh san xuat MES). Chi sua Title, khong doi ScreenCode / ItemKey (menuUiScreen_PRODUCTION_ORDER) nen menu profile da luu khong doi.
 Chi doi khi Title van la ten cu do migration 066 tao; ten da duoc nguoi dung sua tay thi giu nguyen.
 SQL Server 2016. NOT EXECUTED: viet tu doc code, chua chay.
 Rollback: Rollback/203_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59230, 'Migration 203 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59231, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '202') THROW 59232, 'Migration 202 must be applied first.', 1;
IF OBJECT_ID(N'MES.FVN_UiScreen', N'U') IS NULL THROW 59233, 'MES.FVN_UiScreen is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '203') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;

    UPDATE MES.FVN_UiScreen
       SET Title = N'In tem thành phẩm'
     WHERE ScreenCode = 'PRODUCTION_ORDER'
       AND Title = N'Lệnh sản xuất (in tem)';

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('203', 'ProductionOrderScreenRenameLabelPrint');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
