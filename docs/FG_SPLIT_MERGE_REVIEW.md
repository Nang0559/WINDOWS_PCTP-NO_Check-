# Lịch sử rà soát tách / ghép LOT thành phẩm (SUPERSEDED)

> **Tài liệu đánh giá lịch sử**, không phải chuẩn nghiệp vụ hiện hành. Các nội dung/đề xuất tại thời điểm migration 290 phải được đối chiếu với `docs/architecture/UNIFIED_LABEL_STANDARD.md` trước khi sử dụng. Hiện tại HU chỉ chứa một LOT; không áp dụng hướng dẫn ghép nhiều LOT trong tài liệu cũ.

Trạng thái: **đã chốt 3 quyết định (mục 5), triển khai ở migration 290; chưa chạy SQL Server, chưa build**. Rà soát từ code ở commit `ea91b41`; không chạy SQL Server, không build.

## 1. Kết luận

Nhận định cũ "thành phẩm giao hàng chỉ in tem theo LOT, không có thùng nên dùng mẫu ghép LOT (migration 171/289)" **không đúng với kiến trúc hiện tại**. Thành phẩm đã có thùng / pallet là thực thể quản lý, và tách / ghép phải áp dụng cho mọi khách hàng, cả tự động lẫn thủ công. YMVN chỉ là một biến thể (Gear, mẫu tem), không phải điều kiện của luồng.

## 2. Thành phẩm đã có thùng / pallet (bằng chứng trong repo)

| Thành phần | Migration | Nội dung |
|---|---|---|
| `MES.FVN_HandlingUnit` (BOX / PALLET / RETURNABLE), `FVN_HandlingUnitContent` | 155 | Thực thể thùng có QR duy nhất, trạng thái OPEN / SEALED / SHIPPED / VOID |
| Thùng tạo ở phân chia nhập kho | 251, 254, 257 | `QtyPerCarton = MinCloseQty`, `QtyPerPallet = MaxCloseQty`; phiếu pallet + thùng HU, chế độ tem FULL / CARTON / SINGLE |
| Quét giao theo QR thùng | 156 | Quét QR thùng đã SEALED → giữ đúng LOT; `FVN_HandlingUnitDeliveryClaim` chặn một thùng giao hai lần; QR kiểu cũ vẫn chạy theo FIFO |
| Màn "Đóng gói LOT / phát hành QR thùng" | menu `menuHandlingUnitPacking` | `FormHandlingUnitPacking` (Create / AddLot / Seal) |
| Quy cách đóng gói | 151, vFVN_PCTP_ItemCatalog | `MinCloseQty` = `DefaultPackageQty` (đồng bộ từ Bravo) |

## 3. Tách / ghép hiện có và khoảng trống

| Phần | Hiện trạng | Vấn đề |
|---|---|---|
| Tách / ghép **thùng** | Migration 226 / 233 chỉ cho **thùng linh kiện còn nguyên tại PART** | Không có cho thùng thành phẩm (FG) |
| Ghép LOT thủ công (`FormGhepLotThuCong`, 171) | In tem ghép từ staging; chặn tổng SL > `MinCloseQty` | Chỉ là tem: không có chứng từ ghép, không khóa thùng nguồn, không lineage |
| Tách LOT thủ công (`FormTachLotGiaoHang`, 289) | Tem con = LOT gốc + 4 chữ số SL; chỉ kiểm tổng bằng SL tem gốc | Không gắn thùng HU; tem con không có định danh duy nhất → có thể in lại / lưu hành song song; không liên hệ `MinCloseQty` |
| Ghép tự động (kế hoạch ghép, nút "Kiểm Tra Ghép Lot") | `PhieuService.LoadGhepLot` → thủ tục cũ `Usp_Qrcode_gheplot` qua bảng TMP | Chưa chuyển sang phiên MES; `docs/LEGACY_B7R2_DETACHMENT.md` ghi "chưa có chuẩn" |
| Lấy LOT tự động theo phiên MES | `usp_FVN_Delivery_TakeLotAndMerge`, chỉ khi `IsBanQR && !CoGear` | Khách Gear (YMVN) và đơn theo bảng bị loại: `PhieuService` ném "chưa thuộc MES QR lot-taking" |
| Hiển thị nút ghép | `showGhepLot = IsMayBanQR || (CoGear && !IsLoaiSP)` | Điều kiện theo cờ khách, không theo nghiệp vụ |

Phần riêng của YMVN thật sự chỉ là: Gear ở ký tự thứ 13 của LOT, mẫu tem `GHEPLOT_YMVN`, nhận biết bằng `FVN_PartCustomerRule`. Những phần này nên là **cấu hình theo Customer Delivery Profile**, không phải rẽ nhánh trong luồng.

## 4. Kiến trúc đề xuất (một mô hình cho mọi khách)

