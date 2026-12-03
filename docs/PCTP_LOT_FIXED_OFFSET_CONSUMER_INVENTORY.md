# Inventory consumer LOT dùng offset cứng (cổng `LegacyConsumersMigrated`)

Commit rà soát: `6114d7a4` (+ patch `fix/lot-offset-inventory`). Guard tự động:
`PCTP.QC.Tests/FixedOffsetLotConsumerInventoryTests.cs`.

| File | Trạng thái | Ghi chú |
|---|---|---|
| `Shared/Common/LotCodeHelper.cs` | Bridge | Định nghĩa V1 (`LEN_HEAD_FIXED`). `GetFullKey`, `TrimToCanonicalOrV1` đi qua catalog trước. |
| `Shared/Common/LotContext.cs`, `LotNoLayoutAmbient.cs` | Bridge | Fallback V1 chỉ khi chưa có catalog. |
| `Shared/Helpers/QRCodeParser.cs` | Đã migrate | `RawLotNoSL` = token in; `LotNo` = LOT canonical; fail-closed khi có catalog mà không nhận diện. |
| `Shared/Common/TemFccParseResult.cs`, `Modules/GiaoHangKhach/Services/DocQRScanEngine.cs` | Đã migrate (fallback V1) | Cần test catalog-backed V2. |
| `Modules/GiaoHangKhach/Repositories/PhieuKhoRepository.cs` | Đã migrate trong patch này | 3 chỗ `TrimTo(.., 20)` → `TrimToCanonicalOrV1`. |
| `Modules/GiaoHangKhach/Repositories/PhieuLotRepository.cs` | Còn phải xác nhận | `fullKeyLen = LEN_HEAD_FIXED` trong truy vấn candidate; cần test V2. |
| `Modules/KhoCore/Repositories/BulkStockSlotRepository.cs` | Không liên quan | `Substring(0,12)` của GUID. |
| `SQL ... LegacyCandidates/QR/Usp_Qrcode_gheplot.sql`, `Usp_Qrcode_Update_Stock2405.sql` | Legacy, chưa chạy production | `LEFT(LOT,20)`; phải migrate hoặc retire trước khi publish V2. |
| Migration 162 (`LEFT(...,20/13)`) | Cần xác nhận | Pairing tem theo cấu hình; xác nhận bằng harness SQL Server. |

Chỉ đặt `LegacyConsumersMigrated=1` khi mọi dòng "Còn phải xác nhận/Cần xác nhận" đã đóng và QC + SQL harness + Windows build đã chạy.
