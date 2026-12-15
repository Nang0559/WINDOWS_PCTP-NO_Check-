/*
 Chẩn đoán CHỈ ĐỌC: hàng PART-origin (đã xuất / nhận từ 20-PART theo yêu cầu CORQ) có đi được vào các đường giao hàng không?
 Chạy trong FVN_PCTP sau migration 269/270. Không ghi dữ liệu. Đổi @SiteCode (và @LotNo nếu chỉ xem một LOT).

 Giao hàng có hai đường, mỗi đường nhìn tồn FG ở một nơi khác nhau:
   (1) "Cập nhật kho" (Usp_Qrcode_Update_Stock2405 / usp_FVN_Delivery_ConfirmStockPlan): đọc dbo.FVN_SlotLot của slot FG.
   (2) Quét session (usp_FVN_Delivery_ScanAndAllocate): đọc sổ cái FG khả dụng (MES.FVN_InventoryBalance, StockState AVAILABLE),
       tìm LOT bằng LotCodeHelper.GetSearchKey: LOT >= 20 ký tự → 20 ký tự đầu, 13..19 ký tự → CHỈ 13 ký tự đầu.
 LOT linh kiện (migration 221) = yyMMdd + SupplierId5 + ItemId5 = 16 ký tự → khóa quét chỉ còn 13 ký tự đầu.

 Kết quả 1: mỗi LOT PART-origin: số lượng ròng đã xuất, đã nhận, tồn FG theo sổ cái, tồn FG theo FVN_SlotLot, cờ lệch.
 Kết quả 2: LOT khác cùng Site + Part có CÙNG 13 ký tự đầu (quét bằng khóa 13 ký tự không phân biệt được).
 Kết quả 3: Part vừa có LOT PART-origin vừa có LOT thành phẩm (LotType='FG') trong khu FG: khóa FIFO của hai kiểu LOT
            (6 ký tự ngày + ký tự thứ 12 làm ca) so sánh với nhau không có nghĩa.
*/
SET NOCOUNT ON;
DECLARE @SiteCode nvarchar(30) = N'FVN1';   -- <== sửa
DECLARE @LotNo    nvarchar(120) = NULL;      -- NULL = mọi LOT

IF DB_NAME() <> N'FVN_PCTP' THROW 63100, N'Chạy trong FVN_PCTP.', 1;

IF OBJECT_ID(N'tempdb..#Lot') IS NOT NULL DROP TABLE #Lot;
SELECT il.SiteCode, il.PartNo, il.MaterialLotId, il.LotNo,
       SUM(il.Quantity - ISNULL(il.ReturnedQty, 0)) AS NetIssuedQty,
       SUM(ISNULL(il.ReceivedQty, 0))               AS ReceivedQty
INTO #Lot
FROM MES.FVN_CustomerOrderPartRequestIssueLine il
WHERE il.SiteCode = @SiteCode AND (@LotNo IS NULL OR il.LotNo = @LotNo)
GROUP BY il.SiteCode, il.PartNo, il.MaterialLotId, il.LotNo;

/* 1. Từng LOT PART-origin */
SELECT l.SiteCode, l.PartNo, l.LotNo, LEN(l.LotNo) AS LotLen,
       CASE WHEN LEN(l.LotNo) >= 20 THEN 'Full20' WHEN LEN(l.LotNo) >= 13 THEN 'Legacy13' ELSE 'Unknown' END AS KeyKind,
       CASE WHEN LEN(l.LotNo) >= 20 THEN LEFT(l.LotNo, 20) WHEN LEN(l.LotNo) >= 13 THEN LEFT(l.LotNo, 13) ELSE l.LotNo END AS ScanSearchKey,
       l.NetIssuedQty, l.ReceivedQty,
       ISNULL(led.FgLedgerAvailable, 0) AS FgLedgerAvailable,
       ISNULL(sl.FgSlotLotQty, 0)       AS FgSlotLotQty,
       CASE WHEN ISNULL(led.FgLedgerAvailable, 0) <> ISNULL(sl.FgSlotLotQty, 0) THEN 'LEDGER_<>_SLOTLOT' ELSE '' END AS ProjectionFlag,
       CASE WHEN l.ReceivedQty < l.NetIssuedQty THEN 'IN_TRANSIT_OR_NOT_RECEIVED' ELSE '' END AS ReceiveFlag,
       CASE WHEN LEN(l.LotNo) < 13 THEN 'LOT_TOO_SHORT_FOR_SCAN_KEY' ELSE '' END AS KeyFlag
FROM #Lot l
OUTER APPLY (
    SELECT SUM(b.OnHandQty - b.ReservedQty) AS FgLedgerAvailable
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCode = 'FG'
    WHERE b.SiteCode = l.SiteCode AND b.PartNo = l.PartNo AND b.MaterialLotId = l.MaterialLotId AND b.StockState = 'AVAILABLE'
) led
OUTER APPLY (
    SELECT SUM(s.Quantity) AS FgSlotLotQty
    FROM dbo.FVN_SlotLot s
    JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode = s.SiteCode AND a.SlotId = s.SlotId AND a.AreaCode = 'FG' AND a.IsActive = 1
    WHERE s.SiteCode = l.SiteCode AND s.ItemCode = l.PartNo AND s.LotNo = l.LotNo
) sl
ORDER BY l.PartNo, l.LotNo;

/* 2. Khóa quét 13 ký tự không phân biệt được */
SELECT l.PartNo, l.LotNo AS CorqLotNo, m.LotNo AS OtherLotNo, m.LotType, LEFT(l.LotNo, 13) AS SharedKey13
FROM #Lot l
JOIN MES.FVN_MaterialLot m ON m.SiteCode = l.SiteCode AND m.PartNo = l.PartNo
 AND m.MaterialLotId <> l.MaterialLotId AND LEFT(m.LotNo, 13) = LEFT(l.LotNo, 13)
WHERE LEN(l.LotNo) BETWEEN 13 AND 19
ORDER BY l.PartNo, l.LotNo, m.LotNo;

/* 3. Trộn LOT PART-origin với LOT thành phẩm trong khu FG của cùng Part */
SELECT DISTINCT l.PartNo,
       'PART-origin: ' + l.LotNo + ' (len ' + CONVERT(varchar(5), LEN(l.LotNo)) + ')' AS CorqLot,
       m.LotNo AS FgManufacturedLot, LEN(m.LotNo) AS FgLotLen
FROM #Lot l
JOIN MES.FVN_MaterialLot m ON m.SiteCode = l.SiteCode AND m.PartNo = l.PartNo AND m.LotType = 'FG'
JOIN MES.FVN_InventoryBalance b ON b.SiteCode = m.SiteCode AND b.PartNo = m.PartNo AND b.MaterialLotId = m.MaterialLotId
 AND b.StockState = 'AVAILABLE' AND b.OnHandQty > 0
JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCode = 'FG'
WHERE m.MaterialLotId <> l.MaterialLotId
ORDER BY l.PartNo;
