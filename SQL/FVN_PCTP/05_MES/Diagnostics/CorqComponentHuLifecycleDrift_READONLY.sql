/*
 Chẩn đoán CHỈ ĐỌC: xuất linh kiện sang kho FG theo đơn khách (CORQ) có để lệch trạng thái tem thùng linh kiện (HU) không?

 Bối cảnh: MES.usp_FVN_CustomerOrderPartRequest_Issue (migration 264/266/268) chuyển tồn PART -> FG theo
 MaterialLotId và KHÔNG tham chiếu MES.FVN_HandlingUnit*. Vì vậy HU của LOT đó có thể vẫn LifecycleState='IN_STOCK'
 trong khi tồn đã rời kho PART. Script này đo mức lệch để quyết định có cần thêm bước chuyển trạng thái HU hay không.

 Chạy trong FVN_PCTP. Không ghi dữ liệu. Đổi @SiteCode (và @PartNo / @LotNo nếu chỉ xem một mã).

 Kết quả 1: mỗi LOT đã xuất CORQ: số lượng ròng đã xuất (Quantity - ReturnedQty), tổng PackedQty các HU của LOT theo trạng thái.
 Kết quả 2: HU còn IN_STOCK/RESERVED trong khi toàn bộ LOT đã xuất ròng hết sang FG (nghi ngờ lệch chắc chắn).
 Kết quả 3: LOT xuất một phần: số lượng xuất không khớp được với tổ hợp HU nào (cần tách HU hoặc quy tắc mới).
 Đọc kết quả: 0 dòng ở Kết quả 2 và 3 = chưa có lệch, có thể golive mà không cần bước chuyển trạng thái;
              có dòng = cần quyết định nghiệp vụ trước golive (xem docs/component-po-golive-review.md).
*/
SET NOCOUNT ON;
DECLARE @SiteCode nvarchar(30)  = N'FVN1';   -- <== sửa
DECLARE @PartNo   nvarchar(100) = NULL;      -- NULL = mọi PartNo
DECLARE @LotNo    nvarchar(120) = NULL;      -- NULL = mọi LOT

IF DB_NAME() <> N'FVN_PCTP' THROW 63200, N'Chạy trong FVN_PCTP.', 1;

IF OBJECT_ID(N'tempdb..#CorqLot') IS NOT NULL DROP TABLE #CorqLot;
SELECT il.SiteCode, il.PartNo, il.MaterialLotId, il.LotNo,
       SUM(il.Quantity - ISNULL(il.ReturnedQty, 0)) AS NetIssuedQty
INTO #CorqLot
FROM MES.FVN_CustomerOrderPartRequestIssueLine il
WHERE il.SiteCode = @SiteCode
  AND (@PartNo IS NULL OR il.PartNo = @PartNo)
  AND (@LotNo  IS NULL OR il.LotNo  = @LotNo)
GROUP BY il.SiteCode, il.PartNo, il.MaterialLotId, il.LotNo
HAVING SUM(il.Quantity - ISNULL(il.ReturnedQty, 0)) > 0;

IF OBJECT_ID(N'tempdb..#HuByLot') IS NOT NULL DROP TABLE #HuByLot;
SELECT c.MaterialLotId, h.HandlingUnitId, h.QrPayload,
       ISNULL(l.LifecycleState, 'LEGACY_UNCLASSIFIED') AS LifecycleState,
       c.PackedQty
INTO #HuByLot
FROM MES.FVN_HandlingUnitContent c
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = c.HandlingUnitId AND h.SiteCode = @SiteCode
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId = h.HandlingUnitId
WHERE c.MaterialLotId IN (SELECT MaterialLotId FROM #CorqLot);

/* 1. Từng LOT đã xuất CORQ và HU của LOT đó theo trạng thái */
SELECT x.SiteCode, x.PartNo, x.LotNo, x.NetIssuedQty,
       SUM(CASE WHEN u.LifecycleState = 'IN_STOCK' THEN u.PackedQty ELSE 0 END)  AS HuQtyStillInStock,
       SUM(CASE WHEN u.LifecycleState = 'RESERVED' THEN u.PackedQty ELSE 0 END)  AS HuQtyReserved,
       SUM(CASE WHEN u.LifecycleState IN ('CONSUMED','SHIPPED','RETIRED','VOID') THEN u.PackedQty ELSE 0 END) AS HuQtyTerminal,
       COUNT(u.HandlingUnitId) AS HuCount
FROM #CorqLot x
LEFT JOIN #HuByLot u ON u.MaterialLotId = x.MaterialLotId
GROUP BY x.SiteCode, x.PartNo, x.LotNo, x.NetIssuedQty
ORDER BY x.PartNo, x.LotNo;

/* 2. HU còn IN_STOCK/RESERVED nhưng LOT đã xuất ròng >= tổng PackedQty của các HU đó: lệch chắc chắn */
SELECT x.PartNo, x.LotNo, x.NetIssuedQty, u.HandlingUnitId, u.QrPayload, u.LifecycleState, u.PackedQty,
       'HU_STILL_ACTIVE_AFTER_CORQ_ISSUE' AS Flag
FROM #CorqLot x
JOIN #HuByLot u ON u.MaterialLotId = x.MaterialLotId AND u.LifecycleState IN ('IN_STOCK','RESERVED')
WHERE x.NetIssuedQty >= (SELECT SUM(a.PackedQty) FROM #HuByLot a
                         WHERE a.MaterialLotId = x.MaterialLotId AND a.LifecycleState IN ('IN_STOCK','RESERVED'))
ORDER BY x.PartNo, x.LotNo, u.HandlingUnitId;

/* 3. LOT xuất một phần: lượng xuất không bằng tổng nguyên các HU đang hoạt động -> không thể "xuất nguyên thùng" */
SELECT x.PartNo, x.LotNo, x.NetIssuedQty,
       SUM(u.PackedQty) AS ActiveHuQty,
       'PARTIAL_ISSUE_CANNOT_MAP_TO_WHOLE_HU' AS Flag
FROM #CorqLot x
JOIN #HuByLot u ON u.MaterialLotId = x.MaterialLotId AND u.LifecycleState IN ('IN_STOCK','RESERVED')
GROUP BY x.PartNo, x.LotNo, x.NetIssuedQty
HAVING x.NetIssuedQty < SUM(u.PackedQty)
ORDER BY x.PartNo, x.LotNo;
