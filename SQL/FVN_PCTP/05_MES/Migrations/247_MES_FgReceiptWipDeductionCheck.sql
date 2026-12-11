/*
 Migration 247: kiểm tra trừ tồn 30-WIP khi nhập kho thành phẩm (chỉ đọc, không chặn nghiệp vụ).

 Hiện trạng code (commit 60caffd1):
   - MES.usp_FVN_ProductionOperation_Complete (034/216/217): công đoạn cuối của LOT thành phẩm
     (@NextStepId IS NULL AND @IsFinishedProduct = 1) KHÔNG ghi PROD_RECEIPT vào WIP.
   - NhapTpReceivingService.NhapTpVaoSlot -> StockMovementService.Receive: ghi PROD_RECEIPT/NHAP_TP
     thẳng vào Slot FG (StockState AVAILABLE), không có dòng ISSUE/MOVE nào rời 30-WIP.
   => Sổ cái PCTP không cộng rồi trừ 30-WIP cho thành phẩm; tồn 30-WIP của LOT thành phẩm phải luôn = 0.
   Migration 245 mô tả luồng IFS (nhận vào MANUFACTURING default, thường 30-WIP, rồi chuyển sang kho FG);
   view này đối chiếu hai luồng để phát hiện lệch trước khi quyết định có post WIP -> FG hay không.

 MES.vw_FVN_FgReceiptWipDeductionCheck, một dòng / LOT thành phẩm MES:
   WipCreditedQty  = PROD_RECEIPT vào Location nhận sau sản xuất (245) của LOT
   WipDebitedQty   = ISSUE/MOVE/SCRAP/ADJUST_OUT rời Location đó của LOT
   WipOnHandQty    = MES.FVN_InventoryBalance tại Location đó của LOT
   WipCheckStatus:
     NO_RECEIPT_LOCATION  part chưa có MANUFACTURING default READY (xem 245)
     NOT_RECEIVED         chưa nhập kho thành phẩm
     WIP_NOT_DEDUCTED     đã nhập kho nhưng LOT còn tồn ở Location nhận (cộng hai lần: WIP + FG)
     WIP_BYPASSED         đã nhập kho, 30-WIP không bao giờ được cộng (đúng hiện trạng code, IFS lệch PCTP)
     OK                   WIP được cộng và trừ hết khi nhập kho

 Apply after 217 and 245. Re-runnable. SQL Server 2016; không dùng CREATE OR ALTER.
 Rollback: Rollback/247_ROLLBACK.sql. NOT EXECUTED trên SQL Server trong phiên này.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 58010, N'Migration 247 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '217')
    THROW 58011, N'Cần chạy migration 217 trước migration 247.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '245')
    THROW 58012, N'Cần chạy migration 245 trước migration 247.', 1;
IF OBJECT_ID(N'MES.vFVN_ProductionLotFgReconciliation', N'V') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_PartProductionReceiptDestination', N'V') IS NULL
   OR OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_InventoryBalance', N'U') IS NULL
    THROW 58013, N'Thiếu view 217/245 hoặc sổ cái MES.FVN_InventoryTransaction / FVN_InventoryBalance.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.vw_FVN_FgReceiptWipDeductionCheck', N'V') IS NULL
        EXEC(N'CREATE VIEW MES.vw_FVN_FgReceiptWipDeductionCheck AS SELECT 1 AS X;');

    EXEC(N'
    ALTER VIEW MES.vw_FVN_FgReceiptWipDeductionCheck
    AS
    SELECT
        r.SiteCode,
        r.OrderNo,
        r.ProductionLotId,
        r.MaterialLotId,
        r.ProductPartNo AS PartNo,
        r.ProducedGoodQty,
        r.ReceivedQty AS FgReceivedQty,
        r.ReconStatus,
        d.ReceiptStatus,
        d.ReceiptLocationNo,
        d.ReceiptIfsWarehouseCode,
        d.ReceiptAreaCode,
        ISNULL(cr.Qty, 0) AS WipCreditedQty,
        ISNULL(db.Qty, 0) AS WipDebitedQty,
        ISNULL(bal.Qty, 0) AS WipOnHandQty,
        CASE
            WHEN d.ReceiptStatus IS NULL OR d.ReceiptStatus <> ''READY'' THEN ''NO_RECEIPT_LOCATION''
            WHEN r.ReceivedQty = 0 THEN ''NOT_RECEIVED''
            WHEN ISNULL(bal.Qty, 0) > 0 THEN ''WIP_NOT_DEDUCTED''
            WHEN ISNULL(cr.Qty, 0) = 0 THEN ''WIP_BYPASSED''
            ELSE ''OK''
        END AS WipCheckStatus
    FROM MES.vFVN_ProductionLotFgReconciliation AS r
    LEFT JOIN MES.vw_FVN_PartProductionReceiptDestination AS d
      ON d.SiteCode = r.SiteCode AND d.PartNo = r.ProductPartNo
    OUTER APPLY
    (
        SELECT SUM(t.Quantity) AS Qty
        FROM MES.FVN_InventoryTransaction AS t
        WHERE t.SiteCode = r.SiteCode AND t.PartNo = r.ProductPartNo
          AND t.MaterialLotId = r.MaterialLotId
          AND t.MovementType = ''PROD_RECEIPT''
          AND t.ToLocationNo = d.ReceiptLocationNo
    ) AS cr
    OUTER APPLY
    (
        SELECT SUM(t.Quantity) AS Qty
        FROM MES.FVN_InventoryTransaction AS t
        WHERE t.SiteCode = r.SiteCode AND t.PartNo = r.ProductPartNo
          AND t.MaterialLotId = r.MaterialLotId
          AND t.MovementType IN (''ISSUE'', ''MOVE'', ''SCRAP'', ''ADJUST_OUT'')
          AND t.FromLocationNo = d.ReceiptLocationNo
    ) AS db
    OUTER APPLY
    (
        SELECT SUM(b.OnHandQty) AS Qty
        FROM MES.FVN_InventoryBalance AS b
        WHERE b.SiteCode = r.SiteCode AND b.PartNo = r.ProductPartNo
          AND b.MaterialLotId = r.MaterialLotId
          AND b.LocationNo = d.ReceiptLocationNo
    ) AS bal;');

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '247')
        INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
        VALUES ('247', N'FG receipt: 30-WIP deduction check (read-only)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

-- Diagnostic only: phân bố trạng thái trừ WIP theo Site / Location nhận.
SELECT SiteCode, ReceiptLocationNo, WipCheckStatus, COUNT_BIG(*) AS LotCount,
       SUM(FgReceivedQty) AS FgReceivedQty, SUM(WipOnHandQty) AS WipOnHandQty
FROM MES.vw_FVN_FgReceiptWipDeductionCheck
GROUP BY SiteCode, ReceiptLocationNo, WipCheckStatus
ORDER BY SiteCode, ReceiptLocationNo, WipCheckStatus;

-- LOT bị cộng hai lần (còn ở 30-WIP sau khi đã nhập kho thành phẩm). Phải rỗng.
SELECT * FROM MES.vw_FVN_FgReceiptWipDeductionCheck
WHERE WipCheckStatus = 'WIP_NOT_DEDUCTED'
ORDER BY SiteCode, PartNo, ProductionLotId;
GO
