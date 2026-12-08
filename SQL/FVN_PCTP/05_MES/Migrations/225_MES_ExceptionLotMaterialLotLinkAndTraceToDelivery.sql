/*
 Migration 225: close the LOT-identity gap of the exception flows and add one-call component LOT -> delivery trace.

 Problem (review of commit 4529b1b8):
   * dbo.FVN_PhieuTraHangCT had NO MaterialLotId (LotNo text only).
   * AffectedLot / PXLB_ReworkMovement / PXLB_CompensationMovement / TraHangQTChung{Xuat,Giao,NhapNG} have a nullable MaterialLotId that no
     writer fills and that migration 129 only reports (ApplyAllowed = 0). Reconciliation therefore LIKE-matches LOT text.
   * Replacement (giao bu) LOT is not linkable to the original LOT.
   * Component LOT -> finished LOT (usp_FVN_ComponentLot_Trace DOWNSTREAM) stops before the delivery.

 Changes (no writer is changed; nothing is deleted; nothing is guessed):
   1. dbo.FVN_PhieuTraHangCT: add MaterialLotId + composite FK (SiteCode, PartNo, MaterialLotId) + filtered index.
   2. AFTER INSERT/UPDATE trigger on each exception table fills MaterialLotId ONLY when it is NULL, the LOT is a single token (no ',')
      and dbo.ufn_FVN_ResolveMaterialLotId(..., @AllowLegacyKey = 1) maps to exactly one MES lot (same rule as 095/106/129).
      Composite LOT strings ("LOT1-SL1,LOT2-SL2") stay NULL on purpose: their quantity cannot be split, they stay reported as ambiguous.
   3. One-off, batched back-fill with the same rule (re-runnable).
   4. MES.vw_FVN_LotReplacementLink: original (returned) LOT -> replacement LOT queued for delivery, by exact MaterialLotId.
      Granularity is the return ticket (HangChoGiao.PhieuKhachTraId), not the line: LinkScope = 'TICKET'.
   5. MES.usp_FVN_ComponentLot_TraceToDelivery: wraps usp_FVN_ComponentLot_Trace and appends the delivery rows of every traced LOT via
      MaterialLotId (FVN_LUUPHIEUGIAOHANG_Lot, RESOLVED only) plus a conservative hint when an unresolved delivery row has the exact same PartNo + LOT text.

 SQL Server 2016 RTM compatible (no CREATE OR ALTER). Requires 018, 034, 095, 129. Apply after 224.
 NOT EXECUTED: written from reading the code. Run Diagnostics/225_ExceptionLotLinkCoverage.sql before and after.
 Rollback: Rollback/225_ROLLBACK.sql (links already written are kept: they are correct).
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59900, 'Migration 225 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224') THROW 59901, 'Migration 224 must be applied before 225.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '129') THROW 59902, 'Migration 129 must be applied before 225.', 1;
IF OBJECT_ID(N'dbo.ufn_FVN_ResolveMaterialLotId', N'FN') IS NULL THROW 59903, 'dbo.ufn_FVN_ResolveMaterialLotId (129) is missing.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_Trace', N'P') IS NULL THROW 59904, 'MES.usp_FVN_ComponentLot_Trace (034) is missing.', 1;
IF OBJECT_ID(N'MES.vw_FVN_DeliveredLot', N'V') IS NULL THROW 59905, 'MES.vw_FVN_DeliveredLot (095) is missing.', 1;
IF OBJECT_ID(N'dbo.FVN_PhieuTraHangCT', N'U') IS NULL THROW 59906, 'dbo.FVN_PhieuTraHangCT (018) is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '225') THROW 59907, 'Migration 225 was already applied.', 1;
GO

/* ------------------------------------------------------------------ 1. FVN_PhieuTraHangCT.MaterialLotId */
IF COL_LENGTH(N'dbo.FVN_PhieuTraHangCT', N'MaterialLotId') IS NULL
    ALTER TABLE dbo.FVN_PhieuTraHangCT ADD MaterialLotId bigint NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_PhieuTraHangCT_MESLot')
    ALTER TABLE dbo.FVN_PhieuTraHangCT ADD CONSTRAINT FK_FVN_PhieuTraHangCT_MESLot
        FOREIGN KEY (SiteCode, PartNo, MaterialLotId) REFERENCES MES.FVN_MaterialLot (SiteCode, PartNo, MaterialLotId);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_FVN_PhieuTraHangCT_MaterialLot' AND object_id = OBJECT_ID(N'dbo.FVN_PhieuTraHangCT'))
    CREATE INDEX IX_FVN_PhieuTraHangCT_MaterialLot ON dbo.FVN_PhieuTraHangCT (SiteCode, PartNo, MaterialLotId)
        INCLUDE (PhieuTraHangId, SoLuong) WHERE MaterialLotId IS NOT NULL;
