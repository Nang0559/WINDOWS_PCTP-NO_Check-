/*
 Migration 199: dong bang cot SLCONLAI cua dbo.FVN_STOCKTP (STOCKTP khong con la nguon ton).

 Boi canh: ton kho thanh phan/thanh pham chi duoc ghi vao MES.FVN_InventoryBalance (dbo.usp_FVN_PCTP_PostStockMovement). dbo.vFVN_STOCKTP
 (015) da doc SLCONLAI tu so cai MES, khong doc tu bang. Cot dbo.FVN_STOCKTP.SLCONLAI chi con la phan du cua thiet ke cu; mot UPDATE truc
 tiep vao no se tao ra mot con so thu hai ma khong ai doc, de gay hieu nham khi doi chieu.
 Thay doi: 1 trigger AFTER INSERT, UPDATE. Nem loi 59110 khi mot dong dat SLCONLAI khac 0 (INSERT moi) hoac doi SLCONLAI sang gia tri khac 0
 khac gia tri cu. Cho phep: INSERT voi SLCONLAI = 0 (mac dinh), UPDATE khong dong cham SLCONLAI, UPDATE ve 0. Khong dong cham cot khac
 (SLNHAP, SLSX, SATUS, NGAYNHAP... van la so dang ky LOT cua nhap kho) va KHONG dong cham SLCONLAITMP (luong YMVN cu con ghi cot nay).
 Loi thoat co kiem soat cho di tru du lieu: EXEC sys.sp_set_session_context N'FVN_STOCKTP_QTY_UNLOCK', N'1' trong dung session do.
 Khong sua du lieu, khong sua proc/view. Doc lap: co the ap dung sau 172 (khong yeu cau 173-198). SQL Server 2016. NOT EXECUTED: viet tu doc code,
 chua co SQL Server de chay. Chay tren ban sao truoc. Rollback: Rollback/199_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59100, 'Migration 199 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59101, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL THROW 59102, 'dbo.FVN_STOCKTP is missing (migration 015).', 1;
IF COL_LENGTH(N'dbo.FVN_STOCKTP', N'SLCONLAI') IS NULL THROW 59103, 'dbo.FVN_STOCKTP.SLCONLAI is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '199') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.TR_FVN_STOCKTP_NoQuantityWrite', N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_STOCKTP_NoQuantityWrite;
    EXEC(N'
CREATE TRIGGER dbo.TR_FVN_STOCKTP_NoQuantityWrite ON dbo.FVN_STOCKTP AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(SLCONLAI) RETURN;
    IF CONVERT(nvarchar(10), SESSION_CONTEXT(N''FVN_STOCKTP_QTY_UNLOCK'')) = N''1'' RETURN;
    IF EXISTS (SELECT 1 FROM inserted i
               WHERE ISNULL(i.SLCONLAI, 0) <> 0
                 AND NOT EXISTS (SELECT 1 FROM deleted d
                                 WHERE d.SiteCode = i.SiteCode AND d.LOT = i.LOT AND ISNULL(d.SLCONLAI, 0) = ISNULL(i.SLCONLAI, 0)))
        THROW 59110, N''dbo.FVN_STOCKTP.SLCONLAI is no longer a stock source. Post quantity through dbo.usp_FVN_PCTP_PostStockMovement (MES.FVN_InventoryBalance).'', 1;
END');
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('199', N'Fence dbo.FVN_STOCKTP.SLCONLAI: quantity is written only through the MES inventory ledger');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
/* Kiem tra day du: Diagnostics/199_VerifyStockTpQuantityFence.sql (bang rong thi trigger khong no => INCONCLUSIVE).
   Truoc khi ap dung: xu ly 2 noi con ghi SLCONLAI bang ten tran STOCKTP (xem INVENTORY_CANONICAL_CUTOVER_STATUS.md).
   Kiem tra thu cong (tren ban sao, trong transaction roi ROLLBACK):
   BEGIN TRAN; UPDATE TOP (1) dbo.FVN_STOCKTP SET SLCONLAI = ISNULL(SLCONLAI,0) + 1;  -- phai loi 59110
   ROLLBACK;
   BEGIN TRAN; UPDATE TOP (1) dbo.FVN_STOCKTP SET SLNHAP = SLNHAP;                      -- phai thanh cong
   ROLLBACK; */
