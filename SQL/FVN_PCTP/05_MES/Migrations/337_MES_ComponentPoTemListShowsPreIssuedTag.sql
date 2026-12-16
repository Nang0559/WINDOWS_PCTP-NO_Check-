/*
 Migration 337: tab "Danh sách tem" của PO linh kiện hiện tem thùng ngay từ lúc phát hành PO (migration 325/327),
 không chờ đến khi nhận hàng; ẩn cột mã thùng nội bộ (ContainerCode) để mỗi thùng chỉ thấy MỘT mã tem.
 Chỉ đổi view và cấu hình cột; không ghi dữ liệu nghiệp vụ. SQL Server 2016 compatible. Chạy lại được.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63700,N'Migration 337 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='324')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='327')
    THROW 63701,N'Cần migrations 324 và 327 trước migration 337.',1;
GO
ALTER VIEW MES.vw_FVN_UiComponentPoLot
AS
/* Dòng đã nhận: tem của thùng thực nhận. */
SELECT l.PurchaseOrderId, lot.SiteCode, lot.LotNo, lot.PartNo, lot.LotIssueDate, lot.IssuedQty, lot.ReceivedQty, lot.Status,
       h.ContainerCode, h.QrPayload AS ReceivedHuQr, rl.ReceivedQty AS ReceiptQty, h.HandlingUnitStatus, lp.PrintStatus
FROM MES.FVN_ComponentLot lot
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = lot.PurchaseOrderLineId
JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentLotId = lot.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = rl.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint lp ON lp.LabelPrintId = rl.ReceivedLabelPrintId
UNION ALL
/* Phần chưa nhận: tem đã cấp cho nhà cung cấp. */
SELECT l.PurchaseOrderId, lot.SiteCode, lot.LotNo, lot.PartNo, lot.LotIssueDate, lot.IssuedQty, lot.ReceivedQty, lot.Status,
       h.ContainerCode, h.QrPayload, CAST(NULL AS decimal(18,3)), h.HandlingUnitStatus, lp.PrintStatus
FROM MES.FVN_ComponentLot lot
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = lot.PurchaseOrderLineId
LEFT JOIN MES.FVN_HandlingUnit h ON h.QrPayload = lot.QrPayload AND h.SiteCode = lot.SiteCode
OUTER APPLY (SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p
             WHERE p.HandlingUnitId = h.HandlingUnitId ORDER BY p.LabelPrintId DESC) lp
WHERE lot.ReceivedQty < lot.IssuedQty
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentReceiptLine x WHERE x.ComponentLotId = lot.ComponentLotId);
GO
BEGIN TRY
    BEGIN TRANSACTION;
    UPDATE MES.FVN_UiScreenColumn SET IsVisible=0
     WHERE ScreenCode='COMPONENT_PO' AND RegionCode='LOTS' AND ColumnName='ContainerCode';
    UPDATE MES.FVN_UiScreenColumn SET Caption=N'Mã tem thùng (QR)'
     WHERE ScreenCode='COMPONENT_PO' AND RegionCode='LOTS' AND ColumnName='ReceivedHuQr';
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='337')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('337',N'Component PO tem list shows pre-issued box tag; hide internal container code');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
