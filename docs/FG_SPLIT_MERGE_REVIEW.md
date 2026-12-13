# Tách / ghép LOT thành phẩm khi giao hàng — rà soát kiến trúc

Trạng thái: **đề xuất, chưa triển khai** (cần chốt 3 quyết định ở mục 5). Rà soát từ code ở commit `ea91b41`; không chạy SQL Server, không build.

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

## 5. Cần chốt trước khi viết migration

1. Khi giao thiếu một thùng, kho có **tách thùng thật** (tạo HU + QR mới, dán tem mới) hay chỉ in tem con tạm (như hiện nay)? Đề xuất: tách thật, vì quét giao đã dùng QR thùng.
2. Thùng ghép nhiều LOT: một HU chứa nhiều LOT (`FVN_HandlingUnitContent` hỗ trợ) hay chỉ chứng từ ghép như linh kiện? Đề xuất: chứng từ ghép (không đổi HU nguồn).
3. Pallet có tách / ghép không, hay chỉ ở mức thùng?
