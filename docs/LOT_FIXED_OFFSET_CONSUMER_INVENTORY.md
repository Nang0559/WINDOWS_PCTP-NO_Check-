# Kiểm kê consumer LOT dùng offset cố định (V1)

Cơ sở: commit `1383a81f2febedd6d299c3b73bba8a54febc4e4c`; bổ sung rà soát tại `5f81e8e4d81d8a4281409e9721531bc2b9d4f49e` (cùng đọc mã/grep, chưa build, chưa chạy SQL) (branch `fix/customer-label-scan-routing`, 2026-12-03). Kiểm kê bằng đọc mã và grep, **chưa** build Windows,
chưa chạy QC đầy đủ, chưa chạy SQL Server. Danh sách này là điều kiện để đặt `LegacyConsumersMigrated = 1`
(xem `SQL/FVN_PCTP/05_MES/Migrations/README.md`, cổng `THROW 55762`).

Guard chống tái phát: `PCTP.QC.Tests/LotFixedOffsetRegressionGuardTests.cs` (chỉ ba file tương thích V1 bên dưới được giữ offset).

## A. Đã chuyển sang layout (không còn offset cứng)

| Nơi | Cách xử lý |
|---|---|
| `QRCodeParser.ParseQRCode` | `RawLotNoSL` = token in; `LotNo`/`RawLotNo` = LOT canonical theo catalog; có catalog mà không nhận diện được thì ném `FormatException` (fail-closed) |
| `QRCodeParser.ParseTachLotQr` | Xác định hậu tố từ SL field 4; không còn nhánh giả định LOT 27 ký tự |
| `QRCodeWorkflowAdapter` | Truyền `qr.LotNo` (đã canonical) vào `StockMovementRequest` |
| `PhieuRepository` | `LotNoLayoutAmbient.GetGenealogyKey` thay `Substring(0, 13)` |
| `YAMAHAQRCDE_SP` (nhánh đơn) | `GetGenealogyKey` + `GetGearCode`; không còn cắt 12 so với 13 |
| `YMVNDOCQRCODE` (nhánh có catalog) | `GetGenealogyKey` + `GetGearCode` |
| `DocQRScanEngine` (nhánh `layoutConfigured`) | `TryResolve`, lỗi rõ ràng khi không khớp layout |
| `StockTPRepository.GetTonKhoTheoLot` | Độ dài so khớp lấy từ LOT canonical (`canonicalLength`), không cố định 20 |
| `PhieuLotRepository.LoadLotsByFactoryParts` | SQL chỉ gom theo LOT nguyên văn; khóa gom tồn + thứ tự FIFO (ngày, ca, khóa) do `LotContext.TryGetFifoKey` quyết định theo layout. Cột trả về giữ nguyên (LOT, SLCONLAI, SLXUAT, PART, NAME, FIFO_RANK, FIFO_REQUIRED) |
| `FRM_CHON_LOT_KHO`, `YmvnGearQuantityValidator`, `PhieuCurrentQrFifoValidationRepository` | Gear qua `LotContext.FromAmbient().GearOfKey` thay `LotCodeHelper.GetGearFromKey` (vị trí 12 cố định) |
| `NhapTpReceivingService` (CASX) | Ca qua `LotContext.FromAmbient().TryGetShift`; layout không đọc được → dùng `phieuLive.CaSX` như dự phòng cũ |
| Migration 166 | Sửa `MES.usp_FVN_Delivery_ScanAndAllocate` lúc deploy: bỏ `LEFT(l.LotNo,13/20)`, cài bộ đọc layout, post-check `THROW 55709` |

## B. Còn offset, được phép (tương thích V1, chỉ chạy khi chưa có catalog)

| Nơi | Ghi chú |
|---|---|
| `LotCodeHelper.StripCounterAndQty(string)`, `GetFullKey`, `BuildCandidateFinds`, `TryGetShiftFromLot`, `GetReliablePrefix` | Ưu tiên catalog; fallback V1. Caller mới phải dùng `LotContext` |
| `LotNoLayoutAmbient.GetGenealogyKey` | Fallback 13 ký tự chỉ khi chưa có catalog |
| `QRCodeParser.NormalizePrintedLotToken` | Nhánh V1 20/28 ký tự chỉ khi chưa có catalog |

## C. Còn lại, cần quyết định hoặc xác nhận nghiệp vụ

