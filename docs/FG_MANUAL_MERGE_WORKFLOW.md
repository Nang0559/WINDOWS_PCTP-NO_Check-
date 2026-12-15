# Ghép LOT thủ công thành phẩm: quy trình

Menu: Thành phẩm → Tách / Ghép LOT → Ghép LOT thủ công. Kết quả là một thùng HU mới nhiều LOT (QR mới) qua chứng từ MERGE; tem các thùng nguồn bị khóa (RETIRED).

| # | Nhóm | Bước | Ghi chú |
|---|---|---|---|
| 1 | Chuẩn bị cutover | Hoàn tất WP5/WP6/WP7 trên bản sao DB và xử lý dữ liệu legacy | Không chuyển `LEGACY_HU_TRANSFORM_MODE` sang BLOCK trước khi đường giao hàng kiểu cũ được thay thế và kiểm thử đạt |
| 2 | | Kích hoạt Giai đoạn 1 (migration 300) | Chỉ khi dữ liệu HU cũ sạch (`Diagnostics/HuFg14ItemReadiness_READONLY.sql` mục 1 không còn BLOCKER) |
| 3 | | Reader FG đạt `MULTILOT_READY` / `NOT_USED` (kèm Evidence), sau đó bật `MULTILOT_HU_MODE = ALLOW_FG` | `usp_FVN_HandlingUnit_MultiLotReaderSet`; cổng 313 đòi Phase 1 ACTIVE và không còn reader FG GUARDED/REVIEW; mặc định vẫn BLOCK. Thứ tự và 14 hạng mục: `docs/HU_FG_14_ITEM_READINESS.md` |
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

1. Hoàn thiện WP5 trước khi chuyển `LEGACY_HU_TRANSFORM_MODE` sang BLOCK. Cổng FIFO cấu hình 240 cho HU nhiều LOT nằm ở migration 317 (cùng mã lỗi 61710); 317 chưa chạy thử trên SQL Server.
2. Kiểm thử tích hợp WP6: retry cùng idempotency key, quét lại QR cũ, hai người thao tác đồng thời, giao khi HU đang bị claim/hold, rollback khi thiếu tồn ở một LOT.
3. Chạy WP7 trên bản sao DB thật: phân loại `LEGACY_UNCLASSIFIED`, lifecycle thiếu, chứng từ DRAFT, yêu cầu in dở và phiếu cũ OPEN. Chỉ kích hoạt Phase 1 sau khi precheck đạt.
4. Đánh dấu reader FG READY/NOT_USED chỉ khi có Evidence cụ thể; sau đó mới gọi `usp_FVN_HandlingUnit_SetMultiLotMode 'ALLOW_FG'`.
5. Nếu cần dừng tạo HU nhiều LOT mới, gọi lại `BLOCK`. HU nhiều LOT đã ghi sổ vẫn tồn tại và phải được giao/đối soát theo quy trình; không xóa HU hoặc tự chuyển về một LOT.
6. Rollback migration 313 chỉ dành cho trường hợp chưa có HU nhiều LOT và cờ đã về BLOCK. Script `Migrations/Rollback/313_ROLLBACK.sql` từ chối nếu cờ đang mở hoặc còn HU nhiều LOT.

Chưa hoàn tất: WP2b nâng các thủ tục NON_FG còn REVIEW (không chặn `ALLOW_FG`, chỉ chặn `ALLOW`); WP5 còn kiểm tra slot đầu ra và chạy thử SQL; WP6 kiểm thử tích hợp SQL; WP7 phân loại và dọn dữ liệu thật. Migration 313 chỉ xây cổng `ALLOW_FG`, không đồng nghĩa đã đủ điều kiện bật.

## Thùng ghép nhiều LOT sau khi ghép (migration 311)
- Tra cứu thùng (`usp_FVN_FgHU_Get`) và dữ liệu tem (`usp_FVN_FgHU_LabelData`) trả MỘT dòng cho thùng nhiều LOT: SL là tổng, chuỗi `LOT-SL,...` theo FIFO, kèm `LotCount`, `LotChain`.
- Ghép LOT thủ công từ chối quét lại thùng đã là thùng nhiều LOT. Màn Tách LOT (`FormTachLotGiaoHang`) tách thùng nhiều LOT theo từng LOT bằng `HandlingUnitOperationService.DraftSplitByLot`, thùng một LOT bằng `DraftSplit`; cần migration 314 / 315 và chạy thử trên DB.
- Trạng thái đầu 311 (đã lỗi thời, xem mục 316): lúc đó `usp_FVN_Delivery_Confirm`, ba reader nhập kho sản xuất, `vw_FVN_HandlingUnitLabel`, `usp_FVN_FgCombine_Pick` và `_Targets` còn REVIEW. Sau 312 / 316: Pick và Targets an toàn vì `IsFree` loại thùng nhiều LOT; ba reader nhập kho sản xuất là NOT_USED (thùng sản xuất không bao giờ nhiều LOT); còn REVIEW là danh sách 14 dòng ở mục 316.

## Cập nhật migration 316: sổ reader và thứ tự chạy

