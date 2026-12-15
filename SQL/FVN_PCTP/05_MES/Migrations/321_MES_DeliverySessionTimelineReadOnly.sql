/*
 Migration 321: read-only event timeline for one canonical DeliverySession.
 Prerequisite: migration 143 (session line link on scans and canonical allocation model).
 SQL Server 2016 compatible. No DDL on form open and no data rewrite.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62100,N'Migration 321 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 62101,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='143')
    THROW 62102,N'Cần migration 143 trước migration 321.',1;
IF OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliverySessionLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliveryScan',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
    THROW 62103,N'Thiếu bảng session, scan, allocation hoặc MaterialLot canonical.',1;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_Timeline',N'P') IS NULL
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_DeliverySession_Timeline
    @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @DeliverySessionId IS NULL
        THROW 62110,N''DeliverySessionId là bắt buộc.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId)
        THROW 62111,N''Không tìm thấy phiên giao hàng.'',1;

    SELECT
        e.EventAtUtc,
        e.EventType,
        e.EventDescription,
        e.ActorCode,
        e.CustomerPartNo,
        e.FactoryPartNo,
        e.LotNo,
        e.Quantity,
        e.LocationNo,
        e.StatusCode,
        e.QrText,
        e.ReferenceNo
    FROM
    (
        SELECT
            s.CreatedAtUtc AS EventAtUtc, 1 AS EventOrder,
            CAST(''SESSION_CREATED'' AS varchar(30)) AS EventType,
            CAST(N''Tạo phiên giao hàng'' AS nvarchar(300)) AS EventDescription,
            s.CreatedBy AS ActorCode,
            CAST(NULL AS nvarchar(100)) AS CustomerPartNo,
            CAST(NULL AS nvarchar(100)) AS FactoryPartNo,
            CAST(NULL AS nvarchar(100)) AS LotNo,
            CAST(NULL AS decimal(19,6)) AS Quantity,
            CAST(NULL AS nvarchar(100)) AS LocationNo,
            CAST(s.SessionStatus AS varchar(30)) AS StatusCode,
            CAST(NULL AS nvarchar(200)) AS QrText,
            CONVERT(nvarchar(100),s.DeliverySessionId) AS ReferenceNo
        FROM MES.FVN_DeliverySession s
        WHERE s.DeliverySessionId=@DeliverySessionId

        UNION ALL

        SELECT
            l.CreatedAtUtc, 2,
            CAST(''LINE_CREATED'' AS varchar(30)),
            CAST(N''Thêm dòng mã hàng cần giao'' AS nvarchar(300)),
            s.CreatedBy,l.CustomerPartNo,l.FactoryPartNo,
            CAST(NULL AS nvarchar(100)),l.RequiredQty,
            CAST(NULL AS nvarchar(100)),CAST(l.LineStatus AS varchar(30)),
            CAST(NULL AS nvarchar(200)),
            CONVERT(nvarchar(100),l.DeliverySessionLineId)
        FROM MES.FVN_DeliverySessionLine l
        JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
        WHERE l.DeliverySessionId=@DeliverySessionId

        UNION ALL

        SELECT
            d.ScannedAtUtc, 3,
            CAST(''QR_SCAN'' AS varchar(30)),
            CAST(CASE WHEN d.ScanStatus IN(''RECEIVED'',''ACCEPTED'',''ALLOCATED'',''POSTED'') THEN N''Quét QR hợp lệ''
                      ELSE COALESCE(d.ValidationMessage,N''Quét QR không hợp lệ'') END AS nvarchar(300)),
            d.ScannedBy,l.CustomerPartNo,d.FactoryPartNo,d.LotNo,d.ScanQty,
            d.ScannerStationCode,CAST(d.ScanStatus AS varchar(30)),
            CAST(LEFT(d.QrPayload,200) AS nvarchar(200)),
            CONVERT(nvarchar(100),d.DeliveryScanId)
        FROM MES.FVN_DeliveryScan d
        LEFT JOIN MES.FVN_DeliverySessionLine l
          ON l.DeliverySessionId=d.DeliverySessionId
         AND l.DeliverySessionLineId=d.DeliverySessionLineId
        WHERE d.DeliverySessionId=@DeliverySessionId

        UNION ALL

        SELECT
            a.CreatedAtUtc, 4,
            CAST(''FIFO_ALLOCATED'' AS varchar(30)),
            CAST(N''Phân bổ thùng / tồn kho theo FIFO'' AS nvarchar(300)),
            a.CreatedBy,l.CustomerPartNo,a.PartNo,ml.LotNo,a.AllocatedQty,
            a.LocationNo,CAST(a.AllocationStatus AS varchar(30)),
            CAST(NULL AS nvarchar(200)),
            CONVERT(nvarchar(100),a.DeliveryAllocationId)
        FROM MES.FVN_DeliveryAllocation a
        JOIN MES.FVN_DeliverySessionLine l
          ON l.DeliverySessionId=a.DeliverySessionId
         AND l.DeliverySessionLineId=a.DeliverySessionLineId
        LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
        WHERE a.DeliverySessionId=@DeliverySessionId

        UNION ALL

        SELECT
            a.PostedAtUtc, 5,
            CAST(''STOCK_ISSUED'' AS varchar(30)),
            CAST(N''Ghi sổ xuất kho giao hàng'' AS nvarchar(300)),
            a.CreatedBy,l.CustomerPartNo,a.PartNo,ml.LotNo,a.AllocatedQty,
            a.LocationNo,CAST(N''POSTED'' AS varchar(30)),
            CAST(NULL AS nvarchar(200)),
            CONVERT(nvarchar(100),a.InventoryTransactionId)
        FROM MES.FVN_DeliveryAllocation a
        JOIN MES.FVN_DeliverySessionLine l
          ON l.DeliverySessionId=a.DeliverySessionId
         AND l.DeliverySessionLineId=a.DeliverySessionLineId
        LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
        WHERE a.DeliverySessionId=@DeliverySessionId
          AND a.PostedAtUtc IS NOT NULL

        UNION ALL

        SELECT
            s.ClosedAtUtc, 6,
            CAST(CASE WHEN s.SessionStatus=''CANCELLED'' THEN ''SESSION_CANCELLED''
                      ELSE ''SESSION_CONFIRMED'' END AS varchar(30)),
            CAST(CASE WHEN s.SessionStatus=''CANCELLED'' THEN N''Hủy phiên giao hàng''
                      ELSE N''Xác nhận / đóng phiên giao hàng'' END AS nvarchar(300)),
            s.ClosedBy,
            CAST(NULL AS nvarchar(100)),CAST(NULL AS nvarchar(100)),
            CAST(NULL AS nvarchar(100)),CAST(NULL AS decimal(19,6)),
            CAST(NULL AS nvarchar(100)),CAST(s.SessionStatus AS varchar(30)),
            CAST(NULL AS nvarchar(200)),
            CONVERT(nvarchar(100),s.DeliverySessionId)
        FROM MES.FVN_DeliverySession s
        WHERE s.DeliverySessionId=@DeliverySessionId
          AND s.ClosedAtUtc IS NOT NULL
    ) e
    WHERE e.EventAtUtc IS NOT NULL
    ORDER BY e.EventAtUtc DESC,e.EventOrder DESC,e.ReferenceNo DESC;
END');
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='321')
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('321',N'Read-only canonical delivery session event timeline');
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='321';
GO
