# Thống nhất tách / ghép tem: thành phẩm và linh kiện dùng chung một chứng từ HU

## Quyết định đã chốt
1. **Ghép khác LOT**: dùng **HU nhiều LOT** (một HU có nhiều dòng nội dung, mỗi dòng một LOT).
2. **Giao một phần thùng**: **bắt buộc tách thành HU mới** rồi giao nguyên HU. Không giao một phần.
3. **Kích hoạt Giai đoạn 1** (`FVN_HandlingUnitPhase1Control`) trước khi chuyển thành phẩm sang chứng từ chung.
4. Áp dụng cho **cả thành phẩm và linh kiện**, gồm tách và ghép thủ công.

Nguyên tắc: tem đã dùng bị khóa, không dùng lại; tách = HU mới, QR mới; ghép = tem nguồn `RETIRED`, chỉ dùng HU mới;
một nghiệp vụ chung, khác nhau chỉ ở nội dung tem.

## Hiện trạng đã đối chiếu với code (commit 8d1f42e9)
| Nhận định | Kiểm tra |
|---|---|
| Linh kiện đã đi qua chứng từ HU chung | `HandlingUnitOperationService` chỉ được dùng bởi `FormXuatLinhKienSanXuat`, `FormTachTemLinhKien`, `ComponentTemLabelPrinter`. |
| Thành phẩm vẫn dùng đường riêng | `FgCartonService`, `FgManualCombineService`, `FormGhepLotThuCong`, `FormTachLotGiaoHang`, `PhieuPresenter` (43 tham chiếu / 8 file, xem baseline). Không form thành phẩm nào gọi `HandlingUnitOperationService`. |
| DB sẽ chặn đường cũ khi bật BLOCK | Migration 298: `THROW 59820` cho tách/ghép HU cũ, ghép LOT linh kiện và thành phẩm kiểu giữ chỗ. |
| Giao một phần bị chặn | Migration 300: `THROW 60071` "giao hàng phải xuất toàn bộ HU; cần tách HU/QR trước". |
| Phase 1 còn ràng buộc một LOT / HU | Migration 297 và 300 giữ `UQ_FVN_HandlingUnitContent_OneLot`; ghi rõ multi-LOT hoãn "cho tới khi mọi reader cũ được nâng cấp". |
| Lược đồ đã chừa chỗ cho nhiều LOT | `FVN_HandlingUnitOperationLine` có `MaterialLotId` trên từng dòng, `UNIQUE(OperationId, LineRole, HandlingUnitId, MaterialLotId)`; `vw_FVN_HandlingUnitCurrent` có `LotCount`. |

## Việc trong bản vá này (không đổi hành vi nghiệp vụ)
- **Migration 306**: `vw_FVN_HandlingUnitReplacementLink` + `usp_FVN_HandlingUnit_ReplacementLookup @QrPayload, @SiteCode`.
  Quét tem đã `RETIRED` thì tra ra tem mới đang hiệu lực (đi tối đa 10 bước chuỗi tách/ghép). Chỉ đọc.
  Chỉ theo dõi chứng từ trong `FVN_HandlingUnitOperation`; chứng từ FG cũ (226, 233, 290, 304, 305) giữ QR gốc nên không có "tem thay thế".
- **`Diagnostics/MultiLotHuReaderAudit.sql`** (chỉ đọc): liệt kê ràng buộc một LOT, cờ `LEGACY_HU_TRANSFORM_MODE`, trạng thái điều khiển Phase 1,
  HU đã có nhiều dòng nội dung, và mọi module SQL đọc `FVN_HandlingUnitContent` / `vw_FVN_HandlingUnitCurrent`.
- **Guard `check-hu-legacy-transform-calls.ps1`** + baseline + workflow: không cho thêm tham chiếu mới tới đường tách/ghép FG cũ.

