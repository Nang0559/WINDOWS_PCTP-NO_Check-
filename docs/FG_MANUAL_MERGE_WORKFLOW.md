# Ghép LOT thủ công thành phẩm: quy trình

Menu: Thành phẩm → Tách / Ghép LOT → Ghép LOT thủ công. Kết quả là một thùng HU mới nhiều LOT (QR mới) qua chứng từ MERGE; tem các thùng nguồn bị khóa (RETIRED).

| # | Nhóm | Bước | Ghi chú |
|---|---|---|---|
| 1 | Bật một lần (quản trị) | Kích hoạt Giai đoạn 1 (`usp_FVN_HandlingUnit_Phase1Activate`) | Đồng thời chuyển `LEGACY_HU_TRANSFORM_MODE` sang BLOCK: tách/ghép kiểu cũ (226/233/290/291/305) bị chặn |
| 2 | | Reader nhiều LOT đạt `MULTILOT_READY` | `usp_FVN_HandlingUnit_MultiLotReaderSet`, kèm Evidence |
| 3 | | Bật `MULTILOT_HU_MODE = ALLOW` | `usp_FVN_HandlingUnit_SetMultiLotMode`; mặc định BLOCK |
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

Chưa làm (xem `HU_UNIFIED_SPLIT_MERGE_PLAN.md`): WP2b nâng 6 thủ tục xuất / tiêu thụ / WIP / NG / thay thế / phiếu kho ghi sổ từng LOT; WP5 giao thùng thiếu; WP7 kích hoạt Giai đoạn 1 trên bản sao DB có dữ liệu thật.

## Thùng ghép nhiều LOT sau khi ghép (migration 311)
- Tra cứu thùng (`usp_FVN_FgHU_Get`) và dữ liệu tem (`usp_FVN_FgHU_LabelData`) trả MỘT dòng cho thùng nhiều LOT: SL là tổng, chuỗi `LOT-SL,...` theo FIFO, kèm `LotCount`, `LotChain`.
- Ghép LOT thủ công từ chối quét lại thùng đã là thùng nhiều LOT. Màn Tách LOT chỉ cho IN LẠI TEM thùng nhiều LOT; tách theo từng LOT dùng `HandlingUnitOperationService.DraftSplitByLot` nhưng chưa có màn hình.
- Chưa nâng cho thùng nhiều LOT (vẫn REVIEW trong `FVN_HandlingUnitMultiLotReader`): `usp_FVN_Delivery_Confirm`, `usp_FVN_ProductionOutput_ReceiptClaim`, `vw_FVN_ProductionOutputPackagePrint`, `vw_FVN_ProductionOutputReceiptStatus`, `vw_FVN_HandlingUnitLabel`, `usp_FVN_FgCombine_Pick`, `usp_FVN_FgCombine_Targets`. Phải xong trước khi giao thùng ghép (WP5).
