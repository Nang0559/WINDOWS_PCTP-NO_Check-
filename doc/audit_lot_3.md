# Audit Lô 3: SlotLot / Balance / Confirm giao hàng (FVN_PCTP)

**Tóm tắt**
1. **CRITICAL:** sau migration 334 (tồn theo `SlotId`), Confirm phiên vẫn ghi theo Location, chỉ trừ được bucket `SlotId=0`.
2. 415 cắt `SlotLot` theo cả Location: có thể cắt sai slot, cắt hàng NG, hoặc bỏ sót khi còn hàng pick chờ giao.
3. Luồng đọc QR cũ ghi nhầm bảng ở chế độ SP/DB; file 202 gửi kèm bị mất dấu nháy trong SQL động.
4. Double-confirm cùng một phiên đã được chặn (141: `UPDLOCK,HOLDLOCK` trên session, trả lại kết quả cũ).
5. Đây là đọc mã tĩnh trên 31 file, chưa chạy SQL/test. Parity NEXTTEMNO 54/54 không kiểm các điểm dưới đây.

## Phát hiện
Viết tắt: số trước dấu `:` là số migration; `Engine` = DocQRScanEngine.cs.

| Mã | File/Object | Mức độ | Vấn đề | Dòng/Bằng chứng | Fix ngắn |
|---|---|---|---|---|---|
| C-01 | 141 Confirm, 140 adapter/preflight, 334 | CRITICAL | Tồn ở slot thật (`SlotId>0`) không ISSUE được. Nhiều dòng slot cùng khoá thì UPDATE Reserved hoặc preflight có thể fail (58443, `RESERVATION_SHORT`) | 334:100-101 đổi PK, 334:143-144 bắt `SlotId=ISNULL(@FromSlotId,0)`; 334:177-194 chỉ vá adapter theo slot; 140:72-80 không truyền `@FromSlotId`; 141:87-93, 140:152-156 không xét SlotId | Phân bổ mang `SlotId`, truyền xuống adapter; preflight gom SUM theo khoá |
| H-01 | 415 `TrimAfterDelivery` | HIGH | Gộp mọi slot cùng Location, so với Balance không theo `SlotId`: cắt sai slot. Tồn `SlotId=0` hoặc hàng đã pick (chỉ trừ SlotLot) làm `Excess<=0`, không cắt | 415:21-37; SlotRepository:850-945; StockMovementService:59-83 | Cắt đúng số đã POSTED, đúng slot (patch P2) |
| H-02 | 415 | HIGH | Không lọc `PhieuStatus`: có thể xoá dòng NG cách ly. Cắt theo tuổi, không theo HU/QR đã quét, nên tem còn lại có thể là của thùng đã giao | 415:34-44 | Lọc `PhieuStatus=0`; cắt theo HU trước, FIFO sau |
| H-03 | Engine | HIGH | Một số nhánh dùng `_cfg.Delivery.DocQRTable` thay vì bảng của phiên. Ở SP/DB: ghi vào luồng MAIN, kiểm số lượng ở bảng khác | Engine:375-401, 422-427, 506 so với 33 | Thay bằng `DocQRTable` |
| H-04 | Engine (race) | HIGH | `GetMaxStt()+1` rồi Insert, ghép tem khách theo STT, không thấy transaction: hai trạm có thể trùng STT hoặc ghép nhầm FCC. FIFO chỉ giữ trong RAM từng máy | Engine:171-173, 192-194, 286-301; DocQRService:145-167 | Cấp STT và insert trong một lệnh có khoá; unique index. Cần xem repository (ngoài lô) |
| H-05 | 202 `Usp_Qrcode_Update_Stock2405` | HIGH (nếu còn được gọi) | `ISNULL(LOT, ) <>` sai cú pháp; SQL động nên vẫn deploy được, chạy thì trả SYSTEM ERROR | 202:276 | Patch P4; so với `OBJECT_DEFINITION` trên DB |
| H-06 | BulkStockSlotRepository | HIGH (cần xác nhận) | Đọc/ghi `SlotLot`, `Slot` không tiền tố, không `SiteCode`/`MaterialLotId`. Nếu không phải synonym/view phù hợp thì là ghi legacy; dòng thiếu `MaterialLotId` bị 415 bỏ qua | :90-92, :124, :281, :353-357 so với SlotRepository:267 | Dùng `dbo.FVN_*` + site, hoặc chứng minh không được wire |
| H-07 | Pick chờ giao / PostStep | HIGH (cần xác nhận) | Pick không Reserve trên ledger nên phiên MES vẫn phân bổ được hàng đã pick. PostStep đóng chờ giao theo LOT, không theo part/STT/số lượng | StockMovementService:52-57, 75-83; DeliveryHangChoGiaoPostStep:34-43 | Reserve khi pick; đóng theo dòng và số lượng thực xuất |
| M-01 | 413 view/trigger | MEDIUM | Nếu `SourcePayload` không dùng key `CUA/TRUYEN/PONO/POITEM`, guard lọt với đơn cũ có cửa/truyền. Giờ dạng `14:00` khớp mọi giờ (chặn nhầm). Guard legacy chỉ `AFTER INSERT` | 413:15-31, 64; producer payload ngoài lô | Kiểm key (ca 3); thêm `UPDATE OF STATUS`; parse `HH:mm` |
| M-02 | 147 fence | MEDIUM | Phiên OPEN chưa quét không chặn legacy. Fence LUUPHIEU phụ thuộc join được TmpLine. Insert tem FCC chưa có `MAHANGHVN` lọt fence DocQR | 147:64-77, 153-161, 199-203; Engine:193-194 | Fail-closed khi không join được; scope QR không chỉ theo `MAHANGHVN` |
| M-03 | 412 | MEDIUM | Chiều claim chỉ kiểm `RESERVED`; luồng giao không tạo claim thì không được guard | 412:18 so với 412:29 | Kiểm mọi status `<>'RELEASED'`; bắt buộc claim |
| M-04 | 019 SaveLots, 270 MoveProjection | MEDIUM | Xoá rồi ghi lại slot, TVP không có `PhieuStatus`/`ParentSoPhieu`: hàng NG có thể thành hàng thường | 019:148-161; 270:102-112 | Thêm hai cột vào TVP, hoặc chỉ update dòng liên quan |
| M-05 | 202 kiểm tổng lần 2 | MEDIUM | Không lọc Area FG như lần 1: nhiều dòng cùng LOT có thể vượt tồn FG | 202:653-659 so với 579-583 | Thêm join `vw_FVN_LocationArea` FG |
| M-06 | SlotRepository.MoveLot | MEDIUM (cần xem caller) | Đổi `SlotId` của SlotLot mà không post MOVE trên ledger theo slot | :816-829 | Post MOVE cùng transaction |
| M-07 | Test | MEDIUM | Chỉ so chuỗi nguồn. Wiring test kiểm luồng `ConfirmStock` cũ, không kiểm Confirm phiên; guard test chỉ đọc 147; không có test cho 334/412/413/415, bảng QR theo phiên hay cú pháp SQL động | WiringContract:14-33; StockLedger:47-65; LegacyWriteGuard:44-57 | Thêm test tích hợp trên bản sao cho 3 ca dưới |
| L-01 | SlotRepository | LOW | `DeleteSlotLot` và UPDATE lấy một phần dùng `@site` mà không truyền (lỗi nếu lớp base không tự bind) | :423-427, :913-916 | Thêm `SiteParam()` |
| L-02 | A0_SlotLot_Diagnose_Repair | LOW | Bảng không tiền tố, không site, đối chiếu `STOCKTP`: không dùng để xác nhận lô này | :16-21, :52-58 | Viết lại theo `FVN_*` và MES Balance |

