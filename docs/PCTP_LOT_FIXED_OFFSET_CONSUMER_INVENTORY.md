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
| `Modules/MesPlanning/ProductionLabels/ProductionLabelReports.cs` + `SQL/.../065_MES_ProductionOrderLabels.sql` + `166/168` | Round-trip contract added | Default CARTON/PALLET report QR controls bind `QrPayload`; migration 065 defines 4-field CARTON / 6-field PALLET payloads. Migration 166 widens `LabelNo` storage and 168 switches label creation to the stored ProductionLot LOT when present. Added parser round-trip tests for V1 CARTON/PALLET and V2 22-char LOT. This is a source/payload contract test, not a physical-printer scan; custom `.repx` files in `LabelLayoutStore` can override the default report and must be checked on each deployed print station. |
| `SQL/FVN_PCTP/05_MES/Diagnostics/VerifyDynamicLotMigrationLedger163_169.sql` | Read-only diagnostic added | Checks ledger presence for 163, 164, 166, 167, 165, 168, 169; checks 162 separately and verifies key dynamic-layout object postconditions. It cannot prove historical apply order because the ledger stores version/name only. Run once per FVN_PCTP environment. |
| `SQL/FVN_PCTP/06_Programmability/LegacyCandidates/QR/Usp_Qrcode_Update_Stock2405.sql` | Legacy candidate — chưa xác minh | Còn tham chiếu khóa LOT cố định; phải kiểm tra procedure thực tế đang triển khai và caller trước khi quyết định migrate/retire. |
| Migration 162 (`LEFT(...,20/13)`) | Cần xác nhận | Pairing tem theo cấu hình; xác nhận bằng harness SQL Server. |

Chỉ đặt `LegacyConsumersMigrated=1` khi mọi dòng "Còn phải xác nhận/Cần xác nhận" đã đóng và QC + SQL harness + Windows build đã chạy.
