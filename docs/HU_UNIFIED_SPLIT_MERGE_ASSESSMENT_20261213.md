# Đánh giá hiện trạng tách / ghép tem (commit 0ff5c258) và trạng thái WP3-WP5

Bản đánh giá này chỉ ghi những gì đối chiếu được trong code và migration; chưa chạy trên SQL Server, chưa build bằng .NET.

## 1. Hiện trạng đã kiểm chứng

| Hạng mục | Linh kiện | Thành phẩm |
|---|---|---|
| Tách | `FormTachTemLinhKien` → `HandlingUnitOperationService.DraftSplit` → in tem chờ → `Post`. Mọi phần là HU mới, tem gốc RETIRED. | `FormTachLotGiaoHang` gọi `FgCartonService.SplitCarton` → `usp_FVN_FgHU_SplitMulti`: **phần 1 giữ QR gốc**. Trái nguyên tắc "không dùng lại QR gốc". **WP3 đổi đường này (patch kèm).** |
| Ghép | Chứng từ MERGE chung (cùng LOT; khác LOT sau cờ `MULTILOT_HU_MODE`). | `FormGhepLotThuCong` + migration 290/291/304/305: chứng từ **giữ chỗ**, tem nguồn không RETIRED, không có HU đầu ra chứa các LOT. Chưa chuyển (WP4). |
| Giao một phần thùng | Không áp dụng. | `FormTachLotGiaoHang` + `usp_FVN_Delivery_RecordFgLotCombine` (tách khi in tem ghép ở phiếu giao). Migration 300 chặn giao một phần bằng THROW 60071. Chưa chuyển (WP5). |
| Tồn thành phẩm theo HU | | `vw_FVN_FgCartonBalance` đã đọc thẳng `FVN_HandlingUnit` + `FVN_HandlingUnitContent` (không dính `FVN_ProductionOutputCarton`), nên HU đầu ra của chứng từ chung có dữ liệu tem và tồn. |
| Vòng đời nhập kho thành phẩm | | Trigger `tr_FVN_ProductionOutputReceipt_HULifecycle` (migration 300) chuyển HU sang `IN_STOCK` khi phiếu nhập POSTED. HU thành phẩm chỉ tách được bằng chứng từ chung khi `IN_STOCK`. |

## 2. Hai điều cần biết trước khi bật Phase 1

1. **Bật Phase 1 tự đặt `LEGACY_HU_TRANSFORM_MODE = BLOCK`** (`usp_FVN_HandlingUnit_Phase1Activate`, migration 300). Từ lúc đó đường tách / ghép thành phẩm cũ (THROW 59820) bị chặn. Vì vậy thứ tự an toàn là: triển khai WP3, WP4, WP5 trước rồi bật Phase 1 trong cùng đợt cutover. Bật trước thì tách, ghép và tách khi giao của thành phẩm ngừng chạy cho tới khi các WP này lên.
2. **Phiếu nhập thành phẩm cho nhận một phần, nhưng Phase 1 cấm.** `ProductionOutputReceivingService` nhận số lượng bất kỳ; trigger của migration 300 ném 60055 khi số lượng nhận khác số lượng HU ("phải tách HU/QR riêng trước khi nhập một phần"). Màn nhận kho cần buộc nhận nguyên thùng hoặc tách thùng trước.

## 3. WP3 (patch kèm): tách thùng thành phẩm qua chứng từ chung

`FormTachLotGiaoHang`, nhánh thùng `FVN-HU:`: lập chứng từ SPLIT DRAFT (`DraftSplit`) → in các tem MỚI đang chờ (mẫu `GHEPLOT` / `GHEPLOT_YMVN`, kiểm REQUESTED + mẫu + phiên bản + QR) → xác nhận in xong → `Post` (thùng gốc RETIRED). Không in được thì `Cancel`, thùng gốc giữ nguyên và đổi khóa chống gửi lặp. Ghi sổ lỗi sau khi tem đã in thì lần bấm sau chỉ ghi sổ lại (không in lại, không lập chứng từ mới). Đã tách xong thì bấm IN TEM chỉ in lại (REPRINT, có lý do). Nhánh tem gốc kiểu cũ (`LOT+SL:MÃ:NGÀY:SL`, không phải HU) giữ nguyên vì không có HU.

Chưa kiểm chứng: `DraftSplit` lập lại với cùng khóa sau lỗi giữa chừng (đã được xử lý bằng cách hủy và đổi khóa, chưa thử); tem `GHEPLOT` hiển thị đúng với HU đầu ra chưa ghi sổ; thùng thành phẩm cũ chưa `IN_STOCK` sẽ bị từ chối với thông báo trạng thái.

## 4. Chưa làm, kèm điều kiện

| WP | Việc | Phụ thuộc |
|---|---|---|
| WP4 | `FormGhepLotThuCong` và kế hoạch 304/305 đổi thành DRAFT chứng từ MERGE; tem nguồn RETIRED. Ghép cùng LOT làm được ngay sau WP3. Ghép khác LOT cần `MULTILOT_HU_MODE = ALLOW`. | `SetMultiLotMode('ALLOW')` đang khóa tới khi Phase 1 ACTIVE và mọi reader trong `FVN_HandlingUnitMultiLotReader` là `MULTILOT_READY` / `NOT_USED` (WP2b). |
| WP5 | Đã bổ sung code: HU nhiều LOT scan qua QR `FVN-HU:` + Pairing=PO_PART; tách HU theo từng LOT thành một HU giao riêng cho mỗi LOT và HU phần dư nếu có; FIFO cursor migration 314; vị trí đọc đủ các LocationNo. | Còn áp migration 314 và chạy build/QC + SQL integration trên bản sao DB; chưa được coi là runtime PASS. |
| WP7 | `usp_FVN_HandlingUnit_Phase1Activate` rồi `MULTILOT_HU_MODE = ALLOW_FG` cho thành phẩm (`ALLOW` đầy đủ chỉ sau WP2b); thứ tự và 14 hạng mục: `docs/HU_FG_14_ITEM_READINESS.md`. | Chạy `Diagnostics/HandlingUnitPhase1ActivationReadiness.sql` trên bản sao DB có dữ liệu thật; WP3-WP5 đã triển khai. |