GO

/* ------------------------------------------------------------------ 2. resolver triggers + 3. back-fill (one loop, same rule) */
DECLARE @T TABLE (Seq int IDENTITY(1,1), TableName sysname, LotCol sysname);
INSERT @T (TableName, LotCol) VALUES
 (N'FVN_PhieuTraHangCT',                 N'LotNo'),
 (N'FVN_PhieuXuLyBatThuongAffectedLot',  N'LotNo'),
 (N'FVN_PXLB_ReworkMovement',            N'LotNo'),
 (N'FVN_PXLB_CompensationMovement',      N'LotNo'),
 (N'FVN_TraHangQTChungXuat',             N'LotXuat'),
 (N'FVN_TraHangQTChungGiao',             N'LotGiao'),
 (N'FVN_TraHangQTChungNhapNG',           N'LotNhapLai');

DECLARE @i int = 1, @n int = (SELECT COUNT(*) FROM @T), @tbl sysname, @lot sysname, @trg sysname, @sql nvarchar(max), @rows int;
WHILE @i <= @n
BEGIN
    SELECT @tbl = TableName, @lot = LotCol FROM @T WHERE Seq = @i;
    SET @i += 1;

    IF OBJECT_ID(N'dbo.' + QUOTENAME(@tbl), N'U') IS NULL
       OR COL_LENGTH(N'dbo.' + @tbl, N'MaterialLotId') IS NULL
       OR COL_LENGTH(N'dbo.' + @tbl, @lot) IS NULL
       OR COL_LENGTH(N'dbo.' + @tbl, N'PartNo') IS NULL
       OR COL_LENGTH(N'dbo.' + @tbl, N'SiteCode') IS NULL
       OR COL_LENGTH(N'dbo.' + @tbl, N'Id') IS NULL
    BEGIN
        PRINT N'225: skipped ' + @tbl + N' (table or column missing).';
        CONTINUE;
    END;

    SET @trg = N'tr_' + @tbl + N'_ResolveMaterialLot';
    IF OBJECT_ID(N'dbo.' + QUOTENAME(@trg), N'TR') IS NOT NULL
        EXEC(N'DROP TRIGGER dbo.' + @trg);

    SET @sql = N'
