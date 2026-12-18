# Chuẩn tem QR (linh kiện, bán thành phẩm, thành phẩm)

## 1. Tiền tố

| Loại | Chuẩn | Đang phát mặc định | Đọc thêm (tem cũ) |
|---|---|---|---|
| Linh kiện | `FVN\|LOT\|STT` | `FVN1\|` (cho đến khi bật COMPONENT) | `FVN1\|` |
| Thành phẩm | `FVNFG\|LOT\|STT` | `FVN-HU:<GUID>` (cho đến khi bật FG) | `FVN-HU:` |
| Bán thành phẩm | `FVNWIP\|LOT\|STT` | Chưa phát khi WIP chưa bật (không có alias cũ tương thích) | - |

- Trạng thái "đang phát" theo `dbo.FVN_QrPrefix.IsEmitted` (mặc định trong migration 348). Khi COMPONENT / WIP / FG chưa bật, C# không được tự rơi về tiền tố chuẩn; nếu không có alias cũ tương thích thì phải chặn phát hành. Kiểm tra trên DB thật trước khi kết luận.
- Bật tiền tố chuẩn bằng `OPS_ENABLE_NEW_TEM_PREFIX.sql`, lần lượt COMPONENT → WIP → FG.
- `FVN2|` dành cho pallet / công đoạn, không cấp lại.
- `FVNG|<id>` là QR định danh bản ghi ghép LOT linh kiện (migration 233), không phải QR tem `LOT|STT`. Đã đăng ký thành loại riêng `ComponentMergedLabel` trong C# registry và `COMPONENT_MERGED` trong SQL (migration 354). Chỉ đọc/tra cứu; không dùng để cấp tem thùng và không đưa vào `FormatTem`.
- `GH-...` là mã lô ghép, nằm ở vị trí LOT, không phải tiền tố.

## 2. Nguyên tắc chung

1. Tồn chỉ tính theo LOT: `MES.FVN_InventoryBalance` (MaterialLotId, vị trí, trạng thái). Tem không quyết định tồn.
2. Tem là sổ phát hành: một HU = một QR; số tem tăng trong LOT, không dùng lại, kể cả tem hủy.
3. Hai trục trạng thái, không gộp:
   - In tem: REQUESTED → PRINTED / FAILED / CANCELLED (`FVN_HandlingUnitLabelPrint`).
   - Thùng: OPEN → SEALED → SHIPPED; kết thúc bằng RETIRED (bị tách/ghép thay thế) hoặc VOID (hủy).
4. In chưa xác nhận thì không ghi sổ; hủy chứng từ, thùng nguồn giữ nguyên.
5. Tách: tổng SL đầu ra = SL thùng nguồn; thùng nguồn RETIRED; mọi đầu ra có tem mới (quy tắc chặt).
6. Ghép: một tem `GH-` kèm bảng LOT thành phần; thùng nguồn RETIRED; không sửa LOT thành phần sau khi ghi sổ.
7. In lại tem (hỏng/mất) giữ nguyên QR, ghi lý do và cách xử lý tem cũ; khác với tách/ghép.
8. Đối soát `MES.vw_FVN_LotStockVsTem` chỉ cảnh báo.

## 3. Ranh giới với các họ QR khác

Các họ dưới đây không thuộc chuẩn tem MES `<prefix>|LOT|STT`, dù cùng được quét bằng đầu đọc QR:

1. **Tem tổng / tem hộp**: các chuỗi phân cấp có dấu `:` hoặc cấu trúc 6 trường / 4 trường do `QRCodeParser` xử lý. Đây là hợp đồng phân cấp/đóng gói riêng; không phân loại chúng thành Component, FG hoặc WIP và không tự chuyển đổi sang `LOT|STT`.
2. **Tem khách hàng**: định dạng do cấu hình `Delivery.Labels` khai báo (delimiter, field, role và quy tắc parse). Không áp tiền tố nội bộ FVN lên tem khách; router chỉ nhận theo role FCC / Customer đã cấu hình.
3. **QR pallet / QR công đoạn `FVN2|`**: giữ nguyên là họ QR riêng. Hiện có hai cấu trúc đã tồn tại: `FVN2|PalletNo` và `FVN2|LabelCode|LOT|OperationNo`. Cùng namespace nhưng khác grammar; parser phải gọi registry trước rồi phân nhánh theo cấu trúc, tuyệt đối không diễn giải thành `LOT|STT` hoặc tái sử dụng `FVN2|` cho loại tem khác.
4. **Mã LOT ghép**: `GH-...` là mã LOT nghiệp vụ nằm trong vị trí LOT của QR chuẩn, không phải tiền tố QR. `FVNG|<id>` là QR tham chiếu bản ghi ghép cũ, không phải mã LOT. Hai cơ chế không thay thế lẫn nhau; không phát sinh mới `FVNG|` khi luồng GH- đã thay thế.
5. **Hai miền định danh LOT**: LOT sản xuất theo layout 20 ký tự và LOT linh kiện có SupplierId5 là hai hợp đồng dữ liệu khác nhau. Không dùng offset cố định hoặc cắt chuỗi theo giả định một miền có cấu trúc của miền còn lại.

## 4. Quy tắc cutover và ngừng phát tem cũ

- Chưa bật tiền tố chuẩn chỉ vì migration đã cài. Phải xác nhận reader C# và SQL đã deploy đủ trên mọi máy trạm / DB trước.
- Trước cutover, chạy `OPS_AUDIT_HU_QR_WRITERS.sql` để lập danh sách module còn literal cũ; phân loại reader/writer và chuyển mọi writer còn lại sang `MES.usp_FVN_HandlingUnit_AllocateQr`. Không bật khi còn writer chưa xử lý.
- Bật theo đúng thứ tự COMPONENT → WIP → FG bằng `OPS_ENABLE_NEW_TEM_PREFIX.sql`; mỗi loại chạy preflight riêng, bật một loại, in thử, quét lại, đối soát rồi mới sang loại tiếp theo.
- Trước COMPONENT, phải chặn luồng split/merge linh kiện cũ có bộ đếm riêng bằng `LEGACY_HU_TRANSFORM_MODE=BLOCK`, hoặc có biên bản xác nhận mọi caller cũ đã ngừng. Không được chạy song song bộ đếm FVN1 và FVN.
- Không đặt ngày ngừng đọc alias cũ theo lịch nếu chưa đối soát tem vật lý. Chỉ ngừng phát alias cũ sau khi bật canonical; chỉ ngừng đọc alias cũ khi tem cũ đã hết vòng đời và có số liệu xác nhận.
- Rollback phát hành: tắt riêng kind bằng `usp_FVN_QrPrefix_SetEmit`; không sửa QR đã in, không tái cấp số tem đã dùng.
