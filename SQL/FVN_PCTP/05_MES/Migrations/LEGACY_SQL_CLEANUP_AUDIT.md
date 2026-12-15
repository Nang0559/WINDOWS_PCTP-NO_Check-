# Rà soát kiến trúc SQL cũ — WINDOWS_PCTP-NO_Check-

- Repo/nhánh: `Nang0559/WINDOWS_PCTP-NO_Check-`, `fix/customer-label-scan-routing`
- Commit rà soát: `a246100b75a0982d33f44f005f9ea8825420e3cc`
- Phương pháp: clone commit này, quét tĩnh toàn bộ `SQL/` (402 file) và C# (`PCTP/`, `PCTP.QC.*`), dựng lại "định nghĩa cuối cùng" của từng proc/view/function/trigger qua các migration 000–208, rồi đối chiếu tham chiếu (bỏ comment).
- **Không chạy SQL Server, không build WinForms.** Mọi kết luận dưới đây là từ đọc code; xem mục "Giới hạn" ở cuối.

## 1. Kết luận ngắn

`FVN_STOCKTP` **chưa thể DROP ở commit này**. Số lượng tồn đã nằm ở `MES.FVN_InventoryBalance` (vFVN_STOCKTP chỉ đọc `SLCONLAI` từ sổ cái), nhưng bảng vẫn là **sổ đăng ký nhập LOT** có người ghi và người đọc thật:

| Hạng mục | Số liệu (đã kiểm) |
|---|---|
| Object SQL (định nghĩa cuối) còn tham chiếu `FVN_STOCKTP` / `vFVN_STOCKTP` | 6 cần chuyển + 3 sẽ bị 210 gỡ cùng |
| Dòng C# (không tính test) chứa `FVN_STOCKTP` / `vFVN_STOCKTP` | 85 / 57 |
| Chỗ C# còn **ghi** vào `FVN_STOCKTP` | 4 nơi (mục 3) |
| Tên synonym cũ (không có tiền tố `FVN_`) còn được code dùng | 5 tên (mục 5) |

Vì vậy mình tách việc làm sạch thành hai migration. Cả hai **chưa chạy thử trên SQL Server**:

- **209** — chỉ *thêm*: bảng lưu trữ định nghĩa + thủ tục kiểm tra `MES.usp_FVN_LegacyInventory_RetirementGate` (chỉ đọc). Chạy được ngay, an toàn.
- **210** — gỡ thật (archive rồi DROP). **Tự từ chối chạy** cho tới khi cổng không còn BLOCKER và operator xác nhận đã cutover C#.

## 2. Object SQL còn phụ thuộc (blocker G01)

| Object (định nghĩa cuối ở) | Tham chiếu | Cần làm trước 210 |
|---|---|---|
| `dbo.usp_FVN_Report_CurrentStock` (06_Programmability/Procedures/Report) | `vFVN_STOCKTP` | Đọc từ `MES.vw_FVN_InventoryLotBalance` (135) |
| `dbo.Usp_Qrcode_Update_Stock2405` (202) | `FVN_STOCKTP` | Join `MES.FVN_MaterialLot` thay vì STOCKTP để lấy LOT vật lý |
| `dbo.vFVN_NhapTP` (094) | `FVN_STOCKTP` | Dựng lại worklist nhập TP trên `MES.FVN_ProductionLot` + sổ cái |
| `MES.usp_FVN_DeliveryPartKey_ResolveFromLots` (106) | `vFVN_STOCKTP` | Đọc từ view tồn canonical |
| `MES.vw_FVN_StockPartVariants` (106) | `vFVN_STOCKTP` | nt. |
| `MES.vw_FVN_ProductionLotItemIdStatus` (122) | `FVN_STOCKTP` | Đọc `MES.FVN_MaterialLot` |

Sẽ bị 210 gỡ cùng bảng (không tính là blocker): `dbo.vFVN_STOCKTP` (201), trigger `TR_FVN_STOCKTP_NoQuantityWrite` (199), `dbo.usp_FVN_MaterialLotId_Backfill` (129, không có caller nào).

Ghi chú: `usp_FVN_Delivery_ConfirmStock` (119), `…ConfirmStockPlan` (118), `usp_FVN_Slot_SaveLots` (096), `usp_FVN_Report_StockHistory` (108) chỉ tham chiếu `FVN_SlotLot` / `FVN_StockHistory`, **không** chặn 210.

