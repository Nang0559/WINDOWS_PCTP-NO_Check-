# Tách ứng dụng khỏi kiến trúc cũ B7R2_FCC — kiểm kê và kế hoạch

Mục tiêu: ứng dụng mới chạy **hoàn toàn trên `FVN_PCTP`**. Hệ thống cũ (`B7R2_FCC`) vẫn chạy riêng với bản app cũ và
không được sửa ở đây. Nguồn dữ liệu của kiểm kê này (chụp ngày 2026-12-13):
- `Diagnostics/211_PctpAppDependencyCheck.sql` và `Diagnostics/LegacyCutoverEvidence.sql` chạy trên `FVN_PCTP`;
- đọc mã C# (không build, không chạy thử).

## Sự thật đã xác nhận trên FVN_PCTP
- 12 thủ tục cũ **không tồn tại**: `Usp_Qrcode_LOAD_PHIEU_DOCQR2405`, `Usp_Qrcode_Take_Lot2405`, `Usp_Qrcode_Take_LotYMVN`,
  `Usp_Qrcode_Take_LotYMVN2405`, `Usp_Qrcode_gheplot`, `Usp_BarCodeView_ThongKe_Tmp5`, `Usp_BarCodeView_ThongKe_Tmp5_YMVN`,
  `Usp_BarCodeView_Ghep_YMVN`, `Usp_QrCode_GhepLotYM1`, `Usp_QrCode_GhepLotYM2`, `Usp_GhepLotPrintYM1`, `sp_GetCurrentStockStatus`.
- Không có synonym `dbo.*` (migration 210 đã gỡ). Các bảng `LUUDOCQRCODE` / `TMPPHIEUGIAOHANG` không có tên trần và
  không có bản `FVN_` trong `FVN_PCTP`. `Usp_Qrcode_Update_Stock2405` **có** (đã port ở migration 202/242).
- Cổng 209 (`@IgnoreData=1`): 0 blocker.
- Các bảng cũ trong `FVN_PCTP` đều rỗng (StockHistory, LUUPHIEUGIAOHANG, IFSPHIEUGIAOHANG, DocQrCode).

## Kiểm kê trong C# (23 tham chiếu / 14 file; script `check-b7r2-legacy-calls.ps1` giữ con số này không tăng)

| File | Số | Đường mã | Tình trạng | Hướng xử lý |
|---|---|---|---|---|
| `YMVN/GIAOHANGYMN.cs` | 7 | Chỉ được tạo bởi `YMVNDOCQRCODE`; `Program.cs` đã comment các điểm vào; `docs/LEGACY_YMVN_GHEPLOT_GAP.md` cũng ghi không có đường mở | **Không với tới được** (mã chết) | Xóa cùng `YMVNDOCQRCODE` (+ Designer/resx, cập nhật `PCTP.csproj`) sau khi bạn xác nhận |
| `YMVN/YMVNDOCQRCODE.cs` | 1 | như trên | Không với tới được | như trên |
| `SubForm/UF_TACHLOT.cs` | 2 | **Có menu** (`Main_APP.Menu.cs:968`) và `PhieuDialogControl:69` | Gọi `Usp_BarCodeView_ThongKe_Tmp5(_YMVN)` — không có trong FVN_PCTP ⇒ **hỏng trên FVN_PCTP** | Cần thay bằng thủ tục MES (quyết định chức năng tách LOT) |
| `SubForm/FRM_SUALOTHVN.cs` | 1 | `PhieuDialogControl:63` | `UPDATE TMPPHIEUGIAOHANG` (tên trần, bảng không có) | Chuyển sang bảng/thủ tục MES của phiên giao hàng |
| `HVN/Edit_DH.cs` | 1 | Chưa tìm thấy chỗ mở form | `UPDATE tmpphieugiaohang` | Xác minh có dùng không; nếu không thì xóa |
| `Services/PhieuService.cs`, `Services/PhieuLoadService.cs` | 2 | `SaveFromSource(..., "Usp_Qrcode_LOAD_PHIEU_DOCQR2405")` → `LuuVaLoad` → `CallPhieuSP` **thực thi thủ tục theo tên** | Gọi thủ tục không có trong FVN_PCTP; có `LegacyDeliverySessionWriteGuard` chặn ghi khi đã có phiên MES | Bỏ lời gọi, giữ `StageMesDeliveryRows` (đã dựng phiên MES) |
| `Repositories/PhieuTmpRepository.cs`, `PhieuGiaoDBRepository.cs`, `OrderLoading/IFS/IfsOrderLoadStrategy.cs`, `OrderLoading/TableOrder/OrderTableLoadStrategy.cs` | 4 | cùng đường nạp phiếu | như trên | như trên |
| `Repositories/PhieuLotRepository.cs` | 3 | `GetLotNo`→`Take_Lot2405` (`PhieuLotService:94`), `LoadGhepLot`→`Usp_Qrcode_gheplot` (`PhieuService:654-663`), `TakeLotYMVN` | Lấy LOT chuẩn đã có `dbo.usp_FVN_Delivery_TakeLotAndMerge`; ghép LOT chưa có thay thế đã xác minh | Chuyển từng lời gọi sang MES hoặc xóa nếu không còn đường tới |
| `Repositories/PhieuKhoRepository.cs` | 1 | `INSERT INTO LUUDOCQRCODE` (tên trần) | Bảng không có trong FVN_PCTP | Ghi vào bảng QR chuẩn của phiên giao hàng |
| `BaoCao/.../DeliveryTraceRepository.cs` | 1 | báo cáo truy vết giao hàng | `LEFT JOIN dbo.LUUDOCQRCODE` — bảng không có ⇒ báo cáo lỗi trên FVN_PCTP | Đổi sang nguồn QR chuẩn (cần kiểm tra cột `GIOGIAO`, `STATUS`...) |

## Kế hoạch (mỗi bước một patch nhỏ, có thể kiểm tra)
1. **(Patch này)** Kiểm kê + guard chặn tăng thêm tham chiếu cũ. Không đổi hành vi.
2. Xóa mã chết YMVN (2 form) — cần xác nhận chức năng giao hàng YMVN đã đi qua `PhieuYmvnService`/phiên MES.
3. Bỏ lời gọi `LOAD_PHIEU` trong đường nạp phiếu (giữ staging MES), rồi các đường lấy/ghép LOT.
4. Thay `UF_TACHLOT`, `FRM_SUALOTHVN`, `PhieuKhoRepository`, `DeliveryTraceRepository` bằng nguồn MES.
5. Khi baseline = rỗng: nâng guard thành "0 tham chiếu" (như `check-legacy-stocktp-zero.ps1`).
Mỗi bước giảm số trong `.github/scripts/b7r2-legacy-baseline.txt` (`-UpdateBaseline`) và phải chạy thử trên bản sao DB.
