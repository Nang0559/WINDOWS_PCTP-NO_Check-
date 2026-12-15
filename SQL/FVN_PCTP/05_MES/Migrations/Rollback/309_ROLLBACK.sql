/*
 Rollback migration 309 only before WP2b posting procedures start writing to the
 multi-LOT parent/line ledger. This restores the pre-309 HU-aggregate view.
 SQL Server 2016 compatible; no CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 60910,N'Rollback 309 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309')
    THROW 60911,N'Migration 309 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NULL
    THROW 60912,N'Thiếu ledger migration 309; không thể rollback tự động.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPosting)
   OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPostingLine)
    THROW 60913,N'Ledger đã có dữ liệu; không rollback để tránh mất dấu vết idempotency.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC sys.sp_executesql N'
ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId, h.SiteCode, h.ContainerCode, h.QrPayload,
       c.PartNo, c.MaterialLotId, ml.LotNo AS LotNo, c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
            THEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
            THEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''SPLIT_IN_USE'' ELSE ''SPLIT_PART_WIP'' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0 THEN ''PART_AVAILABLE''
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''WIP_IN_USE'' ELSE ''WIP_AVAILABLE'' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN ''NG_RETURNED''
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''CONSUMED''
         ELSE ''NOT_ISSUED'' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty,
       ISNULL(x.DirectReturnedQty,0) AS DirectReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
 SELECT SUM(CASE WHEN e.EventType=''OPENING_WIP'' THEN e.Quantity ELSE 0 END) OpeningWipQty,
        SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'') THEN e.Quantity ELSE 0 END) IssuedToWipQty,
        SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END) ConsumedQty,
        SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END) NgReturnedQty,
        SUM(CASE WHEN e.EventType=''DIRECT_RETURN'' THEN e.Quantity ELSE 0 END) DirectReturnedQty
 FROM MES.FVN_HandlingUnitMaterialEvent e
 WHERE e.HandlingUnitId=h.HandlingUnitId
) x;';
    DROP TABLE MES.FVN_HandlingUnitMultiLotPostingLine;
    DROP TABLE MES.FVN_HandlingUnitMultiLotPosting;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='309';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
