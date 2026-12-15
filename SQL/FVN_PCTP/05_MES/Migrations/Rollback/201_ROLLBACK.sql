/* Rollback 201: tra dbo.vFVN_STOCKTP ve dinh nghia cua migration 200. Giu lai 5 cot them o MES.FVN_ProductionLot (chi them, NULL, khong mat du lieu). NOT EXECUTED. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59291, 'Rollback 201 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '201') RETURN;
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
    LEFT JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = s.SiteCode AND ip.PartNo = s.PART
    LEFT JOIN dbo.FVN_PartOperationalProfile AS pp ON pp.SiteCode = s.SiteCode AND pp.PartNo = s.PART
    LEFT JOIN (SELECT SiteCode, PartNo, MaterialLotId, SUM(OnHandQty) AS OnHandQty
               FROM MES.FVN_InventoryBalance GROUP BY SiteCode, PartNo, MaterialLotId) AS b
        ON b.SiteCode=s.SiteCode AND b.PartNo=s.PART AND b.MaterialLotId=s.MaterialLotId
    LEFT JOIN (SELECT SiteCode, PartNo, MaterialLotId, SUM(Quantity) AS ReceivedQty
               FROM MES.FVN_InventoryTransaction
               WHERE MovementType = ''PROD_RECEIPT'' AND ReferenceType = ''NHAP_TP''
               GROUP BY SiteCode, PartNo, MaterialLotId) AS r
        ON r.SiteCode=s.SiteCode AND r.PartNo=s.PART AND r.MaterialLotId=s.MaterialLotId;
    ');
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '201';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
