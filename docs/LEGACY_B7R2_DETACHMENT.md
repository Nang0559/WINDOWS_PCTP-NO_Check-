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

## Kiểm kê trong C# (13 tham chiếu / 11 file sau bước 2; script `check-b7r2-legacy-calls.ps1` giữ con số này không tăng)

| File | Số | Đường mã | Tình trạng | Hướng xử lý |
|---|---|---|---|---|
| ~~`YMVN/GIAOHANGYMN.cs`~~, ~~`YMVN/YMVNDOCQRCODE.cs`~~ | ~~7 + 1~~ | Chưa bao giờ nằm trong `PCTP.csproj` (không được biên dịch); `Program.cs` đã comment các điểm vào | **Đã xóa ở bước 2** (cùng Designer/resx; 4 dòng liên kết trong `PCTP.QC.Tests.csproj` và 7 test đọc mã nguồn của chúng) | Xong. `YMVN/ERR_CNK`, `YMVN/YAMAHAQRCDE_SP`, `YMVN/YMVN_CHONGIAO` (cs + Designer + resx): **đã xóa** (không biên dịch, hai file đầu còn `new GIAOHANGYMN(...)`). Giữ `ClsPGH`, `DS_ERR_CNK`, `IDS_CNK` vì `PhieuKhoRepository` / `PhieuYmvnService` / `frm_err-cnk` còn dùng |
| ~~`SubForm/UF_TACHLOT.cs`~~ | ~~2~~ | Từng có menu `menuTachLot` (quyền `LOT.SPLIT`) và nút "In Tách Lot" ở phiếu giao hàng HVN | **Thay bằng `SubForm/FormTachLotGiaoHang.cs`** (migration 289): staging theo Site + máy, `usp_FVN_Delivery_StageTachLotPrint` → `usp_FVN_Report_SplitLotLabel`, nhật ký `FVN_DeliveryTachLotLog`; không dùng `Usp_BarCodeView_ThongKe_Tmp5` / `TMPLOTTACH` / `B20item` / `B20ItemQuyCach`. Lối vào (menu, nút, `ShowTachLot`, sự kiện `InTachLot`, bước `ModuleFlowCatalog`) được khôi phục | Cần thiết vì migration 239: FIFO ném 61700 khi tem cũ nhất không vừa SL cần lấy, và hướng dẫn là tách tem rồi quét lại |
| `SubForm/FRM_SUALOTHVN.cs` | 1 | `PhieuDialogControl:63` | `UPDATE TMPPHIEUGIAOHANG` (tên trần, bảng không có) | Chuyển sang bảng/thủ tục MES của phiên giao hàng |
| `HVN/Edit_DH.cs` | 1 | Chưa tìm thấy chỗ mở form | `UPDATE tmpphieugiaohang` | Xác minh có dùng không; nếu không thì xóa |
| `Services/PhieuService.cs`, `Services/PhieuLoadService.cs` | 2 | `SaveFromSource(..., "Usp_Qrcode_LOAD_PHIEU_DOCQR2405")` → `LuuVaLoad` → `CallPhieuSP` **thực thi thủ tục theo tên** | Gọi thủ tục không có trong FVN_PCTP; có `LegacyDeliverySessionWriteGuard` chặn ghi khi đã có phiên MES | Bỏ lời gọi, giữ `StageMesDeliveryRows` (đã dựng phiên MES) |
| `Repositories/PhieuTmpRepository.cs`, `PhieuGiaoDBRepository.cs`, `OrderLoading/IFS/IfsOrderLoadStrategy.cs`, `OrderLoading/TableOrder/OrderTableLoadStrategy.cs` | 4 | cùng đường nạp phiếu | như trên | như trên |
| `Repositories/PhieuLotRepository.cs` | 3 | `GetLotNo`→`Take_Lot2405` (`PhieuLotService:94`), `LoadGhepLot`→`Usp_Qrcode_gheplot` (`PhieuService:654-663`), `TakeLotYMVN` | Lấy LOT chuẩn đã có `dbo.usp_FVN_Delivery_TakeLotAndMerge`; ghép LOT chưa có thay thế đã xác minh | Chuyển từng lời gọi sang MES hoặc xóa nếu không còn đường tới |
| `Repositories/PhieuKhoRepository.cs` | 1 | `INSERT INTO LUUDOCQRCODE` (tên trần) | Bảng không có trong FVN_PCTP | Ghi vào bảng QR chuẩn của phiên giao hàng |
| `BaoCao/.../DeliveryTraceRepository.cs` | 1 | báo cáo truy vết giao hàng | `LEFT JOIN dbo.LUUDOCQRCODE` — bảng không có ⇒ báo cáo lỗi trên FVN_PCTP | Đổi sang nguồn QR chuẩn (cần kiểm tra cột `GIOGIAO`, `STATUS`...) |