## Patch tối thiểu (chưa chạy thử)
Chạy ca 1 trước để xác nhận định nghĩa đang sống trên DB.

**P1 (C-01).** Thêm `@FromSlotId int=NULL` vào `usp_FVN_PCTP_PostStockMovementByLocation` và truyền xuống `usp_PostInventoryMovement`. Allocation cần thêm cột `SlotId`, do proc scan/FIFO ghi (ngoài lô). Confirm và preflight lọc đúng `SlotId`. Chỉ sửa adapter là chưa đủ.

**P2 (H-01, H-02), chỉ áp sau P1.** Thay CTE `k`, `s` trong 415; giữ nguyên phần DELETE/UPDATE:
```sql
;WITH k AS (
  SELECT a.SiteCode,a.PartNo,a.MaterialLotId,t.FromSlotId AS SlotId,SUM(a.AllocatedQty) AS Excess
  FROM MES.FVN_DeliveryAllocation a
  JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=a.InventoryTransactionId
  WHERE a.DeliverySessionId=@DeliverySessionId AND a.AllocationStatus='POSTED'
  GROUP BY a.SiteCode,a.PartNo,a.MaterialLotId,t.FromSlotId
), s AS (
  SELECT sl.SlotLotId,CONVERT(decimal(19,6),sl.Quantity) AS Qty,
         SUM(CONVERT(decimal(19,6),sl.Quantity)) OVER(
           PARTITION BY k.SiteCode,k.PartNo,k.MaterialLotId,k.SlotId
           ORDER BY sl.ImportDate,sl.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
         k.Excess
  FROM k
  JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK)
    ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId AND sl.ItemCode=k.PartNo
   AND sl.MaterialLotId=k.MaterialLotId AND sl.PhieuStatus=0
)
INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM s WHERE Cum-Qty<Excess;
```
Bổ sung `THROW` khi SlotLot của slot ít hơn số đã POSTED. P2 chưa giải quyết việc chọn đúng HU/QR.