| Nơi | Vấn đề | Việc cần làm |
|---|---|---|
| `YAMAHAQRCDE_SP` nhánh ghép lô (`LOTSLFCC.Length == 22`, `Substring(1, 6)`, `LOT.Substring(7, 5)`) | Định dạng ghép lô đời cũ, offset cứng, không đi qua layout | Xác nhận khách còn dùng; nếu còn, chuyển sang `LotContext` + test với mẫu thật |
| `YAMAHAQRCDE_SP` ~dòng 452-460 (`Substring(6, 5)`, `Substring(11, 2)`) | Áp lên **khóa phả hệ** đã chuẩn hóa (luôn DATE6+ITEM5+SHIFT1+GEAR1), nên đúng cho cả layout dời Gear; chỉ sai nếu độ dài segment DATE/ITEM/SHIFT/GEAR thay đổi | Ghi chú rủi ro; thêm test khi có layout đổi độ dài |
| `YMVNDOCQRCODE` nhánh `LOTSLFCC.Length == 26` | Chỉ chạy khi chưa có catalog; `int.Parse(LOT.Substring(6, 5))` là validation ngầm | Xóa khi V2 publish, hoặc thay bằng `LotContext` |
| `DocQRScanEngine.NormalizeLotFCC_HTN`, nhánh `!layoutConfigured` | Gọi `StripCounterAndQty(string)` (V1 fallback) | Chuyển sang `LotContext.ToLotKey` |
| `Usp_Qrcode_gheplot.sql` (LegacyCandidates) | Chưa migrate — đã đọc logic, chưa sửa. Gear branch lấy `LEFT(LOT,20)` + ký tự 13 làm Gear; HVN branch gom và cập nhật `STOCKTP` theo khóa 20. Đây là thuật toán ghép/cấp phát tồn tạm, không sửa bằng thay offset đơn thuần. |
| `ClassifyLotKey` / `LotKeyKind.Full20` | `Full20` là tên enum tương thích cũ, không phải độ dài canonical LOT. Ngưỡng `>= 20` chỉ phân loại nhóm đầu vào; `GetFullKey` ưu tiên Layout catalog và có thể trả 22/28/... ký tự. | Đã bổ sung chú thích rõ trong enum, `ClassifyLotKey`, `GetSearchKey` và caller `StockTPRepository`; chưa đổi tên public enum để tránh phá caller chưa kiểm kê. |
| SQL: `LegacyCandidates/QR/Usp_Qrcode_gheplot.sql` (`LEFT(LOT, 20)`) | Chưa nằm trong chuỗi migration, vẫn khóa 20 | Quyết định bỏ hay migrate trước khi dùng |
| SQL: migration 095, 100, 106, 119, 129 (`KeyLen` 20/13, `LEFT(...,20)`) | Migration lịch sử; chưa xác minh có bị 163-169 thay thế | Kiểm tra `OBJECT_DEFINITION` trên DB thật sau khi chạy 163-169 |

### C2. Phát hiện bổ sung (chưa sửa, chỉ dashboard/đối chiếu, không ghi kho)

| Nơi | Vấn đề | Việc cần làm |
|---|---|---|
| `NhapKhoDashboardRepository` (`NORMALIZE_LOT_EXPR`: `LEFT(x,20)` / `LEFT(x,13)`) | Gom tồn theo 20/13 ký tự; hai LOT V2 chỉ khác PLANT bị gộp trên dashboard cảnh báo lệch | Chuyển sang `LotCodeHelper.BuildLotMatchSql` với độ dài từ layout, hoặc gom ở C# như `PhieuLotRepository`; không dùng kết quả để ghi/trừ kho |
| `StockLookupFilter.Head` (13 ký tự) | Chỉ làm khóa nhóm sơ bộ trước `AreLotKeysEquivalent`; tiền tố của cùng một LOT nên không sai, nhưng nên ghi chú | Giữ, ghi chú |
| `LotFixedOffsetRegressionGuardTests` | Trước đây chỉ bắt `Substring(0,13/20/27)` và `[12]`; bỏ sót `LEN_LEGACY_KEY`, `LEFT(...,20)` trong SQL chuỗi và `Substring(13,1)` | Đã thêm bắt `GetGearFromKey/GetGearPart/TryGetShiftFromLot`; SQL nhúng trong C# vẫn phải rà tay |

## D. Không liên quan LOT

`BulkStockSlotRepository` (`requestId.Substring(0, 12)`), `TraceReportExporter` (`Substring(0, 28)` cắt tên sheet),
`PhieuNoHelper` (8 ký tự cuối chỉ để đặt tên số phiếu).
