/*
 Migration 094: dbo.vFVN_NhapTP - the finished-goods "waiting for warehouse receipt" worklist (replaces B7R2_FCC.dbo.vNhapTP).

 Built on the MES model of dbo.vFVN_MES_ProductionReceiptWorklist (034) - no B30AccDoc / vB20Item / Stocktp - and SITE-SCOPED:
 every row carries SiteCode and C# must filter "SiteCode = @site" (ReceivingWorklistFilter.SiteScope).
 Added versus 034 (the C# worklist filter ReceivingWorklistFilter.WhereClause needs them; the 034 view does not have them and
 the filter fails with "Invalid column name 'SLSX_DA_LUU'"):
   SLSX_DA_LUU   = FVN_STOCKTP.SLSX already saved at receipt time (0 when the LOT has no FVN_STOCKTP row yet)
   NGAY_NHAP     = FVN_STOCKTP.NGAYNHAP
   SL_SE_NHAP    = N''   (legacy placeholder column, kept so SELECT lists do not break)
   KET_THUC_LOT  = 1 only when the LOT was closed manually (FVN_STOCKTP.SATUS = 1), exactly like legacy vNhapTP. In 034 it meant
                   "received >= produced", which can never be 1 for a row of the worklist and would make "reopen LOT" impossible.
   MODEL         = dbo.FVN_PartOperationalProfile.ModelCode (034 returned NULL).
 NOT ported (needs an owner decision, see the hand-over note): legacy branch 2 (customer returns, stocktptrahang) and branch 3
 (stock of part numbers no longer produced). SL_DA_TRA is 0 and LY_DO_TRA is NULL, as in 034.
 SQL Server 2016 (no CREATE OR ALTER needed). Re-runnable (drops and recreates the view). Apply after 034 and 093.
 Rollback: DROP VIEW dbo.vFVN_NhapTP;  DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '094';
*/
SET NOCOUNT ON;
GO
DECLARE @missing nvarchar(max) = N'';
IF DB_NAME() <> N'FVN_PCTP'
    SET @missing += N' [database must be FVN_PCTP]';
ELSE IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    SET @missing += N' [MES.FVN_SchemaMigration]';
ELSE
BEGIN
    /* migrations that create the objects used below: 015 = FVN_STOCKTP / PartOperationalProfile, 034 = ProductionLot */
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '015') SET @missing += N' [migration 015 not applied]';
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '034') SET @missing += N' [migration 034 not applied]';
    IF OBJECT_ID(N'MES.FVN_ProductionLot', N'U') IS NULL          SET @missing += N' [MES.FVN_ProductionLot]';
    IF OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL            SET @missing += N' [MES.FVN_MaterialLot]';
    IF OBJECT_ID(N'MES.FVN_ProductionOrder', N'U') IS NULL        SET @missing += N' [MES.FVN_ProductionOrder]';
    IF OBJECT_ID(N'MES.FVN_InventoryBalance', N'U') IS NULL       SET @missing += N' [MES.FVN_InventoryBalance]';
    IF OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL   SET @missing += N' [MES.FVN_InventoryTransaction]';
    IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL                SET @missing += N' [dbo.FVN_STOCKTP]';
    IF OBJECT_ID(N'dbo.FVN_PartOperationalProfile', N'U') IS NULL SET @missing += N' [dbo.FVN_PartOperationalProfile]';
    IF OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL          SET @missing += N' [IFS.FVN_InventoryPart]';
END
IF @missing <> N''
BEGIN
    DECLARE @msg nvarchar(2000) = N'Migration 094 prerequisites missing:' + @missing + N'. Nothing was changed. Run 05_MES/Diagnostics/094_PrerequisiteCheck.sql, apply the missing migrations in order, then re-run 094.';
    RAISERROR(@msg, 16, 1);
    SET NOEXEC ON;
END
GO