**P3 (H-03).** Trong `DocQRScanEngine`, đổi mọi `_cfg.Delivery.DocQRTable` ở các dòng nêu trên thành `DocQRTable`.

**P4 (H-05).** Dòng 202:276: `WHERE ISNULL(LOT, '''') <> ''''`

## 3 ca UAT / SQL check trên bản sao FVN_PCTP

**Ca 1: Confirm tồn nằm ở slot thật (C-01)**
```sql
SELECT CHARINDEX(N'@FromSlotId',OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation'))) AS AdapterCoSlot;

SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,OnHandQty,ReservedQty
FROM MES.FVN_InventoryBalance
WHERE OnHandQty<>0 AND SlotId>0
ORDER BY SiteCode,PartNo,MaterialLotId,LocationNo,SlotId;
```
Lập phiên trên một LOT chỉ có tồn `SlotId>0`, quét, Confirm từ hai máy gần như cùng lúc.
Đạt: cả hai nhận CONFIRMED, mỗi allocation đúng 1 transaction ISSUE, Balance của đúng slot giảm một lần. `AdapterCoSlot=0` hoặc lỗi 58443/58442 nghĩa là C-01 xảy ra.

**Ca 2: Đối soát SlotLot với Balance theo slot (H-01, H-02)**
Chuẩn bị 2 slot cùng Location và cùng LOT (LOT cũ hơn ở slot không được xuất), 1 dòng NG, 1 pick chờ giao. Chạy trước và sau Confirm:
```sql
WITH s AS (
  SELECT SiteCode,SlotId,MaterialLotId,SUM(Quantity) AS SlotQty,
         SUM(CASE WHEN PhieuStatus=3 THEN Quantity ELSE 0 END) AS NgQty
  FROM dbo.FVN_SlotLot GROUP BY SiteCode,SlotId,MaterialLotId
), b AS (
  SELECT SiteCode,SlotId,MaterialLotId,SUM(OnHandQty) AS OnHand
  FROM MES.FVN_InventoryBalance WHERE SlotId>0 GROUP BY SiteCode,SlotId,MaterialLotId
)
SELECT COALESCE(s.SiteCode,b.SiteCode) AS SiteCode,COALESCE(s.SlotId,b.SlotId) AS SlotId,
       COALESCE(s.MaterialLotId,b.MaterialLotId) AS MaterialLotId,
       s.SlotQty,b.OnHand,s.NgQty,ISNULL(s.SlotQty,0)-ISNULL(b.OnHand,0) AS Lech
FROM s FULL JOIN b ON b.SiteCode=s.SiteCode AND b.SlotId=s.SlotId AND b.MaterialLotId=s.MaterialLotId
ORDER BY SiteCode,SlotId,MaterialLotId;
```
Đạt: `Lech` và `NgQty` của mọi dòng không đổi sau Confirm; chỉ slot được xuất giảm cả `SlotQty` và `OnHand`.

**Ca 3: Guard legacy sau Confirm (M-01, M-02)**
```sql
SELECT DISTINCT j.[key]
FROM MES.FVN_DeliverySessionLine l
CROSS APPLY OPENJSON(CASE WHEN ISJSON(l.SourcePayload)=1 THEN l.SourcePayload ELSE N'{}' END) j;

SELECT v.DeliverySessionId,v.DeliverySessionLineId,v.SessionStatus,v.ShippedQty,v.DeliveryRowId
FROM MES.vw_FVN_DeliveryLineLegacyShipped v
WHERE v.SessionStatus IN('CONFIRMED','CLOSED') AND v.ShippedQty>0;
```
Confirm một phiên có Cửa/Truyền khác rỗng, rồi ConfirmStock cùng đơn bằng màn cũ.
Đạt: bị chặn 68434, Balance và SlotLot không đổi. Câu thứ hai phải không trả dòng nào (có dòng nghĩa là đã giao đôi).

## Ngoài phạm vi (chưa kiểm được)
Proc scan/cancel phiên (139/161), trigger HU lifecycle, `SqlRepositoryBase`, repository DocQR, `PhieuService`, `PhieuKhoRepository`, composition root.
