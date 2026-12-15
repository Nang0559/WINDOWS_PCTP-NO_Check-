/*
 Migration 200: SLNHAP (so luong da dang ky nhap cua LOT) cua dbo.vFVN_STOCKTP doc tu so cai MES, khong doc tu cot bang.
 Quyet dinh: so dang ky nhap khong luu o SlotLot (dong SlotLot mat khi xuat het, cap vi tri khong phai cap LOT).
 Nguon chuan = MES.FVN_InventoryTransaction: MovementType='PROD_RECEIPT' AND ReferenceType='NHAP_TP' (dung bo loc ma
 NhapTpReceivingService ghi, khoa idempotency la MaPhieu:SoPhieuTong). SLNHAP = SUM(Quantity) theo MaterialLotId.
 Thay doi: ALTER VIEW dbo.vFVN_STOCKTP; chi doi cot SLNHAP, giu nguyen ten/thu tu/kieu moi cot khac (so voi 015).
 Cung kieu voi SLCONLAI: dong chua co MaterialLotId (legacy) giu gia tri cot bang.
 KHONG doi: NGAYNHAP (ledger la UTC, cot bang la gio may; doi nguon can quyet dinh mui gio rieng), SATUS, SLSX, CASX,
 NGAYSX, LineCodes, DeptCode. Cot bang SLNHAP van duoc ghi (bong) cho den khi bo duong ghi cu; doi soat bang
 Diagnostics/200_StockTpReceiptRegistryReconcile.sql TRUOC khi ap dung.
 Khong sua du lieu. Yeu cau 015 (va 025/135 cho ledger). SQL Server 2016. NOT EXECUTED: viet tu doc code, chua chay.
 Rollback: Rollback/200_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59200, 'Migration 200 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59201, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'dbo.vFVN_STOCKTP', N'V') IS NULL THROW 59202, 'dbo.vFVN_STOCKTP is missing (migration 015).', 1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL THROW 59203, 'MES.FVN_InventoryTransaction is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '200') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC(N'
    ALTER VIEW dbo.vFVN_STOCKTP
    AS
    SELECT
        s.LOT, s.PART, ip.Description AS NAME, s.CASX, s.NGAYSX, s.SLSX,
        s.NGAYNHAP,
        CASE WHEN s.MaterialLotId IS NULL THEN s.SLNHAP ELSE CONVERT(int, ISNULL(r.ReceivedQty,0)) END AS SLNHAP,
        s.NGAYXUAT, s.SLXUAT,
        CASE WHEN s.MaterialLotId IS NULL THEN NULL ELSE ISNULL(b.OnHandQty,0) END AS SLCONLAI,
        pp.ModelCode AS MODEL, s.SLCONLAITMP, s.SATUS,
        s.NGAYNHAP1, s.SLNHAP1, s.NGAYNHAP2, s.SLNHAP2,
        s.NGAYNHAP3, s.SLNHAP3, s.NGAYNHAP4, s.SLNHAP4,
        s.NGAYNHAP5, s.SLNHAP5, s.STATUSNHAP, s.SP,
        s.LineCodes, s.DeptCode, s.SiteCode, s.MaterialLotId
    FROM dbo.FVN_STOCKTP AS s
    LEFT JOIN IFS.FVN_InventoryPart AS ip
        ON ip.SiteCode = s.SiteCode AND ip.PartNo = s.PART
    LEFT JOIN dbo.FVN_PartOperationalProfile AS pp
        ON pp.SiteCode = s.SiteCode AND pp.PartNo = s.PART
    LEFT JOIN
    (
        SELECT SiteCode, PartNo, MaterialLotId, SUM(OnHandQty) AS OnHandQty
        FROM MES.FVN_InventoryBalance
        GROUP BY SiteCode, PartNo, MaterialLotId
    ) AS b
        ON b.SiteCode=s.SiteCode AND b.PartNo=s.PART AND b.MaterialLotId=s.MaterialLotId
    LEFT JOIN
    (
        SELECT SiteCode, PartNo, MaterialLotId, SUM(Quantity) AS ReceivedQty
        FROM MES.FVN_InventoryTransaction
        WHERE MovementType = ''PROD_RECEIPT'' AND ReferenceType = ''NHAP_TP''
        GROUP BY SiteCode, PartNo, MaterialLotId
    ) AS r
        ON r.SiteCode=s.SiteCode AND r.PartNo=s.PART AND r.MaterialLotId=s.MaterialLotId;
    ');
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('200', N'vFVN_STOCKTP.SLNHAP read from MES ledger (PROD_RECEIPT / NHAP_TP)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
