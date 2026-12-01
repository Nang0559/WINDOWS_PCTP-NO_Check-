/*
 Migration 143: make delivery session read model line-centric and View-ready.
 - Persist DeliverySessionLineId on QR scans (138/139 source migrations).
 - Backfill links from existing allocations where the scan maps to exactly one line.
 - Return only real session lines (INNER JOIN), plus scanned QR, allocated LOT/location and shortage.
 SQL Server 2016 compatible; no STRING_AGG.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58400,N'Migration 143 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58401,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='142')
    THROW 58402,N'Phải chạy migration 142 trước migration 143.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NULL
    THROW 58403,N'Thiếu MES.FVN_DeliveryScan (migration 138).',1;
IF OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
    THROW 58404,N'Thiếu MES.FVN_DeliveryAllocation (migration 138).',1;
GO
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='143')
    RETURN;
GO

IF COL_LENGTH(N'MES.FVN_DeliveryScan',N'DeliverySessionLineId') IS NULL
    ALTER TABLE MES.FVN_DeliveryScan ADD DeliverySessionLineId bigint NULL;
GO

/* Backfill only when the scan has exactly one line link in allocations. */
;WITH ScanLine AS
(
    SELECT a.DeliverySessionId,a.DeliveryScanId,MIN(a.DeliverySessionLineId) AS DeliverySessionLineId
    FROM MES.FVN_DeliveryAllocation a
    WHERE a.DeliveryScanId IS NOT NULL
      AND a.AllocationStatus IN('ALLOCATED','POSTED')
    GROUP BY a.DeliverySessionId,a.DeliveryScanId
    HAVING COUNT(DISTINCT a.DeliverySessionLineId)=1
)
UPDATE s
SET s.DeliverySessionLineId=x.DeliverySessionLineId
FROM MES.FVN_DeliveryScan s
INNER JOIN ScanLine x
  ON x.DeliverySessionId=s.DeliverySessionId
 AND x.DeliveryScanId=s.DeliveryScanId
WHERE s.DeliverySessionLineId IS NULL;
GO

IF NOT EXISTS
(
    SELECT 1 FROM sys.foreign_keys
    WHERE parent_object_id=OBJECT_ID(N'MES.FVN_DeliveryScan')
      AND name=N'FK_FVN_DeliveryScan_Line'
)
    ALTER TABLE MES.FVN_DeliveryScan WITH CHECK
    ADD CONSTRAINT FK_FVN_DeliveryScan_Line
    FOREIGN KEY(DeliverySessionId,DeliverySessionLineId)
    REFERENCES MES.FVN_DeliverySessionLine(DeliverySessionId,DeliverySessionLineId);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_DeliveryScan') AND name=N'IX_FVN_DeliveryScan_SessionLine')
    CREATE INDEX IX_FVN_DeliveryScan_SessionLine
      ON MES.FVN_DeliveryScan(DeliverySessionId,DeliverySessionLineId,ScanStatus,DeliveryScanId)
      INCLUDE(ScanQty,LotNo,MaterialLotId,ScannedAtUtc);
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_ReadModel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliverySession_ReadModel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_ReadModel
    @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliverySessionId IS NULL
        THROW 58405,N'DeliverySessionId bắt buộc.',1;

    SELECT
        s.DeliverySessionId,s.SiteCode,s.CustomerNo,s.DeliveryMode,s.OrderSource,
        s.SessionDate,s.DeliveryHour,s.SessionStatus,s.CreatedBy,s.CreatedAtUtc,
        l.DeliverySessionLineId,l.SourceLineKey,l.CustomerPartNo,l.CatalogNo,l.FactoryPartNo,
        l.Description,l.Uom,l.RequiredQty,l.AllocatedQty,l.ShippedQty,l.DueAt,l.LineStatus,
        ISNULL(q.QrCount,0) AS QrCount,
        ISNULL(q.ScannedQty,0) AS ScannedQty,
        ISNULL(a.LotNo,N'') AS LotNo,
        ISNULL(a.LocationNo,N'') AS LocationNo,
        CASE WHEN l.RequiredQty-ISNULL(l.AllocatedQty,0)>0
             THEN l.RequiredQty-ISNULL(l.AllocatedQty,0) ELSE CONVERT(decimal(19,6),0) END AS ShortageQty
    FROM MES.FVN_DeliverySession s
    INNER JOIN MES.FVN_DeliverySessionLine l
      ON l.DeliverySessionId=s.DeliverySessionId
    OUTER APPLY
    (
        SELECT COUNT_BIG(*) AS QrCount,ISNULL(SUM(x.ScanQty),0) AS ScannedQty
        FROM
        (
            SELECT DISTINCT d.DeliveryScanId,d.ScanQty
            FROM MES.FVN_DeliveryScan d
            WHERE d.DeliverySessionId=s.DeliverySessionId
              AND d.DeliverySessionLineId=l.DeliverySessionLineId
              AND d.ScanStatus IN('RECEIVED','ACCEPTED','ALLOCATED','POSTED')
        ) x
    ) q
    OUTER APPLY
    (
        SELECT
          STUFF
          (
            (
              SELECT N', '+z.LotNo
              FROM
              (
                SELECT DISTINCT ml.LotNo
                FROM MES.FVN_DeliveryAllocation ax
                INNER JOIN MES.FVN_MaterialLot ml
                  ON ml.SiteCode=ax.SiteCode AND ml.PartNo=ax.PartNo AND ml.MaterialLotId=ax.MaterialLotId
                WHERE ax.DeliverySessionId=s.DeliverySessionId
                  AND ax.DeliverySessionLineId=l.DeliverySessionLineId
                  AND ax.AllocationStatus IN('ALLOCATED','POSTED')
              ) z
              ORDER BY z.LotNo
              FOR XML PATH(''),TYPE
            ).value('.','nvarchar(max)'),1,2,N''
          ) AS LotNo,
          STUFF
          (
            (
              SELECT N', '+z.LocationNo
              FROM
              (
                SELECT DISTINCT ax.LocationNo
                FROM MES.FVN_DeliveryAllocation ax
                WHERE ax.DeliverySessionId=s.DeliverySessionId
                  AND ax.DeliverySessionLineId=l.DeliverySessionLineId
                  AND ax.AllocationStatus IN('ALLOCATED','POSTED')
              ) z
              ORDER BY z.LocationNo
              FOR XML PATH(''),TYPE
            ).value('.','nvarchar(max)'),1,2,N''
          ) AS LocationNo
    ) a
    WHERE s.DeliverySessionId=@DeliverySessionId
    ORDER BY l.DeliverySessionLineId;
END;
GO

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('143',N'Delivery session View read model: line scan, LOT/location and shortage');
GO