## Kế hoạch (mỗi bước một patch nhỏ, có thể kiểm tra)
1. **(Patch này)** Kiểm kê + guard chặn tăng thêm tham chiếu cũ. Không đổi hành vi.
2. ~~Xóa mã chết YMVN và thay `UF_TACHLOT` bằng `FormTachLotGiaoHang` (migration 289)~~ — **đã làm**.
3. Bỏ lời gọi `LOAD_PHIEU` trong đường nạp phiếu (giữ staging MES), rồi các đường lấy/ghép LOT.
4. Thay `FRM_SUALOTHVN`, `PhieuKhoRepository`, `DeliveryTraceRepository` bằng nguồn MES.
5. Khi baseline = rỗng: nâng guard thành "0 tham chiếu" (như `check-legacy-stocktp-zero.ps1`).
Mỗi bước giảm số trong `.github/scripts/b7r2-legacy-baseline.txt` (`-UpdateBaseline`) và phải chạy thử trên bản sao DB.

## Tách LOT / in tem ghép: kiến trúc FVN
- **Ghép LOT** (đã port từ trước, migration 171): `FormGhepLotThuCong` → `FVN_DeliveryGhepLotPrintTmp` → `usp_FVN_Report_MergeLotLabel` → mẫu `GHEPLOT` / `GHEPLOT_YMVN`.
- **Tách LOT / in lại tem gốc** (migration 289): `FormTachLotGiaoHang` → `FVN_DeliveryTachLotPrintTmp` (khóa Site + máy + STT) → `usp_FVN_Report_SplitLotLabel`, cùng 11 cột report như ghép LOT. Tem con = LOT gốc + 4 số SL; tổng SL tem con phải bằng SL tem gốc (kiểm cả ở C# lẫn SQL).
- **Tồn kho (sổ cái) không đổi** ở bước in: tem con có cùng LOT gốc; chỉ khác hậu tố SL. Đây là đường **in tem tạm thời tương thích** (staging theo Site + máy), không phải mô hình thùng của thành phẩm — xem `docs/FG_SPLIT_MERGE_REVIEW.md`.
- Khách YMVN được nhận biết bằng `dbo.FVN_PartCustomerRule` (CustomerCode `0100002`, `IsActive=1`) và Gear lấy từ `dbo.FVN_Gear`, thay `B20ItemQuyCach` / `B20Gear`. Bảng `FVN_PartCustomerRule` phải được khai báo cho các mã YMVN thì mới in đúng mẫu YMVN. `FormGhepLotThuCong` vẫn dùng bảng cũ (còn trong baseline), chuyển ở bước sau.
- Phía linh kiện có kiến trúc thùng riêng (migration 226/233: `FVN_HandlingUnitSplitMerge`, `FVN_ComponentLotCombine`, `usp_FVN_ComponentHU_SplitMulti`, QR `FVNG|id`), giới hạn ở thùng linh kiện còn nguyên tại PART. **Thành phẩm cũng có thùng / pallet thật** (HandlingUnit migration 155; thùng theo `MinCloseQty` tạo ở phân chia nhập kho, migration 251; quét giao theo QR thùng, migration 156). Câu "thành phẩm giao hàng chỉ in tem theo LOT" trước đây là sai; tách / ghép thành phẩm cần mô hình ở mức thùng cho mọi khách hàng — xem `docs/FG_SPLIT_MERGE_REVIEW.md`.