- 316 đăng ký thêm 6 thủ tục thành phẩm vào sổ reader (phạm vi FG, REVIEW): `usp_FVN_FgHU_Get`, `usp_FVN_FgHU_LabelData`, `usp_FVN_FgCombine_Pick`, `usp_FVN_FgCombine_Targets`, `usp_FVN_Delivery_ScanAndAllocate`, `usp_FVN_Delivery_ScanMultiLotHandlingUnit`. Trước 316 cổng `ALLOW_FG` không chặn vì chúng.
- `usp_FVN_HandlingUnitOperation_Post` hạ từ READY về REVIEW (bằng chứng cũ chỉ là đọc code 302). Chấm lại READY chỉ sau kiểm thử tích hợp trên DB: ghi sổ SPLIT/MERGE nhiều LOT, gọi lại cùng khóa, hai người cùng ghi sổ.
- Ba reader nhập kho sản xuất (`vw_FVN_ProductionOutputPackagePrint`, `vw_FVN_ProductionOutputReceiptStatus`, `usp_FVN_ProductionOutput_ReceiptClaim`) và `usp_FVN_HandlingUnit_Phase1Activate` chuyển NOT_USED có chứng cứ cấu trúc: hai trigger của 316 không cho thùng sản xuất (`FVN_ProductionOutputCarton`) có nhiều LOT.
- Còn REVIEW phạm vi FG sau 316 (14 dòng, cần Evidence bằng kiểm thử): `usp_FVN_HandlingUnitOperation_Post`, `usp_FVN_HandlingUnit_Transition`, `vw_FVN_HandlingUnitInventoryReconciliation`, `vw_FVN_HandlingUnitLegacyEvidence`, `vw_FVN_HandlingUnitLabel`, `vw_FVN_FgCartonBalance`, `usp_FVN_Delivery_Confirm`, `FormHandlingUnitPacking (C#)` và 6 thủ tục vừa đăng ký. Xem `Diagnostics/316_GATE_STATUS_READONLY.sql`.

### Thứ tự theo môi trường (đã chốt)
- **DB dev (bản sao, được bỏ dữ liệu):** kích hoạt Giai đoạn 1 sớm để thử luồng giao hàng mới (Phase 1 ACTIVE đồng thời đặt `LEGACY_HU_TRANSFORM_MODE` = BLOCK, đường ghép kiểu cũ tắt). Dọn dữ liệu cho `Phase1Activate` bằng `vw_FVN_HandlingUnitPhase1Readiness` và `usp_FVN_HandlingUnit_ReclassifyLegacy`. Quyết định "kích hoạt Giai đoạn 1 trước khi chuyển thành phẩm sang chứng từ chung" áp dụng cho DB dev; DB thật chỉ kích hoạt sau khi bản sao đạt cả WP5/WP6/WP7 (mâu thuẫn với dòng 1 của bảng quy trình ở đầu tài liệu được giải quyết theo đây: bảng mô tả đích cuối, mục này mô tả thứ tự theo môi trường).
- **DB thật:** giữ thứ tự ở mục "Thứ tự cutover" phía trên: chỉ kích hoạt sau khi WP5/WP6/WP7 đạt trên bản sao.

### Áp dụng migration
Chạy trên bản sao DB, mỗi lần một migration, dừng ở lỗi đầu tiên: `SQL/FVN_PCTP/05_MES/Migrations/Tools/Apply-MesMigrations.ps1 -Server <srv> -Database <db> -From 309 -To 317 -ConfirmBackup`. Chưa có migration nào trong 309-317 được chạy trên SQL Server trước khi có kết quả từ bước này.

## Quyết định đã chốt (WP5)

- **Tên chế độ:** luồng thành phẩm dùng `ALLOW_FG`, không phải `ALLOW`. Cổng `ALLOW_FG` chỉ xét reader phạm vi `FG` (hiện 14 dòng REVIEW, xem mục 316); sáu thủ tục nhóm A của linh kiện thuộc `NON_FG` nên không chặn `ALLOW_FG`. Số "1/6 reader, còn 5 thủ tục và 8 reader nhóm B" của bảng cũ tính trên sổ 21 dòng trước 313 / 316 nên không dùng nữa; sổ hiện có 33 dòng.
- **FIFO khi giao HU nhiều LOT:** chặn ở SQL (317, THROW 61710, chỉ với mã có `FVN_ItemFifoConfig.EnforceFifo=1`, cùng điều kiện cổng 240); màn Ghép LOT vẫn chỉ cảnh báo. Lý do: nếu không chặn ở giao, ghép LOT mới lên cùng LOT cũ vào một HU là cách né FIFO của một HU một LOT.
- **Thứ tự kích hoạt:** DB dev kích hoạt Giai đoạn 1 sớm để thử luồng mới; DB thật theo mục "Thứ tự cutover".
- **Chấm READY:** chỉ bằng Evidence là kết quả kiểm thử trên DB; không chấm bằng đọc code. `usp_FVN_HandlingUnitOperation_Post` đã hạ về REVIEW ở 316.