CREATE TRIGGER dbo.' + QUOTENAME(@trg) + N' ON dbo.' + QUOTENAME(@tbl) + N'
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL(@@PROCID) > 1 RETURN;
    UPDATE t SET MaterialLotId = r.Id
    FROM dbo.' + QUOTENAME(@tbl) + N' AS t
    JOIN inserted AS i ON i.Id = t.Id
    CROSS APPLY (SELECT dbo.ufn_FVN_ResolveMaterialLotId(t.SiteCode, t.PartNo, t.' + QUOTENAME(@lot) + N', 1) AS Id) AS r
    WHERE t.MaterialLotId IS NULL AND r.Id IS NOT NULL
      AND NULLIF(LTRIM(RTRIM(t.' + QUOTENAME(@lot) + N')), N'''') IS NOT NULL
      AND CHARINDEX(N'','', t.' + QUOTENAME(@lot) + N') = 0;   -- composite LOT: never guess
END;';
    EXEC(@sql);

    /* batched back-fill */
    SET @sql = N'
UPDATE TOP (5000) t SET MaterialLotId = r.Id
FROM dbo.' + QUOTENAME(@tbl) + N' AS t
CROSS APPLY (SELECT dbo.ufn_FVN_ResolveMaterialLotId(t.SiteCode, t.PartNo, t.' + QUOTENAME(@lot) + N', 1) AS Id) AS r
WHERE t.MaterialLotId IS NULL AND r.Id IS NOT NULL
  AND NULLIF(LTRIM(RTRIM(t.' + QUOTENAME(@lot) + N')), N'''') IS NOT NULL
  AND CHARINDEX(N'','', t.' + QUOTENAME(@lot) + N') = 0;
SET @r = @@ROWCOUNT;';
    SET @rows = 1;
    WHILE @rows > 0
        EXEC sp_executesql @sql, N'@r int OUTPUT', @r = @rows OUTPUT;
END;
GO

/* ------------------------------------------------------------------ 4. original LOT -> replacement LOT */
IF OBJECT_ID(N'MES.vw_FVN_LotReplacementLink', N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_LotReplacementLink AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_LotReplacementLink
AS
SELECT ct.SiteCode,
       ct.PhieuTraHangId                  AS ReturnTicketId,
       ct.PartNo,
       ct.MaterialLotId                   AS OriginalMaterialLotId,
       ol.LotNo                           AS OriginalLotNo,
       ct.SoLuong                         AS ReturnedQty,
       h.Id                               AS HangChoGiaoId,
       h.MaterialLotId                    AS ReplacementMaterialLotId,
       rl.LotNo                           AS ReplacementLotNo,
       h.SoLuong                          AS ReplacementQty,
       h.LoaiYeuCauGiao,
       h.TrangThai,
       h.DinhDanhPhieuGiao,
       h.NgayGiao,
       CAST('TICKET' AS varchar(10))      AS LinkScope   -- ticket level, not line level: several return lines / replacement lots multiply
FROM dbo.FVN_PhieuTraHangCT AS ct
JOIN dbo.FVN_HangChoGiao AS h
  ON h.SiteCode = ct.SiteCode AND h.PhieuKhachTraId = ct.PhieuTraHangId AND h.PartNo = ct.PartNo
JOIN MES.FVN_MaterialLot AS ol ON ol.SiteCode = ct.SiteCode AND ol.PartNo = ct.PartNo AND ol.MaterialLotId = ct.MaterialLotId
JOIN MES.FVN_MaterialLot AS rl ON rl.SiteCode = h.SiteCode AND rl.PartNo = h.PartNo AND rl.MaterialLotId = h.MaterialLotId
WHERE ct.MaterialLotId IS NOT NULL AND h.MaterialLotId IS NOT NULL;
GO

/* ------------------------------------------------------------------ 5. component LOT -> ... -> delivery */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_TraceToDelivery', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentLot_TraceToDelivery AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentLot_TraceToDelivery
    @LotNo nvarchar(120),
    @Direction varchar(12) = 'DOWNSTREAM',
    @SiteCode nvarchar(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    CREATE TABLE #Trace
    (
        LevelNo int, RelationType nvarchar(40), FromLotNo nvarchar(400), FromPartNo nvarchar(200),
        ToLotNo nvarchar(400), ToPartNo nvarchar(200), ConsumedQty decimal(19,6), OrderNo nvarchar(200),
        OperationNo nvarchar(200), EventAtUtc datetime2(7), OperatorCode nvarchar(200),
        FromSiteCode nvarchar(60), ToSiteCode nvarchar(60), ToLotType nvarchar(40), ToLotStatus nvarchar(40),
        SupplierCode nvarchar(200), SupplierName nvarchar(500), ToLotSource nvarchar(60)
    );
    INSERT #Trace EXEC MES.usp_FVN_ComponentLot_Trace @LotNo = @LotNo, @Direction = @Direction, @SiteCode = @SiteCode;

    SELECT t.*,
           m.MaterialLotId AS ToMaterialLotId,
           d.DeliveryRowId, d.STT AS DeliveryStt, d.MAHANG AS DeliveryPart, d.NGAYGIAO AS DeliveryDate, d.PO_NO AS DeliveryPoNo,
           d.DeliveredLotNo, d.DeliveredQuantity,
           CASE WHEN @Direction <> 'DOWNSTREAM' THEN NULL
                WHEN d.DeliveryRowId IS NOT NULL THEN 'DELIVERED'
                WHEN t.ToLotType <> 'FG' THEN 'NOT_FINISHED_GOODS'
                WHEN EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot x
                             WHERE x.SiteCode = t.ToSiteCode AND x.ResolveStatus <> 'RESOLVED'
                               AND x.PartNo = t.ToPartNo AND UPPER(LTRIM(RTRIM(x.LotNo))) = UPPER(LTRIM(RTRIM(t.ToLotNo)))) THEN 'POSSIBLY_DELIVERED_UNRESOLVED'
                ELSE 'NO_DELIVERY_FOUND' END AS DeliveryStatus
    FROM #Trace AS t
    LEFT JOIN MES.FVN_MaterialLot AS m
           ON m.SiteCode = t.ToSiteCode AND m.PartNo = t.ToPartNo AND m.LotNo = t.ToLotNo
    LEFT JOIN MES.vw_FVN_DeliveredLot AS d
           ON @Direction = 'DOWNSTREAM' AND d.SiteCode = m.SiteCode AND d.MaterialLotId = m.MaterialLotId AND d.ResolveStatus = 'RESOLVED'
    ORDER BY t.LevelNo, t.FromLotNo, t.ToLotNo, d.DeliveryRowId, d.LotSeq;
END;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentLot_TraceToDelivery TO MES_Operator;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '225')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('225', N'Exception-flow LOT -> MaterialLotId triggers/back-fill, replacement LOT link view, component LOT trace to delivery');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '225';
GO
