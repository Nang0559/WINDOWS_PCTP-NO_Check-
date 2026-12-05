/*
 Migration 201: NGAYNHAP (gio Viet Nam, GMT+7) va cac thuoc tinh LOT (CASX, SLSX, SATUS, LineCodes, DeptCode) cua dbo.vFVN_STOCKTP
 co cho doc tu MES, khong con chi doc tu cot bang FVN_STOCKTP.

 Quyet dinh mui gio (da chot): so cai MES giu UTC (TransactionAtUtc, khong doi). Chuyen sang gio Viet Nam (UTC+7, khong co gio mua he)
 NGAY TRONG vFVN_STOCKTP bang DATEADD(HOUR, 7, ...), de moi man hinh/bao cao doc view deu thay cung mot gio dia phuong.
 Khong cong +7 o noi khac (tranh cong hai lan); khong doi du lieu trong so cai.

 Thay doi:
 1) MES.FVN_ProductionLot them cot NULL: ShiftCode smallint (CASX), PlannedQty int (SLSX), ReceiptStatusCode smallint (SATUS, 1 = da dong LOT),
    LineCodes nvarchar(20), DeptCode nvarchar(20). Khong backfill, khong default: hang cu giu NULL.
 2) ALTER VIEW dbo.vFVN_STOCKTP (giu nguyen ten/thu tu/kieu cac cot so voi 200):
    - NGAYNHAP = thoi diem PROD_RECEIPT/NHAP_TP dau tien cua LOT (UTC+7, smalldatetime) neu LOT co MaterialLotId va co giao dich;
      nguoc lai giu cot bang.
    - CASX, SLSX, SATUS, LineCodes, DeptCode = COALESCE(cot ProductionLot, cot bang). Cho den khi cac duong ghi (NhapTpReceivingService /
      StockTpStatusRepository) ghi vao ProductionLot thi cot ProductionLot van NULL va view tra gia tri cot bang nhu truoc.

 CHUA LAM (can lam tiep, khong nam trong migration nay): sua duong ghi de dien 5 cot moi cua ProductionLot khi nhap kho / dong LOT / mo lai LOT.
 Yeu cau 200 (va 036/163 cho FVN_ProductionLot). SQL Server 2016. NOT EXECUTED: viet tu doc code, chua chay.
 Rollback: Rollback/201_ROLLBACK.sql (tra view ve 200; cot moi cua ProductionLot duoc giu lai vi chi them, khong mat du lieu).
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59210, 'Migration 201 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59211, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '200') THROW 59212, 'Migration 200 must be applied first.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionLot', N'U') IS NULL THROW 59213, 'MES.FVN_ProductionLot is missing.', 1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL THROW 59214, 'MES.FVN_InventoryTransaction is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '201') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;

    IF COL_LENGTH(N'MES.FVN_ProductionLot', N'ShiftCode') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ProductionLot ADD ShiftCode smallint NULL;');
    IF COL_LENGTH(N'MES.FVN_ProductionLot', N'PlannedQty') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ProductionLot ADD PlannedQty int NULL;');
    IF COL_LENGTH(N'MES.FVN_ProductionLot', N'ReceiptStatusCode') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ProductionLot ADD ReceiptStatusCode smallint NULL;');
    IF COL_LENGTH(N'MES.FVN_ProductionLot', N'LineCodes') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ProductionLot ADD LineCodes nvarchar(20) NULL;');
    IF COL_LENGTH(N'MES.FVN_ProductionLot', N'DeptCode') IS NULL
        EXEC(N'ALTER TABLE MES.FVN_ProductionLot ADD DeptCode nvarchar(20) NULL;');

    EXEC(N'
    ALTER VIEW dbo.vFVN_STOCKTP
    AS
    SELECT
        s.LOT, s.PART, ip.Description AS NAME,
        COALESCE(pl.ShiftCode, s.CASX) AS CASX,
        s.NGAYSX,
        COALESCE(pl.PlannedQty, s.SLSX) AS SLSX,
        CASE WHEN s.MaterialLotId IS NOT NULL AND r.FirstReceiptUtc IS NOT NULL
             THEN CONVERT(smalldatetime, DATEADD(HOUR, 7, r.FirstReceiptUtc))   -- ledger UTC -> gio Viet Nam (GMT+7)
             ELSE s.NGAYNHAP END AS NGAYNHAP,
        CASE WHEN s.MaterialLotId IS NULL THEN s.SLNHAP ELSE CONVERT(int, ISNULL(r.ReceivedQty,0)) END AS SLNHAP,
        s.NGAYXUAT, s.SLXUAT,
        CASE WHEN s.MaterialLotId IS NULL THEN NULL ELSE ISNULL(b.OnHandQty,0) END AS SLCONLAI,
        pp.ModelCode AS MODEL, s.SLCONLAITMP,
        COALESCE(pl.ReceiptStatusCode, s.SATUS) AS SATUS,
        s.NGAYNHAP1, s.SLNHAP1, s.NGAYNHAP2, s.SLNHAP2,
        s.NGAYNHAP3, s.SLNHAP3, s.NGAYNHAP4, s.SLNHAP4,
        s.NGAYNHAP5, s.SLNHAP5, s.STATUSNHAP, s.SP,
        COALESCE(pl.LineCodes, s.LineCodes) AS LineCodes,
        COALESCE(pl.DeptCode, s.DeptCode) AS DeptCode,
        s.SiteCode, s.MaterialLotId
    FROM dbo.FVN_STOCKTP AS s
    LEFT JOIN IFS.FVN_InventoryPart AS ip
        ON ip.SiteCode = s.SiteCode AND ip.PartNo = s.PART
    LEFT JOIN dbo.FVN_PartOperationalProfile AS pp
        ON pp.SiteCode = s.SiteCode AND pp.PartNo = s.PART
    LEFT JOIN MES.FVN_ProductionLot AS pl
        ON pl.SiteCode = s.SiteCode AND pl.MaterialLotId = s.MaterialLotId
    LEFT JOIN
    (
        SELECT SiteCode, PartNo, MaterialLotId, SUM(OnHandQty) AS OnHandQty
        FROM MES.FVN_InventoryBalance
        GROUP BY SiteCode, PartNo, MaterialLotId
    ) AS b
        ON b.SiteCode=s.SiteCode AND b.PartNo=s.PART AND b.MaterialLotId=s.MaterialLotId
    LEFT JOIN
    (
        SELECT SiteCode, PartNo, MaterialLotId,
               SUM(Quantity) AS ReceivedQty, MIN(TransactionAtUtc) AS FirstReceiptUtc
        FROM MES.FVN_InventoryTransaction
        WHERE MovementType = ''PROD_RECEIPT'' AND ReferenceType = ''NHAP_TP''
        GROUP BY SiteCode, PartNo, MaterialLotId
    ) AS r
        ON r.SiteCode=s.SiteCode AND r.PartNo=s.PART AND r.MaterialLotId=s.MaterialLotId;
    ');

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('201', N'vFVN_STOCKTP NGAYNHAP from ledger in GMT+7; CASX/SLSX/SATUS/LineCodes/DeptCode via MES.FVN_ProductionLot with table fallback');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
