# Chuẩn tem QR (linh kiện, bán thành phẩm, thành phẩm)

## 1. Tiền tố

| Loại | Chuẩn | Đang phát mặc định | Đọc thêm (tem cũ) |
|---|---|---|---|
| Linh kiện | `FVN\|LOT\|STT` | `FVN1\|` | `FVN1\|` |
| Thành phẩm | `FVNFG\|LOT\|STT` | `FVN-HU:<GUID>` | `FVN-HU:` |
| Bán thành phẩm | `FVNWIP\|LOT\|STT` | `FVNWIP\|` | - |

- Trạng thái "đang phát" theo `dbo.FVN_QrPrefix.IsEmitted` (mặc định trong migration 348). Kiểm tra trên DB thật trước khi kết luận.
- Bật tiền tố chuẩn bằng `OPS_ENABLE_NEW_TEM_PREFIX.sql`, lần lượt COMPONENT → WIP → FG.
- `FVN2|` dành cho pallet / công đoạn, không cấp lại.
- `FVNG|<id>` (ghép LOT linh kiện, migration 233) chưa có trong `QrKindRegistry`: vẫn đọc như cũ, ngừng phát khi màn soạn theo LOT thay thế xong.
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