1. **Đơn vị là thùng HU của thành phẩm.** Sổ cái và `FVN_SlotLot` không đổi khi tách / ghép (giống 226/233); vị trí không đổi; lineage bất biến.
2. **Tách thùng FG** (`SplitMulti`): thùng SEALED chưa bị claim giao, đang ở slot FG; tách N phần có tổng bằng SL thùng; mỗi phần là HU mới có QR riêng; thùng gốc giữ phần 1. Phần lẻ (< `MinCloseQty`) được đánh dấu là thùng lẻ.
3. **Ghép thùng FG**: chứng từ ghép (như `FVN_ComponentLotCombine`) liệt kê các thùng + SL lấy từ mỗi thùng; giới hạn tổng ≤ `MinCloseQty` của mã hàng; một QR ghép cho cả tem; thùng nguồn bị giữ khỏi giao riêng lẻ khi chứng từ còn mở.
4. **Tự động** là bước *đề xuất* chạy trên phiên giao hàng MES: từ FIFO theo LOT, nếu SL cần < SL thùng → đề xuất tách; nếu SL cần là nhiều thùng lẻ → đề xuất ghép đủ quy cách. Thủ kho xác nhận rồi mới tạo thùng / chứng từ và in tem. Thay thế `Usp_Qrcode_gheplot` và bỏ điều kiện `!CoGear`.
5. **Biến thể theo khách** chỉ nằm ở profile: mẫu tem, quy tắc Gear (chiều phân bổ), quy cách đóng gói riêng nếu có.
6. **Migration 171 / 289** giữ vai trò đường in tem tương thích cho đến khi 2–3 xong; không mở rộng thêm.

## 5. Quyết định đã chốt (triển khai ở migration 290)

1. **Giao thiếu một thùng => tách thùng thật** (tạo HU BOX mới + QR `FVN-HU:<uid>`, dán tem mới). Thùng gốc giữ phần 1; SL hiệu lực = `PackedQty - SPLIT_OUT - MERGE_OUT` (giống linh kiện, không sửa `PackedQty`). Sổ cái tồn không đổi.
2. **Thùng ghép nhiều LOT => chứng từ ghép** `MES.FVN_FgLotCombine` / `FVN_FgLotCombineLine` (mẫu `FVN_ComponentLotCombine`, migration 233). Không có HU nhiều LOT vì `FVN_HandlingUnitContent` có `UQ ... OneLot` (một LOT / HU, cả linh kiện lẫn thành phẩm).
3. **Chỉ mức thùng.** Pallet không tách / ghép.

### Luồng tự động (phiên MES)
- **KIỂM TRA GHÉP LOT** vẫn chỉ là danh sách dự kiến (dòng giao có > 1 LOT trong allocation).
- **IN** gọi `usp_FVN_Delivery_RecordFgLotCombine`: thùng đã quét QR trong phiên vào chứng từ; phần quét QR kiểu cũ theo LOT lấy thùng FG tự do theo FIFO, thùng cuối không vừa thì tách thật. In lại cùng chuỗi LOT không tạo trùng; đổi chuỗi LOT thì chứng từ OPEN cũ tự VOID (SUPERSEDED).
- Thùng nằm trong chứng từ OPEN bị giữ (không tách, không quét giao ở phiên khác). Khi allocation của dòng giao POSTED: chứng từ ISSUED, thùng SHIPPED.

### Chưa làm
- Nhãn ghép vẫn dùng QR chuỗi LOT cũ (`LOT:ITEM:DD/MM/YY:SL`); QR `FVNF|<id>` của chứng từ chưa in ra tem và quét giao chưa nhận `FVNF|`.
- Chưa có màn hình hủy chứng từ ghép (có `usp_FVN_FgLotCombine_Void`), chưa có tách thủ công cho thùng nhiều thùng/lần.
- Ghép thủ công `FormGhepLotThuCong` vẫn là đường tem 171 cho đến khi chuyển sang chứng từ.

## 6. Cập nhật migration 291 (đã chốt thêm)

- Chứng từ ghép được xác nhận là mô hình ghép nhiều LOT (không có HU nhiều LOT).
- Hàng tồn cũ chưa có thùng HU: **kho tạo thùng trước**; hệ thống không tự tạo HU, chỉ báo thiếu bao nhiêu.
- Thiếu hàng để ghép: **in các dòng đủ**, dòng thiếu bị đánh dấu trên lưới (Cần / Đủ / Thiếu) và không in.
- Sau khi tách thật khi bấm IN: tự mở in tem cho thùng mới và thùng gốc đã đổi SL; tem ghép được đánh dấu đã in sau khi người dùng xác nhận.

Còn lại: quét thẳng QR `FVNF|` ở quét giao, hỏi tách thùng ngay lúc quét giao thiếu, màn hình hủy chứng từ / hủy theo phiên, chuyển ghép thủ công `FormGhepLotThuCong` sang chứng từ.