## 3. Chỗ C# còn ghi vào `FVN_STOCKTP`

| File | Ghi gì |
|---|---|
| `Infrastructure/Stock/StockReceivingRepository.cs` | INSERT/UPDATE dòng LOT khi nhận hàng (SLNHAP, SLSX, SATUS, NGAYNHAP…) |
| `Modules/NhapKho/Repository/StockTPRepository.cs` | `InsertStockTp`, `UpdateStockTp` |
| `Modules/NhapKho/Repository/StockTpStatusRepository.cs` | 2 câu `UPDATE dbo.FVN_STOCKTP` (SATUS, mở lại LOT) |
| `Modules/GiaoHangKhach/YMVN/GIAOHANGYMN.cs` (`CAPNHAPTMP`) | `SLCONLAITMP` (tồn tạm YMVN) |

Đọc qua `vFVN_STOCKTP`: `StockExportRepository`, `DeliveryStockPartResolver`, `PhieuRepository`, `PhieuLotRepository`, `PhieuValidationRepository`, `PhieuLuuTruRepository`, `PhieuCurrentQrFifoValidationRepository`, `Edit_DH`, `DocQRRepository`, `NhapKhoDashboardRepository`, `ProductionLotTraceRepository`, `GIAOHANGYMN`, `BulkStockSlotRepository`, `FormDieuChinhTonKhoLot`…

## 4. Điều chỉnh so với tài liệu cutover hiện có

`INVENTORY_CANONICAL_CUTOVER_STATUS.md` ghi `NGAYNHAP1–5`, `SLNHAP1–5`, `STATUSNHAP` là cột "chết, chỉ DDL 015 tham chiếu". **Ở commit này điều đó không còn đúng**: các cột này còn xuất hiện trong `PCTP/Shared/Models/StockItem.cs`, `NhapKhoItem.cs` (STATUSNHAP), seed QC (`QC_G4_DeliveryFixture_*`, `journeys/g6/.../seed.sql`), `Invoke-Pctp*.ps1`, và trong migration 200/201. Vì vậy mình **không** đưa lệnh `DROP COLUMN` cho chúng vào migration. Cần dọn model + seed trước, rồi mới bỏ cột.

## 5. Các phần "kiến trúc cũ" khác