## Chưa làm (cần từng patch riêng, có thử trên bản sao DB)
| # | Việc | Điều kiện / rủi ro |
|---|---|---|
| WP1 | **Đã làm ở bản vá này (WP1a):** migration 307 chặn HU nhiều LOT ở 6 thủ tục gán vô hướng và sửa phép cộng WIP nhân dòng; danh mục đầy đủ ở `docs/HU_MULTILOT_READER_CATALOGUE.md`. **Còn lại:** nhóm B (hiển thị / tem) và nhóm C (lõi Phase 1) thuộc WP2. | Chạy `Diagnostics/307_POSTCHECK_READONLY.sql` sau khi áp 307; chạy `HandlingUnitContent_ReaderWriterInventory_READONLY.sql` trên DB thật để so với danh mục. |
| WP2 | Migration gỡ `UQ_FVN_HandlingUnitContent_OneLot`, thay bằng `UNIQUE(HandlingUnitId, MaterialLotId)`; sửa kiểm tra ở 299/300 để MERGE cân bằng **theo từng LOT** với HU đích nhiều LOT | Quyết định kỹ thuật cần duyệt: xuất / tiêu thụ nguyên HU nhiều LOT phải ghi sổ **từng LOT** (FIFO, từng dòng nội dung). |
| WP3 | Thành phẩm: chuyển `FgCartonService` (tách) sang SPLIT nguyên thùng của `HandlingUnitOperationService` | Tem gốc `RETIRED`, mọi phần là HU mới. In tem xong mới ghi sổ. |
| WP4 | Thành phẩm: `FormGhepLotThuCong` và kế hoạch ghép 304/305 đổi thành **DRAFT** chứng từ MERGE (giữ logic chọn thùng của `usp_FVN_FgCombine_Targets/_Pick`) | Ghép khác LOT phụ thuộc WP2. |
| WP5 | Giao hàng: thùng thiếu → màn hình tách HU mới rồi giao nguyên (thay `FormTachLotGiaoHang`) | Hết đường giao một phần sau khi bật chế độ chặt. |
| WP6 | Hiển thị "tem này đã thay bằng …" khi quét tem `RETIRED` (gọi `usp_FVN_HandlingUnit_ReplacementLookup`) | Cần thêm vào chỗ xử lý lỗi quét ở C#. |
| WP7 | Bật `FVN_HandlingUnitPhase1Control` sau khi WP1–WP6 đạt; chuyển `LEGACY_HU_TRANSFORM_MODE` WARN → BLOCK | Chạy thử toàn bộ trên bản sao DB có dữ liệu thật. |
| WP8 | Khi baseline = rỗng, nâng guard thành "0 tham chiếu"; xóa đường FG cũ | |

Thứ tự đề xuất: 306 + audit (patch này) → WP1 → WP6 → WP2 → WP3 → WP4 → WP5 → WP7 → WP8.
Mỗi WP phải có test SQL tích hợp: tách/ghép hai lần cùng idempotency key, quét lại tem cũ, hai người thao tác cùng lúc, giao khi HU đang bị giữ.

## Cập nhật WP2 (migration 308 + `HandlingUnitOperationService`)
- Đã làm: lõi HU nhiều LOT **sau cờ** `MULTILOT_HU_MODE` (mặc định BLOCK) và `DraftMerge` khác LOT / `DraftSplitByLot` ở C#. Post và trigger chứng từ (297) đã cân bằng theo từng LOT nên không sửa.
- Chưa bật được ALLOW: `usp_FVN_HandlingUnit_SetMultiLotMode('ALLOW')` bị khóa cho tới khi Phase 1 ACTIVE **và** mọi reader trong `FVN_HandlingUnitMultiLotReader` là `MULTILOT_READY` / `NOT_USED` (kèm Evidence).
- **WP2b (việc kế tiếp, cần định nghĩa thật trên DB):** nâng cấp 6 thủ tục nhóm A (xuất, tiêu thụ, WIP, NG return, thay thế, phiếu kho) ghi sổ **từng LOT theo FIFO**; rà nhóm B (tem / package / receipt) và nhóm C còn `REVIEW`. Mỗi reader xong: `usp_FVN_HandlingUnit_MultiLotReaderSet` với Evidence là kết quả test trên bản sao DB.

## Cập nhật WP5 (migration 312 + `FgDeliveryHuMergeService`)
- IN tem ghép ở phiếu giao: khi Giai đoạn 1 ACTIVE đi qua chứng từ HU chung (`PhieuPresenter.InGhepLotThroughHuOperations`); chưa ACTIVE vẫn dùng đường cũ. Tách thật từng thùng chỉ lấy một phần (2 HU mới), rồi ghép các thùng nguyên thành một HU nhiều LOT mới. Mọi điều kiện (thiếu thùng, dòng đã quét, MULTILOT_HU_MODE=BLOCK) được kiểm TRƯỚC khi tách bất kỳ thùng nào.
- Giao HU nhiều LOT: quét FVN-HU của thùng ghép giữ chỗ từng LOT (`usp_FVN_Delivery_ScanMultiLotHandlingUnit`); trigger giao so SL với tổng nội dung HU.
- Chưa làm / cần thử trên bản sao DB: cổng FIFO (240) chưa áp cho HU nhiều LOT; `DeliveryLabelPairComparer` (ghép cặp tem FCC - tem khách) chưa thử với HU nhiều LOT; dòng đã ghép biến mất khỏi lưới KIỂM TRA GHÉP LOT cho tới khi quét; chưa đánh dấu `MULTILOT_READY` cho các reader giao (cần Evidence); `FormTachLotGiaoHang` (WP3) vẫn là màn tách tay.
- Lưu ý baseline: `FormGhepLotThuCong.cs` hiện 14 tham chiếu, baseline ghi 13 (lệch từ commit 70fe2486, không do WP5) nên guard `check-hu-legacy-transform-calls.ps1` sẽ báo tăng.

