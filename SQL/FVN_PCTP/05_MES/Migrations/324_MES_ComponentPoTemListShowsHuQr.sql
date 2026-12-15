/*
 Migration 324: tab "Danh sách tem" của màn hình "Phiếu đặt hàng linh kiện" (layout COMPONENT_PO, vùng LOTS)
 hiển thị mã định danh tem thực (QR HU, ví dụ FVN1|...|1), mã thùng HU, số lượng thùng và trạng thái in tem.
 Prerequisites: 056 (UI layout), 295 (HU label identity), 303 (receipt-time HU allocation), 320 (tem chỉ phát hành sau nhận hàng).
 SQL Server 2016 compatible. Forward-only; không xóa / ghi lại dữ liệu nghiệp vụ.
 Chỉ đổi: MES.vw_FVN_UiComponentPoLot (giữ nguyên các cột cũ, thêm 5 cột) và thêm / sắp xếp lại cột layout LOTS.
 Một LOT nhận nhiều đợt sẽ hiện nhiều dòng (mỗi dòng nhận = một thùng HU); LOT chưa nhận hàng vẫn hiện một dòng, cột tem để trống
 vì theo migration 320 tem thùng chỉ được phát hành sau khi xác nhận nhận hàng.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 62400,N'Migration 324 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 62401,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='056')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='303')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='320')
    THROW 62402,N'Cần migrations 056, 303 và 320 trước migration 324.',1;
IF OBJECT_ID(N'MES.vw_FVN_UiComponentPoLot',N'V') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
    THROW 62403,N'Thiếu view / bảng nền của danh sách tem PO.',1;
IF COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL
 OR COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedLabelPrintId') IS NULL
    THROW 62404,N'Thiếu cột ReceivedHandlingUnitId / ReceivedLabelPrintId (migration 303).',1;
GO

ALTER VIEW MES.vw_FVN_UiComponentPoLot
AS
SELECT l.PurchaseOrderId, lot.SiteCode, lot.LotNo, lot.PartNo, lot.LotIssueDate, lot.IssuedQty, lot.ReceivedQty, lot.Status,
       h.ContainerCode, h.QrPayload AS ReceivedHuQr, rl.ReceivedQty AS ReceiptQty, h.HandlingUnitStatus, lp.PrintStatus
FROM MES.FVN_ComponentLot lot
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = lot.PurchaseOrderLineId
LEFT JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentLotId = lot.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = rl.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint lp ON lp.LabelPrintId = rl.ReceivedLabelPrintId;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='324')
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_UiScreen WHERE ScreenCode='COMPONENT_PO')
        BEGIN
            INSERT MES.FVN_UiScreenColumn (ScreenCode, RegionCode, ColumnName, Caption, SequenceNo, Width, Align, DisplayFormat, IsVisible)
            SELECT 'COMPONENT_PO','LOTS',v.ColumnName,v.Caption,v.SequenceNo,v.Width,v.Align,v.DisplayFormat,1
            FROM (VALUES
                 ('ReceivedHuQr',      N'Mã định danh tem / QR HU', 2, 320, 'LEFT',  CONVERT(varchar(24),NULL)),
                 ('ContainerCode',     N'Mã thùng HU',              3, 170, 'LEFT',  NULL),
                 ('ReceiptQty',        N'SL thùng (nhận)',          7,  90, 'RIGHT', 'N0'),
                 ('HandlingUnitStatus',N'Trạng thái thùng',         9, 120, 'LEFT',  NULL),
                 ('PrintStatus',       N'Trạng thái in tem',       10, 110, 'LEFT',  NULL)) v(ColumnName,Caption,SequenceNo,Width,Align,DisplayFormat)
            WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_UiScreenColumn c
                             WHERE c.ScreenCode='COMPONENT_PO' AND c.RegionCode='LOTS' AND c.ColumnName=v.ColumnName);

            /* Sắp lại thứ tự để mã tem nằm sát Số lot: LotNo, QR HU, Mã thùng, Mã vật tư, Ngày, SL theo tem, SL nhận, SL thực tế, ... */
            UPDATE c SET SequenceNo=CASE c.ColumnName
                    WHEN 'LotNo' THEN 1 WHEN 'ReceivedHuQr' THEN 2 WHEN 'ContainerCode' THEN 3 WHEN 'PartNo' THEN 4
                    WHEN 'LotIssueDate' THEN 5 WHEN 'IssuedQty' THEN 6 WHEN 'ReceiptQty' THEN 7 WHEN 'ReceivedQty' THEN 8
                    WHEN 'HandlingUnitStatus' THEN 9 WHEN 'PrintStatus' THEN 10 WHEN 'Status' THEN 11 ELSE c.SequenceNo END
            FROM MES.FVN_UiScreenColumn c
            WHERE c.ScreenCode='COMPONENT_PO' AND c.RegionCode='LOTS' AND c.ColumnName<>'PurchaseOrderId';
        END;
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('324', N'Component PO tem list shows HU QR identity, container, receipt qty and print status');
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
