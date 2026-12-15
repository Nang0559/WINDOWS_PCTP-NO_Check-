/*
 Migration 227 - line-level replacement lineage for customer-return deliveries.
 SQL Server 2016 compatible. Existing rows are linked only when exactly one return
 detail exists for the same ticket + PartNo; otherwise ReturnLineId remains NULL and
 the timeline deliberately keeps TICKET_LEVEL_AMBIGUOUS grouping.
*/
SET NOCOUNT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 61300, 'Run migration 227 in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='226')
    THROW 61301, 'Migration 226 must be applied before 227.', 1;
IF OBJECT_ID(N'dbo.FVN_HangChoGiao', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_PhieuTraHangCT', N'U') IS NULL
    THROW 61302, 'Return ticket / queued delivery tables are missing.', 1;

IF COL_LENGTH(N'dbo.FVN_HangChoGiao', N'PhieuTraHangCTId') IS NULL
    ALTER TABLE dbo.FVN_HangChoGiao ADD PhieuTraHangCTId int NULL;
GO

IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HangChoGiao_ReturnLine')
    ALTER TABLE dbo.FVN_HangChoGiao
        ADD CONSTRAINT FK_FVN_HangChoGiao_ReturnLine
        FOREIGN KEY (SiteCode, PhieuTraHangCTId)
        REFERENCES dbo.FVN_PhieuTraHangCT (SiteCode, Id);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_HangChoGiao')
               AND name=N'IX_FVN_HangChoGiao_ReturnLine')
    CREATE INDEX IX_FVN_HangChoGiao_ReturnLine
        ON dbo.FVN_HangChoGiao (SiteCode, PhieuTraHangCTId)
        INCLUDE (PhieuKhachTraId, PartNo, MaterialLotId)
        WHERE PhieuTraHangCTId IS NOT NULL;
GO

/* Backfill only a provably unique ticket + factory PartNo -> return detail. */
UPDATE h
SET PhieuTraHangCTId = uniqueLine.ReturnLineId
FROM dbo.FVN_HangChoGiao h
CROSS APPLY
(
    SELECT CASE WHEN COUNT_BIG(*)=1 THEN MIN(ct.Id) END AS ReturnLineId
    FROM dbo.FVN_PhieuTraHangCT ct
    WHERE ct.SiteCode=h.SiteCode
      AND ct.PhieuTraHangId=h.PhieuKhachTraId
      AND ct.PartNo=h.PartNo
) uniqueLine
WHERE h.PhieuKhachTraId IS NOT NULL
  AND h.PhieuTraHangCTId IS NULL
  AND uniqueLine.ReturnLineId IS NOT NULL;
GO

/* Keep the legacy read view's original columns and append the line key. */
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
       CAST(CASE WHEN h.PhieuTraHangCTId IS NULL THEN 'TICKET' ELSE 'LINE' END AS varchar(10)) AS LinkScope,
       CASE WHEN h.PhieuTraHangCTId IS NOT NULL THEN ct.Id ELSE NULL END AS ReturnLineId
FROM dbo.FVN_PhieuTraHangCT AS ct
JOIN dbo.FVN_HangChoGiao AS h
  ON h.SiteCode=ct.SiteCode AND h.PartNo=ct.PartNo AND h.PhieuKhachTraId=ct.PhieuTraHangId
 AND
 (
     (h.PhieuTraHangCTId IS NOT NULL AND h.PhieuTraHangCTId=ct.Id)
     OR
     (h.PhieuTraHangCTId IS NULL AND h.PhieuKhachTraId=ct.PhieuTraHangId)
 )
JOIN MES.FVN_MaterialLot AS ol
  ON ol.SiteCode=ct.SiteCode AND ol.PartNo=ct.PartNo AND ol.MaterialLotId=ct.MaterialLotId
JOIN MES.FVN_MaterialLot AS rl
  ON rl.SiteCode=h.SiteCode AND rl.PartNo=h.PartNo AND rl.MaterialLotId=h.MaterialLotId
WHERE ct.MaterialLotId IS NOT NULL AND h.MaterialLotId IS NOT NULL;
GO

/* Ticket-level fallback is retained as one grouped set; line-linked rows are partitioned by ReturnLineId.
   NULL PhieuTraHangCTId remains ticket-level; the repository labels multi-LOT on both sides TICKET_LEVEL_AMBIGUOUS. */
