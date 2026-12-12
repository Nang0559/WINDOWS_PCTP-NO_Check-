/*
 Migration 170: delivery session View read model also returns the line SourcePayload.
 The HVN delivery grid shows Cửa/Truyền/Xe/Hộp/Gear/Đơn vị; MES.FVN_DeliverySessionLine has no columns for them,
 so DeliverySessionOrderAdapter keeps them in SourcePayload and SessionViewGridMapper reads them back.
 Only change vs migration 143: l.SourcePayload added to the SELECT list (new last-but-one column, no existing column changes).
 Sessions created before this change have no such keys in SourcePayload and keep showing blanks until re-created.
 SQL Server 2016 compatible. Rollback: re-run the procedure from migration 143.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58410,N'Migration 170 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58411,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='143')
    THROW 58412,N'Phải chạy migration 143 trước migration 170.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='170')
    THROW 58413,N'Migration 170 đã được ghi nhận. Không chạy lại.',1;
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
        l.SourcePayload,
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
VALUES('170',N'Delivery session View read model returns SourcePayload (Cua/Truyen/Xe/Hop/Gear/DV)');
GO