| Hạng mục | Tình trạng | Đề xuất |
|---|---|---|
| Synonym tên cũ (013) | Chỉ 5 tên còn được code dùng với `dbo.`: `LUUPHIEUGIAOHANG`, `STOCKTP`, `InspectionLog`, `StockHistory`, `SlotLot` (C#: `TraceTimelineNode`, `DeliveryTraceRepository`, `ProductionLotTraceRepository`, `FormBaoCaoQualityHistory`, `DefectTicketHistoryReader`; SQL: fixture QC, `PHASE16_QC_Final…`). Quét này chỉ bắt tên có tiền tố `dbo.`/`MES.`; tên trần truyền qua cấu hình thì không thấy. | Đổi 9–10 chỗ đó sang tên `FVN_*`, rồi viết migration gỡ synonym. 210 chỉ gỡ synonym trỏ tới STOCKTP. |
| `FVN_SlotLot` | Vẫn là bản chiếu vị trí vật lý (13 file C#, 096/119/…); tài liệu cutover nói "chỉ giữ làm master vị trí" nhưng chưa có quyết định cuối. | **Không** nằm trong 210. Quyết định riêng. |
| `SQL/Usp_Qrcode_Update_Stock2405.sql` (gốc `SQL/`) | Bản mới (40 KB, có `FVN_STOCKTP`), được `PCTP.QC.Tests.csproj` và `Deploy-PctpDeliveryProcedure.ps1` tham chiếu. | Giữ cho tới khi 202 là nguồn duy nhất, rồi mới xoá. |
| `06_Programmability/LegacyCandidates/QR/*` | Bản `B7R2_FCC` (DB cũ, `USE [B7R2_FCC]`). Proc còn caller C#: `Usp_Qrcode_LOAD_PHIEU_DOCQR2405`, `Usp_Qrcode_Take_Lot2405/YMVN2405`, `Usp_Qrcode_gheplot`, `Usp_BarCodeView_ThongKe_Tmp5(_YMVN)`, `sp_GetCurrentStockStatus`. | Chưa xoá. |
| Ứng viên không có caller trong repo | `Usp_Qrcode_gheplotYMVN` (0 caller, wrapper tương thích), `Usp_Qrcode_LUU_PHIEU_RetireUnsafeLegacy.sql` (script retire cho B7R2_FCC), `usp_FVN_PCTP_LegacyPreflight` + bảng `FVN_Legacy*SiteMap` (024, hỗ trợ chuyển dữ liệu từ B7R2_FCC), `Usp_Qrcode_Update_Stock_SP` (0 caller C#, 6 test tham chiếu) | **Cần bạn xác nhận** không còn máy cũ / job gọi, và dữ liệu B7R2_FCC đã chuyển xong. Mình không đưa vào migration. |
| `dbo.FVN_PartIdentity` | "Compatibility-only" theo 030; 0 caller C#, nhưng còn 5 file SQL nhắc tới. | Rà thêm trên DB thật bằng gate rồi quyết định. |
| 63 proc/view/function không thấy caller C# lẫn SQL khác | Danh sách thô (nhiều cái là công cụ quản trị/gọi động). | **Không** xoá theo danh sách này; chỉ dùng để rà tay. |

## 6. Thứ tự làm để 210 chạy được

1. **Ngay bây giờ:** chạy 209 trên bản sao → `EXEC MES.usp_FVN_LegacyInventory_RetirementGate;` xem BLOCKER thật trên DB57/DB14 (có thể khác bản quét tĩnh).
2. Chuyển 6 object ở mục 2 sang view tồn canonical (một migration 211 hoặc sửa lại các migration tương ứng nếu chưa deploy).
3. Chọn nơi lưu canonical cho `SATUS`, `SLSX`, `NGAYSX`, `CASX`, `LineCodes`, `DeptCode`, `NGAYNHAP` (đề xuất sẵn trong tài liệu cutover: `MES.FVN_ProductionLot` + sổ cái; riêng `NGAYNHAP` cần quyết định múi giờ UTC/local). Chuyển `StockReceivingRepository`, `StockTpRepository`, `StockTpStatusRepository` sang đó.
4. Thay `SLCONLAITMP` của YMVN bằng reservation trên sổ cái; sửa `CAPNHAPTMP`.
5. Chuyển các reader C# ở mục 3 sang `MES.vw_FVN_InventoryLotBalance`; CI `canonical-stock-legacy-growth` về 0 (cần đổi baseline `a7973265` thành "0 tham chiếu vận hành").
6. Backfill `MaterialLotId` còn NULL (gate G05), xoá tồn tạm (G07).
7. Chạy 210 trên bản sao có dữ liệu thật → build + QC + SQL integration → `sp_set_session_context 'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER','1'` → chạy 210 trên DB đích.

## 7. Cách chạy

```sql
-- 1) 209 (an toàn)
:r 209_MES_LegacyInventoryRetirementGate.sql
EXEC MES.usp_FVN_LegacyInventory_RetirementGate;   -- xem BLOCKER / WARNING / MANUAL

-- 2) Khi gate sạch và C# đã cutover — CÙNG một session:
EXEC sys.sp_set_session_context N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER', N'1';
:r 210_MES_RetireFvnStockTp.sql
```

Đặt hai file vào `SQL/FVN_PCTP/05_MES/Migrations/` và rollback vào `Rollback/`. Nên thêm bước kiểm tra 209/210 vào README migration (một-file-một-lần, runner dừng khi lỗi).

## 8. Giới hạn của lần rà soát này

- Chưa chạy SQL nào. Cú pháp viết theo SQL Server 2016 RTM (không `CREATE OR ALTER`, không `STRING_AGG`), nhưng chưa được compile thử; tên cột trong `FVN_STOCKTP` lấy từ DDL migration 015, cột sổ cái lấy từ 002/200.
- Quét tĩnh không thấy: SQL động ghép tên lúc chạy, job SQL Agent, báo cáo ngoài (Report Server, Excel), máy cài bản cũ. Gate G02 (quét chuỗi trong module) và G10 (lần chạy gần nhất của proc) bổ sung một phần trên DB thật.
- Số liệu lệch giữa "DB57/DB14" và repo (ví dụ migration chưa chạy) chỉ gate trên DB thật mới phát hiện được.
- Rollback 210 khôi phục bảng theo DDL 015 + dữ liệu archive. Nếu sau 015 có thay đổi cấu trúc bảng ngoài repo, hãy khôi phục từ backup.
