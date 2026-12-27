/*
 Migration 218A: don Giao DB (giao dac biet) luon thuoc MOT khach hang.
 Yeu cau: da ap dung 020 (FVN_Purchase_Order_DB_HD/CT), 142 (MES.FVN_CustomerMap).

 Van de: dbo.FVN_Purchase_Order_DB_HD khong co khach hang. Giao DB dung de giao bu NG / giao hang khong co don IFS hay bang rieng,
 nhung van phuc vu mot khach cu the; phieu Giao DB duoc upload tu phieu giao hang cua khach do. Khong co cot khach thi don cua khach nay
 hien o phieu khach khac, DongBoDaGiaoVaoDonGiaoDB noi theo STT co the ghi LOT sang dong cua khach khac, luong kho TP khong biet don thuoc khach nao.
 Nay:
 1. dbo.FVN_Purchase_Order_DB_HD.CustomerNo nvarchar(30) NULL + FK -> MES.FVN_CustomerMap(SiteCode, CustomerNo) + index (CustomerNo, NGAYLAP, NHAMAY).
 2. CHECK CK_FVN_Purchase_Order_DB_HD_Customer (WITH NOCHECK): header MOI hoac header duoc sua CustomerNo phai co khach; header cu chua gan van doc duoc.
    App (PhieuGiaoDBRepository) ghi CustomerNo = khach cua phieu giao hang dang mo va loc moi truy van theo khach do. Khoa phieu: 1 ngay + 1 nha may + 1 khach = 1 phieu.
 3. View MES.vFVN_GiaoDbHeaderUnassigned: header cu chua co khach (can gan).
 4. MES.usp_FVN_GiaoDb_AssignCustomer(@SiteCode, @IDP, @CustomerNo, @Actor): gan khach cho header cu (chi khi chua co khach, khach phai co trong CustomerMap).
 KHONG tu dong doan khach cho du lieu cu: phai gan thu cong (header cu chua gan se KHONG hien trong phieu giao hang cua bat ky khach nao cho den khi gan).
 Trien khai cung luc voi ban app moi: ban app cu insert header khong co CustomerNo se bi CHECK chan.
 Re-runnable. SQL Server 2016. NOT EXECUTED: viet tu doc code, phai chay thu tren DB co lap.
 Rollback: DROP FK/CHECK/index CustomerNo, DROP proc + view, ALTER TABLE ... DROP COLUMN CustomerNo (chi khi chua co header nao gan khach).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61350, 'Migration 218A may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'dbo.FVN_Purchase_Order_DB_HD', N'U') IS NULL THROW 61351, 'Table dbo.FVN_Purchase_Order_DB_HD is missing (migration 020).', 1;
IF OBJECT_ID(N'MES.FVN_CustomerMap', N'U') IS NULL THROW 61352, 'Table MES.FVN_CustomerMap is missing (migration 142).', 1;
GO
IF COL_LENGTH(N'dbo.FVN_Purchase_Order_DB_HD', N'CustomerNo') IS NULL
    EXEC(N'ALTER TABLE dbo.FVN_Purchase_Order_DB_HD ADD CustomerNo nvarchar(30) NULL;');
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_Purchase_Order_DB_HD_Customer')
    EXEC(N'ALTER TABLE dbo.FVN_Purchase_Order_DB_HD ADD CONSTRAINT FK_FVN_Purchase_Order_DB_HD_Customer
           FOREIGN KEY (SiteCode, CustomerNo) REFERENCES MES.FVN_CustomerMap (SiteCode, CustomerNo);');
GO
IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_Purchase_Order_DB_HD_Customer')
    EXEC(N'ALTER TABLE dbo.FVN_Purchase_Order_DB_HD WITH NOCHECK ADD CONSTRAINT CK_FVN_Purchase_Order_DB_HD_Customer
           CHECK (CustomerNo IS NOT NULL AND LEN(LTRIM(RTRIM(CustomerNo))) > 0);');
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_Purchase_Order_DB_HD_Customer' AND object_id = OBJECT_ID(N'dbo.FVN_Purchase_Order_DB_HD'))
    EXEC(N'CREATE INDEX IX_FVN_Purchase_Order_DB_HD_Customer ON dbo.FVN_Purchase_Order_DB_HD (CustomerNo, NGAYLAP, NHAMAY);');
GO
IF OBJECT_ID(N'MES.vFVN_GiaoDbHeaderUnassigned', N'V') IS NULL EXEC(N'CREATE VIEW MES.vFVN_GiaoDbHeaderUnassigned AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vFVN_GiaoDbHeaderUnassigned
AS
/* Header Giao DB cu chua gan khach: khong hien trong phieu giao hang cua khach nao cho den khi gan (MES.usp_FVN_GiaoDb_AssignCustomer). */
SELECT h.SiteCode, h.IDP, h.NAME, h.NGAYLAP, h.NHAMAY, h.NHAMAYNAME,
       COUNT(d.ID) AS LineCount,
       SUM(CASE WHEN ISNULL(d.STATUS, N'NG') = N'NG' THEN 1 ELSE 0 END) AS PendingLineCount,
       SUM(CASE WHEN ISNULL(d.STATUS, N'NG') = N'NG' THEN ISNULL(d.SOLUONG, 0) ELSE 0 END) AS PendingQty
