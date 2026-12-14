# Ghép LOT thủ công thành phẩm: quy trình

Menu: Thành phẩm → Tách / Ghép LOT → Ghép LOT thủ công. Kết quả là một thùng HU mới nhiều LOT (QR mới) qua chứng từ MERGE; tem các thùng nguồn bị khóa (RETIRED).

| # | Nhóm | Bước | Ghi chú |
|---|---|---|---|
| 1 | Chuẩn bị cutover | Hoàn tất WP5/WP6/WP7 trên bản sao DB và xử lý dữ liệu legacy | Không chuyển `LEGACY_HU_TRANSFORM_MODE` sang BLOCK trước khi đường giao hàng kiểu cũ được thay thế và kiểm thử đạt |
| 2 | | Reader nhiều LOT đạt `MULTILOT_READY` | `usp_FVN_HandlingUnit_MultiLotReaderSet`, kèm Evidence |
| 3 | | Kích hoạt Giai đoạn 1, sau đó bật `MULTILOT_HU_MODE = ALLOW_FG` | Chỉ sau khi precheck dữ liệu thật đạt, WP5/WP6 đạt và toàn bộ reader phạm vi FG có Evidence; mặc định vẫn BLOCK |
| 4 | Chuẩn bị thùng | Hàng có thùng HU | Hàng cũ chưa có HU: kho tạo thùng trước |
| 5 | | Mỗi LOT một thùng | Không ghép các thùng cùng LOT |
| 6 | | Tách nếu lấy một phần | Màn Tách LOT, tem mới; ghép chỉ dùng thùng nguyên |
| 7 | Ghép trên màn hình | Quét QR thùng `FVN-HU:` | Từ 2 thùng, cùng mã hàng, khác LOT |
| 8 | | Chọn SL ghép | Theo quy cách (MinCloseQty) hoặc bỏ tick và nhập số nhỏ hơn |
| 9 | | Xem cảnh báo | Lệch số đếm, FIFO (chỉ cảnh báo) |
| 10 | | GHÉP & IN TEM | Xác nhận; kiểm cờ trước khi lập chứng từ |
| 11 | | In tem thùng mới | QR mới; chỉ ghi sổ sau khi xác nhận in đạt |
| 12 | | Ghi sổ | Tem thùng nguồn RETIRED; chỉ dùng tem mới |
| 13 | Phiếu kiểu cũ | Nút PHIẾU KIỂU CŨ CÒN MỞ | Chỉ hiện khi còn phiếu 305 chưa xử lý |
| 14 | | HỦY PHIẾU / IN LẠI TEM | Dọn phiếu cũ; in lại vẫn dùng QR kiểu cũ |

Lỗi giữa chừng: chưa in xong thì hủy chứng từ, thùng nguồn giữ nguyên; in xong nhưng ghi sổ lỗi thì bấm GHÉP & IN TEM lần nữa chỉ ghi sổ tiếp; LÀM MỚI hủy chứng từ chưa ghi sổ.

## Phạm vi mở nhiều LOT - migration 313

- Có ba chế độ: `BLOCK` (mặc định), `ALLOW_FG` và `ALLOW`.
- `ALLOW_FG` chỉ xét các reader có `ReaderScope='FG'`; mọi reader nhóm linh kiện / kho được phân `NON_FG` vẫn giữ trạng thái và cơ chế fail-closed riêng.
- Trigger `tr_FVN_HUContent_Guard` cho phép nhiều dòng nội dung trong `ALLOW_FG` khi và chỉ khi mọi LOT trong HU có `LotType='FG'`. Một HU vẫn chỉ được có một PartNo.
- SQL `AddLine` chặn LOT không phải FG đối với chứng từ MERGE; `AddOutputLot` chặn LOT không phải FG trong `ALLOW_FG`. Đây là chốt DB, không phụ thuộc C#.
- `ALLOW` vẫn yêu cầu mọi reader trong registry là `MULTILOT_READY` hoặc `NOT_USED`. Không dùng `ALLOW` để bỏ qua WP2b.
- Migration 313 không tự bật cờ, không kích hoạt Phase 1, không đổi trạng thái reader sang READY và không sửa dữ liệu HU.

## Thứ tự cutover và quay lui

1. Hoàn thiện WP5 trước khi chuyển `LEGACY_HU_TRANSFORM_MODE` sang BLOCK. Migration 312 hiện chưa áp dụng cổng FIFO cấu hình 240 cho HU nhiều LOT; đây vẫn là blocker.
2. Kiểm thử tích hợp WP6: retry cùng idempotency key, quét lại QR cũ, hai người thao tác đồng thời, giao khi HU đang bị claim/hold, rollback khi thiếu tồn ở một LOT.
3. Chạy WP7 trên bản sao DB thật: phân loại `LEGACY_UNCLASSIFIED`, lifecycle thiếu, chứng từ DRAFT, yêu cầu in dở và phiếu cũ OPEN. Chỉ kích hoạt Phase 1 sau khi precheck đạt.
4. Đánh dấu reader FG READY/NOT_USED chỉ khi có Evidence cụ thể; sau đó mới gọi `usp_FVN_HandlingUnit_SetMultiLotMode 'ALLOW_FG'`.
5. Nếu cần dừng tạo HU nhiều LOT mới, gọi lại `BLOCK`. HU nhiều LOT đã ghi sổ vẫn tồn tại và phải được giao/đối soát theo quy trình; không xóa HU hoặc tự chuyển về một LOT.
6. Rollback migration 313 chỉ dành cho trường hợp chưa có HU nhiều LOT và cờ đã về BLOCK. Script `Migrations/Rollback/313_ROLLBACK.sql` từ chối nếu cờ đang mở hoặc còn HU nhiều LOT.

Chưa hoàn tất: WP2b nâng 5 thủ tục còn lại ngoài Component Issue; WP5 FIFO + split theo LOT khi giao một phần + kiểm tra slot đầu ra; WP6 kiểm thử tích hợp SQL; WP7 phân loại và dọn dữ liệu thật. Migration 313 chỉ xây cổng `ALLOW_FG`, không đồng nghĩa đã đủ điều kiện bật.

## Thùng ghép nhiều LOT sau khi ghép (migration 311)
- Tra cứu thùng (`usp_FVN_FgHU_Get`) và dữ liệu tem (`usp_FVN_FgHU_LabelData`) trả MỘT dòng cho thùng nhiều LOT: SL là tổng, chuỗi `LOT-SL,...` theo FIFO, kèm `LotCount`, `LotChain`.
- Ghép LOT thủ công từ chối quét lại thùng đã là thùng nhiều LOT. Màn Tách LOT chỉ cho IN LẠI TEM thùng nhiều LOT; tách theo từng LOT dùng `HandlingUnitOperationService.DraftSplitByLot` nhưng chưa có màn hình.
- Chưa nâng cho thùng nhiều LOT (vẫn REVIEW trong `FVN_HandlingUnitMultiLotReader`): `usp_FVN_Delivery_Confirm`, `usp_FVN_ProductionOutput_ReceiptClaim`, `vw_FVN_ProductionOutputPackagePrint`, `vw_FVN_ProductionOutputReceiptStatus`, `vw_FVN_HandlingUnitLabel`, `usp_FVN_FgCombine_Pick`, `usp_FVN_FgCombine_Targets`. Phải xong trước khi giao thùng ghép (WP5).