ALTER VIEW MES.vw_FVN_LotReplacementTicketLot
AS
WITH TicketMeta AS
(
    SELECT h.SiteCode,h.PhieuKhachTraId AS ReturnTicketId,h.PartNo,
           h.PhieuTraHangCTId AS ReturnLineId,
           CAST(CASE WHEN h.PhieuTraHangCTId IS NULL THEN 'TICKET' ELSE 'LINE' END AS varchar(10)) AS LinkScope,
           MAX(h.NgayGiao) AS NgayGiao,MAX(h.DinhDanhPhieuGiao) AS DinhDanhPhieuGiao
    FROM dbo.FVN_HangChoGiao h
    WHERE h.PhieuKhachTraId IS NOT NULL AND h.MaterialLotId IS NOT NULL
    GROUP BY h.SiteCode,h.PhieuKhachTraId,h.PartNo,h.PhieuTraHangCTId
),
Originals AS
(
    SELECT ct.SiteCode,ct.PhieuTraHangId AS ReturnTicketId,tm.ReturnLineId,tm.LinkScope,ct.PartNo,
           CAST('ORIGINAL' AS varchar(12)) AS LinkRole,ct.MaterialLotId,ml.LotNo,
           SUM(CONVERT(decimal(19,6),ct.SoLuong)) AS Quantity,
           tm.NgayGiao,tm.DinhDanhPhieuGiao
    FROM dbo.FVN_PhieuTraHangCT ct
    JOIN TicketMeta tm
      ON tm.SiteCode=ct.SiteCode AND tm.ReturnTicketId=ct.PhieuTraHangId AND tm.PartNo=ct.PartNo
     AND ((tm.ReturnLineId IS NOT NULL AND tm.ReturnLineId=ct.Id) OR tm.ReturnLineId IS NULL)
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=ct.SiteCode AND ml.PartNo=ct.PartNo AND ml.MaterialLotId=ct.MaterialLotId
    WHERE ct.MaterialLotId IS NOT NULL
    GROUP BY ct.SiteCode,ct.PhieuTraHangId,tm.ReturnLineId,tm.LinkScope,ct.PartNo,
             ct.MaterialLotId,ml.LotNo,tm.NgayGiao,tm.DinhDanhPhieuGiao
),
Replacements AS
(
    SELECT h.SiteCode,h.PhieuKhachTraId AS ReturnTicketId,h.PhieuTraHangCTId AS ReturnLineId,
           CAST(CASE WHEN h.PhieuTraHangCTId IS NULL THEN 'TICKET' ELSE 'LINE' END AS varchar(10)) AS LinkScope,
           h.PartNo,CAST('REPLACEMENT' AS varchar(12)) AS LinkRole,h.MaterialLotId,ml.LotNo,
           SUM(CONVERT(decimal(19,6),h.SoLuong)) AS Quantity,
           MAX(h.NgayGiao) AS NgayGiao,MAX(h.DinhDanhPhieuGiao) AS DinhDanhPhieuGiao
    FROM dbo.FVN_HangChoGiao h
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=h.SiteCode AND ml.PartNo=h.PartNo AND ml.MaterialLotId=h.MaterialLotId
    WHERE h.PhieuKhachTraId IS NOT NULL AND h.MaterialLotId IS NOT NULL
      AND EXISTS
      (
          SELECT 1 FROM dbo.FVN_PhieuTraHangCT ct
          WHERE ct.SiteCode=h.SiteCode AND ct.PhieuTraHangId=h.PhieuKhachTraId AND ct.PartNo=h.PartNo AND ct.MaterialLotId IS NOT NULL
            AND
            (
                (h.PhieuTraHangCTId IS NOT NULL AND ct.Id=h.PhieuTraHangCTId)
                OR (h.PhieuTraHangCTId IS NULL AND ct.PhieuTraHangId=h.PhieuKhachTraId)
            )
      )
    GROUP BY h.SiteCode,h.PhieuKhachTraId,h.PhieuTraHangCTId,h.PartNo,h.MaterialLotId,ml.LotNo
)
SELECT SiteCode,ReturnTicketId,ReturnLineId,LinkScope,PartNo,LinkRole,MaterialLotId,LotNo,Quantity,NgayGiao,DinhDanhPhieuGiao FROM Originals
UNION ALL
SELECT SiteCode,ReturnTicketId,ReturnLineId,LinkScope,PartNo,LinkRole,MaterialLotId,LotNo,Quantity,NgayGiao,DinhDanhPhieuGiao FROM Replacements;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='227')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('227',N'Line-level return detail linkage for replacement delivery lots');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='227';
GO