IF OBJECT_ID(N'dbo.vFVN_NhapTP', N'V') IS NOT NULL DROP VIEW dbo.vFVN_NhapTP;   -- re-runnable without CREATE OR ALTER (re-grant SELECT if you had granted it)
GO
/* Views bind their tables at compile time even under SET NOEXEC ON, so the CREATE is dynamic: when a prerequisite is missing it is skipped. */
EXEC(N'
CREATE VIEW dbo.vFVN_NhapTP
AS
SELECT
    CONVERT(int, pl.ProductionLotId)                                   AS STT,
    ml.LotNo                                                           AS FIND,
    ml.LotNo                                                           AS LOT_NO,
    CONVERT(nvarchar(100), COALESCE(NULLIF(RTRIM(pp.ModelCode), N''''), N'''')) AS MODEL,
    ip.Description                                                     AS TEN_SAN_PHAM,
    ml.PartNo                                                          AS MA_SAN_PHAM,
    TRY_CONVERT(int, LEFT(ISNULL(o.ShiftCode, N''''), 1))                AS CA_SAN_XUAT,
    ISNULL(o.ProductionDate, ml.ManufacturedDate)                      AS NGAY_SAN_XUAT,
    CONVERT(int, CASE WHEN ISNULL(pl.FinalGoodQty, pl.GoodQty) > 2147483647
                      THEN 2147483647 ELSE ISNULL(pl.FinalGoodQty, pl.GoodQty) END) AS SL_DA_SAN_XUAT,
    st.NGAYNHAP                                                        AS NGAY_NHAP,
    CONVERT(int, ISNULL(rcv.ReceivedQty, 0))                           AS SL_DA_NHAP,
    CONVERT(int, 0)                                                    AS SL_DA_TRA,
    CAST(NULL AS nvarchar(250))                                        AS LY_DO_TRA,
    CONVERT(int, ISNULL(bal.OnHandQty, 0))                             AS TON_KHO_TP,
    CAST(N'''' AS nvarchar(50))                                          AS SL_SE_NHAP,
    CONVERT(int, CASE WHEN ISNULL(st.SATUS, 0) = 1 THEN 1 ELSE 0 END) AS KET_THUC_LOT,
    CONVERT(int, ISNULL(st.SLSX, 0))                                   AS SLSX_DA_LUU,
    o.SiteCode                                                         AS SiteCode,
    o.OrderNo, pl.ProductionLotId, pl.MaterialLotId,
    ISNULL(pl.FinalGoodQty, pl.GoodQty)                                AS GoodQty,
    ISNULL(pl.FinalNgQty, pl.NgQty)                                    AS NgQty,
    ml.LotType, ml.LotStatus
FROM MES.FVN_ProductionLot AS pl
JOIN MES.FVN_MaterialLot   AS ml ON ml.MaterialLotId = pl.MaterialLotId
JOIN MES.FVN_ProductionOrder AS o ON o.ProductionOrderId = pl.ProductionOrderId
LEFT JOIN IFS.FVN_InventoryPart AS ip
       ON ip.SiteCode = ml.SiteCode AND ip.PartNo = ml.PartNo
LEFT JOIN dbo.FVN_PartOperationalProfile AS pp
       ON pp.SiteCode = ml.SiteCode AND pp.PartNo = ml.PartNo
OUTER APPLY
(
    SELECT TOP (1) s.NGAYNHAP, s.SATUS, s.SLSX
    FROM dbo.FVN_STOCKTP AS s
    WHERE s.SiteCode = ml.SiteCode
      AND (s.MaterialLotId = ml.MaterialLotId OR (s.MaterialLotId IS NULL AND s.LOT = ml.LotNo))
    ORDER BY CASE WHEN s.MaterialLotId = ml.MaterialLotId THEN 0 ELSE 1 END
) AS st
OUTER APPLY
(
    SELECT SUM(b.OnHandQty) AS OnHandQty
    FROM MES.FVN_InventoryBalance AS b
    WHERE b.SiteCode = ml.SiteCode AND b.PartNo = ml.PartNo
      AND b.MaterialLotId = ml.MaterialLotId AND b.StockState = ''AVAILABLE''
) AS bal
OUTER APPLY
(
    SELECT SUM(t.Quantity) AS ReceivedQty
    FROM MES.FVN_InventoryTransaction AS t
    WHERE t.SiteCode = ml.SiteCode AND t.PartNo = ml.PartNo
      AND t.MaterialLotId = ml.MaterialLotId
      AND t.MovementType = ''PROD_RECEIPT'' AND t.ReferenceType = ''NHAP_TP''
) AS rcv
WHERE pl.IsFinishedProduct = 1 AND o.Status = ''COMPLETED''
');
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '094')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('094', N'vFVN_NhapTP receiving worklist per Site');
GO
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '094';
GO
SET NOEXEC OFF;
GO
