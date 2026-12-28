# Báo cáo thực hiện Đợt sửa P1 — 2026-12-28

## Phạm vi

- Báo cáo nền: `docs/REVIEW_QA_2026-12-28.md`
- HEAD review ban đầu: `a1dc1a0911af2e652413c5460ceb5bad7141057d`
- Nhánh: `ai/auto-fix-review`
- HEAD sau P1: `de696030667ff2b9e7279a5a1565afb830a404f8`
- Các commit P1:
  - `4eedfd4f23839ff78454c2a525057ef36ca00905` — migration, MOVE, merge UI và test contracts.
  - `5fd43eb1b9315703d8c5ed2a182141e4fd5cb843` — cập nhật các UnitOfWork test fake.
  - `de696030667ff2b9e7279a5a1565afb830a404f8` — đồng bộ contract tests với quy tắc LOT và migration suffix.

**Không chạy SQL ghi lên database thật.** Không migration nào được apply vào `FVN_PCTP` hoặc `B7R2`.

## Kết quả CI

Workflow: [PCTP .NET 10 QC verification — run 52271645446](https://github.com/Nang0559/WINDOWS_PCTP-NO_Check-/actions/runs/52271645446)

- `dotnet restore PCTP.QC.Tests/PCTP.QC.Tests.csproj`: PASS
- `dotnet test PCTP.QC.Tests/PCTP.QC.Tests.csproj --no-restore --configuration Release`: **PASS — 2,514 passed, 0 failed, 0 skipped**
- `git diff --check`: PASS
- `git status --short`: clean.

Hai lượt CI trung gian phát hiện lỗi ở test fake `IUnitOfWork` và contract assertions còn dùng tên migration/quy tắc cũ. Các lỗi này đã được sửa; kết quả trên là lượt CI cuối cùng.

**Giới hạn:** workflow hiện tại chỉ restore/test `PCTP.QC.Tests`; nó không chạy `dotnet build PCTP.Net10`. Vì vậy chưa xác nhận build toàn bộ WinForms application. SQL integration scenario cũng chưa chạy vì cần database clone.

Workflow `pctp-schema-5-runs.yml` có một run push kết thúc failure nhưng không có job nào (`jobs=[]`); workflow này được cấu hình manual-dispatch. Không có SQL nào được thực thi trong run đó.

## Các thay đổi chính

### 1. Migration numbering

Đã bỏ các tên file trùng số và chuyển thành mã migration đầy đủ:

| Mã mới | Nội dung |
|---|---|
| `335A` | Production output LOT supplement / continued numbering |
| `335B` | Slot-aware stocktake freeze fence |
| `412A` | CORQ-issued HU delivery claim guard |
| `412B` | HU split/merge source và DRAFT-output guards |
| `413A` | Delivery legacy-session gap guard |
| `413B` | Handling Unit label LOT-chain decimal rendering |

Đồng bộ prerequisite:

- `336` yêu cầu `335A`.
- `413A` yêu cầu cả `412A` và `412B`.
- `415` và `420` yêu cầu `413A`.
- `422` yêu cầu `412A`.
- `413B` yêu cầu `378`.
- README nêu rõ thứ tự áp dụng, ý nghĩa suffix và các rollback tương ứng.
- Contract tests kiểm tra sáu mã suffix mới và cấm quay lại mã trần `335`, `412`, `413`.
- Có rollback cho `335B`, `412A/B`, `413A/B`. `335A` được ghi rõ là forward-only vì dữ liệu LOT/production output có thể đã phụ thuộc.

**Lưu ý DB clone:** ledger cũ chỉ có thể ghi `335`, `412`, `413` thì không đủ để suy ra file nào trong cặp đã chạy. Phải đối chiếu object definitions trên clone trước khi quyết định apply migration suffix nào. Không tự chèn ledger row để bỏ qua script.

### 2. CI failures

- Fixture `412B_MES_HandlingUnitSplitMergeGuards.sql` được copy vào test output và contract test đọc đúng tên mới.
- Assertion Delivery được sửa để kiểm tra `DocQRTable` theo source thực tế; không xóa assertion số lượng đơn hàng.
- Contract test migration 336 chuyển prerequisite từ `335` sang `335A`.
- Các contract tests ghép LOT được cập nhật để kiểm tra số lượng HU nguồn gốc trước khi bất kỳ DraftSplit nào được tạo.

### 3. Ghép LOT thủ công

- Bỏ cờ `CombinePlanAvailable = false`.
- Preview đi qua `HandlingUnitOperationService.PreviewMerge`, dùng chung HU source resolution, permission, pack quantity và merge rules.
- Màn hình yêu cầu quyền `HU.FG.MERGE/CREATE` và `HU.FG/PRINT`; HU engine kiểm tra lại quyền khi thực hiện.
- Nếu cùng LOT có nhiều HU nguồn, kiểm tra số lượng **HU nguồn gốc** phải là thùng lẻ trước khi DraftSplit/DraftMerge; không cho tự tách thùng nguyên để lách quy tắc.
- Dòng `TakeQty <= 0` không được đưa vào chứng từ ghép.
- Commit vẫn theo luồng DraftSplit/DraftMerge, in tem và Post; preview không ghi sổ.

### 4. MOVE và SlotLot

- `StockMovementService.Move` chuyển tiếp `NgaySX`, `SoPhieuTong`, `MaPhieu`, `ParentSoPhieu` từ SlotLot nguồn sang SlotLot đích.
- `BulkStockSlotRepository.GetLotDetails` đọc đủ bốn trường.
- `SlotRepository.AppendLot` / `SlotService.AppendLot` lưu ba trường được schema legacy hỗ trợ. `LegacyStockSlotRepositoryAdapter` fail-closed nếu `ParentSoPhieu` có giá trị nhưng backend legacy không hỗ trợ cột này; không âm thầm làm mất lineage.
- MOVE yêu cầu UnitOfWork đang mở; mọi đường trả Fail và exception đều rollback UnitOfWork. Caller chỉ commit khi kết quả Success.
- Bổ sung unit tests cho metadata partial/full move và rollback khi ghi SlotLot đích lỗi; bổ sung SQL integration scenario đọc lại đủ metadata.

**Call-site audit:** không tìm thấy production callsite nào gọi trực tiếp `StockMovementService.Move`. `InternalTransferRepository` và `InternalTransferRecallRepository` hiện vẫn bị chặn ở `RequireMesMoveImplementation` và không gọi `Move`; do đó chưa có luồng production MOVE thực tế để xác nhận end-to-end. Cần xử lý phần tích hợp này trong Nhóm C.

### 5. Guard và concurrency

- `PendingFinish` nằm trong `PCTP/Modules/MesPlanning/LotAllocationService.cs` dưới dạng `static Dictionary<string,long>`; các đường đọc/ghi trong Finish/Cancel/Finalize không có đồng bộ hóa và không bền qua process restart. Đây vẫn là rủi ro race/restart, chưa được sửa trong P1.
- `OperationKeyRules` được định nghĩa trong `LotPlanRules.cs`; production callsites nằm trong `HandlingUnitOperationService.CreateOperation` qua `Bound` và `ForDraft`. Không tìm thấy callsite production bổ sung trong các service planning/FG đã rà.
- `DemandAtomicFinishSchema` được gọi ở đầu `LotAllocationService.Finish`; guard kiểm tra prerequisite schema/migration 426 và 429 trước atomic finish.
- Không tìm thấy definition hoặc callsite có tên chính xác `EnsureReceiptTemNoColumns` trong các source receipt-related đã rà (`ProductionOutputReceivingService`, `ProductionOutputRepository`, form nhận thành phẩm, component receiving và stock receiving). Không thể xác nhận đường gọi này đang được bảo đảm; cần làm rõ tên/method hoặc bổ sung guard trong Nhóm C.

### 6. Repo hygiene và archive integrity

- `docs/audit_lots.md` được ghi rõ là nguồn audit hiện hành.
- `docs/audit_lots.md.bak` được gắn nhãn ARCHIVE ONLY / STALE BACKUP; không dùng làm nguồn quyết định triển khai.
- `lo4_missing_sql.zip` và thư mục `lo4_missing_sql/` **không giống byte-for-byte**. SHA-256 archive: `55a043768553a5d629bea24755d4f180b13b3ff01b8108a579ca680bdf65b384`.
- Đối chiếu ZIP central-directory uncompressed size/CRC32 với file trong thư mục giải nén cho thấy cả bốn entry đều mismatch:

| File | ZIP bytes / CRC32 | Folder bytes / CRC32 | SHA-256 folder file |
|---|---:|---:|---|
| `sql_MES_trg_FVN_HUOperationLine_LotPlanHold.sql` | 710 / `ce7c6407` | 720 / `78bce137` | `28599e7695f8fcc9a79b43b7cb53d30fa4f5bf3cde458b865d124e7dbf1c88dc` |
| `sql_MES_usp_FVN_Stocktake_ApproveAndPost.sql` | 7115 / `76f46b18` | 7320 / `1ae911bc` | `a171977b3847c1580cfffdbf9ec0678a4f1daaec92904f887395ce6d70a88160` |
| `sql_MES_usp_FVN_Stocktake_SetCount.sql` | 1783 / `d1462639` | 1799 / `74377732` | `b7fc83d1010120ef9f1ff34883c6ba14f599cc48d071c84ebb01b3f8a0dad0f9` |
| `sql_MES_vw_FVN_LotPlanFreeHu.sql` | 1749 / `ce631c1b` | 1725 / `44164549` | `9fa06b4017e2cb5c4efc05f32b59ab87a6bf92fac6c1f4811f637991ba640376` |

Kết luận: không được coi thư mục giải nén là bản sao nguyên vẹn của ZIP. Cần giải nén lại vào thư mục sạch và đối chiếu/diff trước khi dùng bất kỳ bản nào làm nguồn.

## Danh sách file P1 đã sửa

### Application code

- `PCTP/Infrastructure/Stock/LegacyStockSlotRepositoryAdapter.cs`
- `PCTP/Modules/GiaoHangKhach/Services/FgManualCombineService.cs`
- `PCTP/Modules/GiaoHangKhach/SubForm/FormGhepLotThuCong.cs`
- `PCTP/Modules/KhoCore/Application/Services/StockMovementService.cs`
- `PCTP/Modules/KhoCore/Interfaces/ISlotService.cs`
- `PCTP/Modules/KhoCore/Models/SlotLotInfo.cs`
- `PCTP/Modules/KhoCore/Repositories/BulkStockSlotRepository.cs`
- `PCTP/Modules/KhoCore/Repositories/ISlotRepository.cs`
- `PCTP/Modules/KhoCore/Repositories/SlotRepository.cs`
- `PCTP/Modules/KhoCore/Services/SlotService.cs`
- `PCTP/Modules/MesPlanning/HandlingUnitOperationService.cs`

### Tests / integration fixtures

- `PCTP.QC.SqlIntegration/ProductionBulkStockSlotRepositoryScenario.cs`
- `PCTP.QC.Tests/BulkStockAdjustServiceTests.cs`
- `PCTP.QC.Tests/DeliveryStockCommandHandlerTests.cs`
- `PCTP.QC.Tests/DeliveryStockPartThreeLayerTests.cs`
- `PCTP.QC.Tests/FgManualCombineHuPreviewContractTests.cs`
- `PCTP.QC.Tests/FgMergeThroughHuOperationContractTests.cs`
- `PCTP.QC.Tests/HandlingUnitMergeSourceLotGuardTests.cs`
- `PCTP.QC.Tests/Lo2PatchContractTests.cs`
- `PCTP.QC.Tests/ManualBomSqlContractTests.cs`
- `PCTP.QC.Tests/MigrationNamingContractTests.cs`
- `PCTP.QC.Tests/PCTP.QC.Tests.csproj`
- `PCTP.QC.Tests/ProductionOutputLotSupplementContractTests.cs`
- `PCTP.QC.Tests/StockMovementServiceTests.cs`
- `PCTP.QC.Tests/TestUnitOfWork.cs`

### Migrations, rollback and migration README

- `SQL/FVN_PCTP/05_MES/Migrations/335A_MES_ProductionOutputLotSupplementAndContinuedNumbering.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/335B_MES_StocktakeSlotAwareFreeze.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/336_MES_ManualPartAndBom.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/412A_MES_CorqIssuedHuDeliveryClaimGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/412B_MES_HandlingUnitSplitMergeGuards.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/413A_MES_DeliveryLegacySessionGapGuard.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/413B_MES_HandlingUnitLabelLotChainDecimals.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/415_MES_SlotLotAfterSessionConfirm.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/420_MES_DeliveryGapGuardFailClosed.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/422_MES_CorqGuardAllActiveClaims.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/README.md`
- `SQL/FVN_PCTP/05_MES/Migrations/Rollback/335B_ROLLBACK.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/Rollback/412A_ROLLBACK.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/Rollback/412B_ROLLBACK.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/Rollback/413A_ROLLBACK.sql`
- `SQL/FVN_PCTP/05_MES/Migrations/Rollback/413B_ROLLBACK.sql`

### Docs

- `docs/audit_lots.md`
- `docs/audit_lots.md.bak`

## Bắt buộc hoàn thành trong Nhóm C — DB clone & UAT

1. Restore clone của `FVN_PCTP`; preflight ledger/object definitions cho các mã unsuffixed 335/412/413, rồi xác định chính xác cặp migration tương ứng trước khi apply suffix. Không chạy thử trực tiếp trên DB thật.
2. Chạy theo dependency order trên clone; xác minh object definitions, ledger, idempotency và rollback từng migration. Kiểm tra 335A forward-only và rollback 335B/412A/B/413A/B.
3. Chạy `ProductionBulkStockSlotRepositoryScenario` trên clone để xác nhận read-back đủ bốn metadata fields; chạy MOVE partial/full và fault injection để chứng minh rollback cả ledger lẫn SlotLot.
4. Thiết kế concurrency/restart test cho `PendingFinish`; quyết định chuyển sang lock/concurrent store có persistence hoặc loại bỏ static state.
5. Làm rõ `EnsureReceiptTemNoColumns`; xác nhận tất cả receipt entry points đều được bảo vệ, và giữ nguyên yêu cầu migration 414/423 chỉ nhận khi tem đã PRINTED.
6. UAT ghép LOT: cùng LOT nhiều HU chỉ chấp nhận HU nguồn lẻ; thùng nguyên bị chặn; kiểm tra quyền FG/component và Admin có cả hai quyền nhưng không trộn menu/engine.
7. UAT in tem vật lý A4, retry/disconnect, in một phần lô và đối soát yêu cầu in; kiểm tra Post chỉ sau PRINTED.
8. Hoàn tất build `PCTP.Net10` và UAT UI trên Windows runner/máy test. CI hiện tại mới xác nhận QC test project, chưa xác nhận build WinForms app.
9. Giải nén lại `lo4_missing_sql.zip` vào thư mục sạch, so SHA-256 từng file với archive entries và xác lập một nguồn chuẩn duy nhất.