FROM dbo.FVN_Purchase_Order_DB_HD h
LEFT JOIN dbo.FVN_Purchase_Order_DB_CT d ON d.SiteCode = h.SiteCode AND d.IDP = h.IDP
WHERE h.CustomerNo IS NULL OR LTRIM(RTRIM(h.CustomerNo)) = N''
GROUP BY h.SiteCode, h.IDP, h.NAME, h.NGAYLAP, h.NHAMAY, h.NHAMAYNAME;
GO
IF OBJECT_ID(N'MES.usp_FVN_GiaoDb_AssignCustomer', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_GiaoDb_AssignCustomer AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_GiaoDb_AssignCustomer
    @SiteCode   nvarchar(30),
    @IDP        int,
    @CustomerNo nvarchar(30),
    @Actor      nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = LTRIM(RTRIM(ISNULL(@SiteCode, N'')));
    SET @CustomerNo = LTRIM(RTRIM(ISNULL(@CustomerNo, N'')));
    SET @Actor = LTRIM(RTRIM(ISNULL(@Actor, N'')));
    IF @SiteCode = N'' OR @CustomerNo = N'' OR @Actor = N'' THROW 55340, 'SiteCode, CustomerNo and Actor are required.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_CustomerMap WHERE SiteCode = @SiteCode AND CustomerNo = @CustomerNo)
        THROW 55341, 'Customer is not declared in MES.FVN_CustomerMap for this Site.', 1;

    BEGIN TRAN;
    DECLARE @Current nvarchar(30);
    SELECT @Current = CustomerNo FROM dbo.FVN_Purchase_Order_DB_HD WITH (UPDLOCK, HOLDLOCK) WHERE SiteCode = @SiteCode AND IDP = @IDP;
    IF @@ROWCOUNT = 0 THROW 55342, 'Giao DB header not found.', 1;
    IF NULLIF(LTRIM(RTRIM(ISNULL(@Current, N''))), N'') IS NOT NULL
        THROW 55343, 'Header already has a customer; reassigning is not allowed (lines may already be delivered).', 1;
    UPDATE dbo.FVN_Purchase_Order_DB_HD SET CustomerNo = @CustomerNo WHERE SiteCode = @SiteCode AND IDP = @IDP;
    COMMIT;
    SELECT @SiteCode AS SiteCode, @IDP AS IDP, @CustomerNo AS CustomerNo, @Actor AS AssignedBy;
END;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '218A')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('218A', N'Giao DB headers belong to one customer: FVN_Purchase_Order_DB_HD.CustomerNo + assign proc');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '218A';
GO
