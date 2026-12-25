# CHANGELOG_AI

## 2026-12-23 ? Control Tower FIRM/demand banner and BOM values

- Changed the Control Tower empty-demand banner to use the selected row's `PlanStatus`: non-FIRM remains a pre-demand message; FIRM with no returned demand rows now reports a missing demand lookup and suggests checking `ProductPartSource`/BOM/PlanLine and refreshing. The dashboard status and demand-detail query remain unchanged.
- Added common `FvnGridLocalizer.LocalizeValue` mappings for BOM display values (`Consumed`, `Not Phantom Consume`) and applied them only during grid cell formatting. Bound raw values and CSV export remain unchanged.


## 2026-12-23 ? Vietnamese BOM UI and i18n source audit

- Localized the Product Structure Graphic form title, controls, all six tabs, tree/context actions, and both DataGridView header sets. Kept data keys and CSV headers unchanged; left FvnGridLocalizer untouched.
- Added `docs/UI_I18N_AUDIT.md` with the repository UI source sweep, fixed BOM surfaces, and candidate WARN files for contextual/runtime review.

## 2026-12-23 — Full SQL/C#/documentation audit and HU QR contract fail-safe

- Inventoried all `SQL/` files by extension/folder and documented the canonical/deployable vs diagnostics, rollback, repair, candidate, archive, and evidence classifications in `SQL_FULL_AUDIT_MATRIX.md`. The static SQL token inventory is explicitly labeled corpus evidence, not live schema or deployment approval.
- Reconciled core component demand, FIRM, MES execution, FG receipt, delivery, stock projection, IFS/master mapping, and AI SQL surfaces against C# call sites and Markdown behavior claims. Captured remaining runtime/DB evidence gaps and locked-history proposals.
- Confirmed nine MES procedures declare `@HandlingUnitQrPayload nvarchar(120)` while the HU v3 codec permits 850 characters and eight procedures have direct C# callers that had been binding 850. Added `LegacySqlHuQrParameterGuard` at affected repository/service calls to reject >120 before SQL parameter truncation; HU codec, QR format, `@PalletQr`, `LabelId`, and migration history remain unchanged.
- Added DBA-review-only proposal `docs/sql-audit/PATCH_PROPOSALS.md` and SELECT-only QA verifier `docs/sql-audit/Verify_HuQrProcedureParameterWidths_READONLY.sql`. No SQL migration or real DB was modified or executed.
- Updated `E2E_BUSINESS_FLOW_AUDIT.md` and `MENU_AUDIT_OVERNIGHT.md` to state the confirmed contract mismatch and application limitation. Release build, diff check, and status are recorded after validation below.


## 2026-12-22 — Rà soát Sản xuất MES khớp Linh kiện PART

- Rà source theo luồng BOM → kế hoạch/FIRM → demand/request → xuất kho/HU; ghi kết quả và checklist DB test tại `MES_PRODUCTION_PART_REVIEW.md`.
- Luồng IFS đi qua common demand/request services và giữ cấp phát PART → WIP trong dịch vụ/procedure hiện hữu. Reader quy cách PART đã theo `FVN_PackagingSpec` category COMPONENT; WIP/FG và số liệu demand/stock vẫn cần xác minh dữ liệu/runtime trên DB test.
- MANUAL Part/BOM (336/337) mới tạo preview và demand snapshot riêng; chưa có tồn/LOT/order/genealogy nội bộ và bị chặn tạo ProductionOrder. Cần nghiệm thu các màn dùng common demand procedures để chắc anchor MANUAL không bị hiểu là demand có thể request/issue.
- Không sửa migration 386–394, KhoCore/ReceiptComplete, QR adapter/constraint hoặc SQL nghiệp vụ; không chạy DB. Đây là rà source, không phải UAT.
## 2026-12-22 — MANUAL demand guard and production screen audit

- Added application guards: common demand detail returns explicit MANUAL unsupported status; Control Tower demand panel is empty for MANUAL anchors; request review and BUY→MAKE reclassification reject MANUAL lines after Site-scoped source checks. Existing IFS paths are unchanged.
- Added forward-only migration 402 to reject MANUAL plan inserts/updates at `FVN_ComponentRequest` and `FVN_ComponentDemandReview` SQL boundaries. Not applied to any DB.
- Audit Matrix / decisions are in `MES_PRODUCTION_PART_REVIEW.md`. No files were deleted: only FormUploadKeHoachSanXuat had no internal caller/menu, but its public form remains for compatibility. No SQL was confirmed safe to isolate.
- Standardized all four Manual BOM grids on `FvnGridLocalizer`. Source sweep of Sơ đồ chức năng, MES Control Tower, Kế hoạch sản xuất, Live Execution Console and BOM found no `MaterialLotId` SQL reference/dead view in those forms; the flow map is a canvas, not a grid.
- `FVN_PackagingSpec` defines COMPONENT/WIP/FG and its screen counts categories. Source has COMPONENT production readers but no WIP/FG spec reader in production output/execution; kept that as an explicit gap pending Site data/DB test, with no guessed packaging policy.
- Requested exact build `dotnet build .\\PCTP\\PCTP.Net10.csproj -c Release`: failed before compile because SourceLink could not write `obj-net10\\Release\\net10.0-windows\\PCTP.Net10.sourcelink.json` (Access denied), not because `PCTP.exe` was locked. Retry with `-p:EnableSourceLink=false` reached CSC but the existing ignored `obj-net10` denied writing `PCTP.dll`. Isolated `dotnet build .\\PCTP\\PCTP.Net10.csproj -c Release --no-restore -p:IntermediateOutputPath=obj-autofixcheck\\Release\\net10.0-windows\\ -p:OutDir=bin-autofixcheck\\` succeeded: 0 errors; existing MSB3539 and DX1000 warnings. SQL Server integration/UAT not run.
## 2026-12-22 — FG output handoff, quantity review, and WO label text

- Traced final operation GoodQty → output distribution → pallet/carton package → FG receipt. UI and SQL cap allocation at GoodQty, keep NG separate, compute the WIP remainder, and protect outstanding WIP from duplicate allocation. Package build creates HU/labels; FG stock changes only at receiving MOVE. No change to stock transaction boundaries.
- Added ProductionOrder.OrderNo to FG output context and package print data. Carton label shows WO beside existing Part/LOT/Qty/ContainerCode/sequence; output pallet text includes WO in product description. FVN v3 QR/LabelId and SQL/package/unique identity contracts are unchanged.
- Existing WIP carton/HU packing is a separate optional operation; it does not gate FG handoff. No site-level WIP print toggle exists. Did not add a UI-only toggle without a shared persisted config/permission contract.
- FG output packing still reads `FVN_ProductionPackSpec` / destination rules; source has no safe WIP/FG `FVN_PackagingSpec` reader. No mapping or fallback was guessed. See design and DB/UAT checklist in `MES_PRODUCTION_PART_REVIEW.md`.
- Hands-off maintained: no edit to migrations 386–394, KhoCore/ReceiptComplete, `@PalletQr`/`PalletQr`, or `UQ_FVN_HandlingUnit_Qr`. DB migration/SQL not run.
- Isolated Release build succeeded (0 errors; MSB3539 and DX1000 remain). Standard test command could not write the ignored test obj cache; isolated retry reached compile but test project has existing missing `HuDomain` compile references in `HuDomainFvnV3Tests.cs` lines 51–53, so no tests ran. No DB/print-runtime UAT.
## 2026-12-21 — Review tem FVN v3

### Lệch chuẩn đã xác nhận

- **SQL thành phẩm:** Migration `391_MES_ProductionOutputOptionalPalletSpec.sql` chọn `CARTON` khi thiếu quy cách pallet, nhưng `386_MES_ProductionOutputPackageV3AndLabelCleanup.sql` vẫn lập LabelId cho phiếu/pallet và `PackageBuild` vẫn tạo dòng pallet. `ReceiptClaim` và luồng nhận kho cũng cần QR phiếu/pallet. Vì vậy, trạng thái hiện tại chưa bảo đảm “chỉ tem thùng, không pallet giả”.
- **SQL PO linh kiện:** Migration `392_MES_ComponentPoLabelsUseUnifiedPackagingSpec.sql` đã làm `CartonsPerPallet` tùy chọn và chỉ yêu cầu `UnitsPerCarton`; không cần migration sửa riêng cho nhánh lập kế hoạch PO này.
- **In tem linh kiện:** Renderer khai báo A4 ngang, 4 cột, bề rộng cột 271 px, Detail cao 179 px và lề 19 px. Chưa có kiểm thử cho page count 15/16/17/32/33 tem và nội dung LOT/Qty/Uom từ QR.

### File code đã sửa/tạo

- `PCTP/Shared/Labels/LabelSheetPagination.cs` — helper tính số trang an toàn theo capacity.
- `PCTP/Modules/KhoLinhKien/ComponentPoLabelPrint.cs` — dùng helper pagination cho bộ tem 16 tem/trang.
- `PCTP/Modules/KhoLinhKien/ComponentPoLabelData.cs` — in Uom cạnh tổng Qty và từng dòng LOT trong HU nhiều LOT.
- `PCTP/Modules/KhoLinhKien/Reports/ComponentCartonLabelReport.Designer.cs` — hiển thị Site và LabelId trên tem; tiêu đề số lượng nêu rõ Uom.
- `PCTP/PCTP.Net10.csproj` — khai báo source mới theo cấu hình compile explicit.
- `PCTP.QC.Tests/PCTP.QC.Tests.csproj` — link source thuần cần cho kiểm thử.
- `PCTP.QC.Tests/ComponentLabelSheetTests.cs` — kiểm thử 0, lẻ dưới 16, đủ 16 và tràn nhiều trang; kiểm tra LOT/Qty/Uom.

### SQL

Phần ghi nhận ban đầu ở mục này đã được thay thế bởi cập nhật `2026-12-21 — Hoàn tất CARTON-only và nhận kho trực tiếp` bên dưới: migration 393 và các thay đổi nhận kho đã được tạo trong workspace; migration chưa được chạy trên DB.

### Validation

- `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release`: **không chạy được**, restore thất bại với `NU1301` do môi trường chặn kết nối `api.nuget.org`.
- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -m:1 /nodeReuse:false`: **thành công**, 0 lỗi; có cảnh báo MSB3539 về `BaseIntermediateOutputPath` và DX1000 license evaluation.
- Chưa có kết quả SQL Server integration hoặc kiểm thử renderer DevExpress thực tế. Pagination unit test source đã có, nhưng không chạy được do restore.

## 2026-12-21 — Hoàn tất CARTON-only và nhận kho trực tiếp

### SQL đã rà soát và điểm lệch

- Migration 386 luôn lập LabelId phiếu/pallet và PackageBuild luôn chèn pallet trước khi sinh carton.
- Migration 391 chọn CARTON khi thiếu QtyPerPallet nhưng thay NULL bằng Qty của dòng, nên PackagePlan/Build vẫn coi đó là một pallet; bảng voucher/carton và ràng buộc cũng bắt buộc PalletId.
- Các read model nhận kho nối carton qua pallet; ReceiptClaim yêu cầu QR phiếu/pallet. Vì vậy chỉ có UI chọn CARTON là chưa đủ.
- Đã thêm migration kế tiếp `393_MES_ProductionOutputCartonOnlyWithoutPallet.sql`, sau 392. Migration giữ PALLET/FULL/SINGLE và các package cũ; mode CARTON mới chỉ cấp LabelId CARTON, ghi voucher metadata không có QR/LabelId, không tạo dòng PALLET và gắn HU carton trực tiếp vào DistributionLineId. Nó bỏ marker QtyPerPallet giả do 391 lưu trên dòng CARTON hiện hữu, nhưng giữ nguyên những pallet/voucher lịch sử đã tạo.
- View in, danh sách chờ nhận, tra carton/slot và claim nhận kho được mở rộng để nhận QR CARTON FVN v3. Claim mới vẫn bắt buộc cùng UnitOfWork transaction với KhoCore MOVE và ReceiptComplete. Không chạy migration lên DB trong lượt này; triển khai cần chạy 393 sau 392 trên DB test/có quy trình migration.

### File code/SQL đã thêm hoặc sửa trong lượt này

- SQL: `SQL/FVN_PCTP/05_MES/Migrations/393_MES_ProductionOutputCartonOnlyWithoutPallet.sql`; hướng dẫn migration: `SQL/FVN_PCTP/05_MES/Migrations/README.md`.
- App: `PCTP/Modules/MesPlanning/ProductionLabels/ProductionOutputPrintData.cs`, `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs`, `PCTP/Modules/MesPlanning/ProductionOutputReceivingService.cs`, `PCTP/Modules/MesPlanning/UI/FormProductionOutputWarehouseReceiving.cs`.
- Validation source: `PCTP.QC.Tests/ProductionOutputCartonOnlyTests.cs` và cập nhật `PCTP.QC.Tests/PCTP.QC.Tests.csproj`.
- Pagination tem linh kiện 16/A4 trong phần trên được giữ nguyên.

### Offline validation và nghiệm thu thủ công

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -m:1 /nodeReuse:false`: **thành công**, 0 lỗi, 2 cảnh báo (MSB3539, DX1000).
- `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release --no-restore`: **không chạy được**, NU1301 khi truy cập `https://api.nuget.org/v3/index.json` bị môi trường chặn. Test project là `PCTP.QC.Tests`; các test nguồn cho pallet/no-pallet, thùng lẻ và 16 tem/A4 có trong repo nhưng chưa có runtime pass.
- Nghiệm thu sau khi SQL 393 được cài trên DB test: (1) có QtyPerPallet thì package/QR PALLET cũ vẫn nhận bình thường; (2) thiếu QtyPerPallet thì chỉ có CARTON LabelId/HU, không có dòng pallet; (3) thử Qty lẻ để xác nhận carton cuối mang đúng số lượng còn lại; (4) in A4 đúng 16 tem, kiểm tra 15/16/17 và từ trang 2; (5) quét trực tiếp QR thùng CARTON vào nhận kho, xác nhận MOVE/ReceiptComplete một lần, không đòi QR phiếu/pallet và không ghi MOVE trùng khi retry.

## 2026-12-21 — Dọn legacy Tem/HU ở tầng ứng dụng

### Bảng rà soát legacy

| Nhóm | Phát hiện | Xử lý |
|---|---|---|
| (a) Dọn an toàn | `FormProductionOutputDistribution.Choice.QtyPerPallet` biến NULL thành `0`, khiến model App biểu diễn thiếu pallet bằng sentinel số. | Đổi sang `int?`, giữ DBNull qua load/save; policy kiểm tra `HasValue` và mode CARTON vẫn ghi DBNull. Không còn dùng 0 làm quy cách giả. |
| (a) Dọn an toàn | `FvnLabelPrintRouter` trả nhánh `Legacy` dù chuẩn tem cấm fallback; caller PO hiện tại chỉ từ chối route đó, không in qua mẫu cũ. | Bỏ router/enum legacy, thay bằng `FvnLabelBatchValidator.DemandFvnV3`; QR lỗi, rỗng hoặc batch trộn đều bị từ chối trước khi mở report. Cập nhật unit-test source theo fail-closed. |
| (a) Dọn an toàn | API/handler nhận kho trong App tên `GetPallet...`, `ReceivePallet`, `LoadPallet`, `_palletQr` dù hỗ trợ quét trực tiếp carton. | Đổi tên sang HandlingUnit/QR ở service và UI; cập nhật source contract tests và launcher nhận kho. Transaction, KhoCore MOVE và `ReceiptComplete` không đổi. |
| (b) Giữ adapter | SQL 393 giữ tên tham số `@PalletQr`/`@VoucherOrPalletQr`; DataTable kết quả App còn cột `PalletQr`. | Giữ nguyên vì là contract với SQL/projection hiện hành và caller cũ; App truyền generic `handlingUnitQr`, QR có thể là pallet hoặc carton. Không sửa migration 393. |
| (b) Giữ adapter | `usp_FVN_Label_ResolveV1` trong inspector. | Giữ vì V1 là tên/version của resolver API, không phải QR grammar v1; đổi nhãn tab thành “Resolve Online (API)” để không gây nhầm. Parser offline vẫn chỉ chấp nhận FVN v3 và thông báo QR cũ bị từ chối. |
| (b) Giữ adapter | Migration 393 lưu bản PackagePlan/PackageBuild legacy để gọi cho PALLET/FULL/SINGLE; voucher/pallet rows lịch sử vẫn cần đọc và nhận. | Giữ nguyên để bảo toàn đơn/lô pallet cũ; nhánh CARTON mới không gọi allocator pallet và không tạo dòng pallet. |
| (c) Chờ DB/runtime | Contract cột/kết quả của migration 393, quyền SQL, trigger lifecycle và thứ tự 392 → 393 chưa được chạy trên DB test trong phiên này. | Chưa đổi SQL/view/procedure và chưa kết luận tích hợp runtime. Cần nghiệm thu DB test theo checklist dưới đây trước triển khai. |
| (c) Không đổi trong phạm vi | Layout A4 component là cấu hình 4 × 4 bắt buộc; report FVN tổng quát A5 và DevExpress/license build settings không phải legacy CARTON-only. | Giữ nguyên layout 16 tem/A4 và không sửa cấu hình DX1000/MSB3539. |

### File đã sửa/thêm

- `PCTP/Modules/MesPlanning/OutputLabelModePolicy.cs` — nhận `int?` cho QtyPerPallet.
- `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs` — giữ NULL trong model CARTON-only.
- `PCTP/Modules/MesPlanning/ProductionOutputReceivingService.cs`, `PCTP/Modules/MesPlanning/UI/FormProductionOutputWarehouseReceiving.cs`, `PCTP/Modules/NhapKho/FormNhapKhoTienTrinh.cs` — tên API/UI nhận kho tổng quát theo QR HU.
- `PCTP/Shared/Labels/FormFvnLabelInspector.cs` — làm rõ ResolveV1 là API online, không phải parser QR cũ.
- `PCTP/Shared/Labels/FvnLabelPrintRouter.cs` và test cũ được gỡ; thêm `PCTP/Shared/Labels/FvnLabelBatchValidator.cs` và `PCTP.QC.Tests/FvnLabelBatchValidatorTests.cs`.
- Cập nhật `PCTP/Modules/KhoLinhKien/ComponentPoLabelPrint.cs`, `PCTP/PCTP.Net10.csproj`, `PCTP.QC.Tests/PCTP.QC.Tests.csproj` và các source contract test nhận kho/pallet tùy chọn.
- Không sửa SQL trong lượt này; migration 392, 393 và dữ liệu pallet lịch sử giữ nguyên.

### Kiểm tra và nghiệm thu còn lại

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -m:1 /nodeReuse:false`: thành công, 0 lỗi; vẫn có MSB3539 (`BaseIntermediateOutputPath`) và DX1000 (license evaluation). Không thay đổi cấu hình hai cảnh báo này.
- `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release --no-restore -m:1 /nodeReuse:false`: chưa chạy được, NU1301 vì sandbox không truy cập `api.nuget.org:443`; test source cập nhật nhưng chưa có runtime pass.
- Nghiệm thu trên DB test: chạy migrations 392 → 393; thử PALLET cũ và CARTON-only; in 16 tem/A4 đủ trang; thử 17+ tem để xác nhận tràn trang; quét QR thùng nhận kho và xác nhận đúng MOVE/ReceiptComplete, lifecycle HU và không có bút toán trùng. Chưa chạy SQL/renderer thực tế trong lượt này.

## 2026-12-22 — Đồng bộ reader quy cách linh kiện với migration 392

### Xung đột migration/nghiệp vụ đã xử lý

- Migration 392 đã chuyển phát hành tem PO sang `MES.FVN_PackagingSpec`, nhưng các read model App cho nhận PO, kiểm tra quy cách PO, phiếu linh kiện, xử lý HU, chia LOT và top-up vẫn đọc `MES.FVN_ComponentPackSpec`. Chúng có thể hiển thị hoặc áp dụng pack qty/NCC khác với quy cách dùng để phát hành tem.
- Chuyển các reader đó sang `MES.FVN_PackagingSpec`, lọc `LabelCategory='COMPONENT'`, trạng thái active và khoảng hiệu lực. Các luồng theo PO ưu tiên quy cách đúng NCC rồi mới fallback quy cách chung; các luồng LOT không gắn PO chọn spec hiệu lực mới nhất.
- Chuyển các điểm mở form quy cách từ PO/menu sang `FormFvnPackagingSpec`, để thao tác người dùng sửa master chuẩn thay vì cập nhật bảng legacy.
- `MES.FVN_ComponentPackSpec` và importer Bravo vẫn được giữ cho import/đối chiếu dữ liệu legacy. Các reader nghiệp vụ đã rà soát không còn truy vấn trực tiếp bảng này.
- Không sửa migration 391/392/393, không thay dữ liệu pallet cũ và không đổi transaction KhoCore, ReceiptComplete, `@PalletQr` hoặc cột kết quả `PalletQr`. Không cần migration mới cho thay đổi reader App này.

### File đã sửa trong lượt này

- `PCTP/Modules/NhapKho/ComponentReceiving/ComponentReceivingQuery.cs`
- `PCTP/Modules/KhoLinhKien/ComponentPoStatus.cs`
- `PCTP/Modules/KhoLinhKien/ComponentSlipPrinter.cs`
- `PCTP/Modules/MesPlanning/HandlingUnitOperationService.cs`
- `PCTP/Modules/MesPlanning/LotAllocationService.cs`
- `PCTP/Modules/MesPlanning/UI/FormXuatLinhKienSanXuat.cs`
- `PCTP/Modules/KhoLinhKien/UI/FormComponentPurchaseOrderDetail.cs`
- `PCTP/Shell/Main_APP.Menu.cs`

### P2/rủi ro còn lại

- Migration 393 và các SQL procedure/read model chưa được thực thi trên DB test; build không xác nhận schema/runtime hoặc tính nguyên tử MOVE + ReceiptComplete.
- Chưa xác minh DB thật đã backfill đầy đủ `FVN_PackagingSpec` theo supplier/category/effective dates trước khi 392 được áp dụng.
- Snapshot PackageSpec code/version trên mọi loại HU, nghiệm thu in 16 tem/A4 và boundary API độc lập của FVN Label Service vẫn cần rà soát/kiểm thử riêng.
- Adapter `@PalletQr` và cột `PalletQr` được giữ có chủ ý cho tương thích. Không thay đổi PALLET lịch sử.

### Kết quả build/test offline

- `dotnet build --no-restore` tại root: **thất bại ở solution aggregate** vì solution tham chiếu `PCTP/PCTP.csproj` không tồn tại và `PCTP.QC.Tests` gặp `NU1301` khi truy cập NuGet offline.
- `dotnet build .\PCTP\PCTP.Net10.csproj --no-restore`: **thành công, 0 lỗi**; ghi nhận đúng hai warning chưa xử lý: `MSB3539` (`BaseIntermediateOutputPath`) và `DX1000` (DevExpress license evaluation).
- `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj --no-restore`: **không chạy được**, `NU1301` do không truy cập `api.nuget.org:443`; test project là `PCTP.QC.Tests`.

### Checklist DB test

1. Xác nhận migration ledger và dữ liệu `FVN_PackagingSpec` sau migration 392: đúng Site/PartNo/COMPONENT, NCC riêng/chung, UnitsPerCarton và khoảng hiệu lực; kiểm tra PO thiếu spec bị fail-closed.
2. Chạy 393 sau 392 trên DB cô lập; xác nhận CARTON-only tạo carton HU/LabelId, không tạo pallet giả, trong khi pallet cũ vẫn resolve/nhận bình thường.
3. Nhận kho carton QR và kiểm tra KhoCore MOVE + ReceiptComplete chỉ ghi một lần khi retry; giữ nguyên lifecycle và đối soát tồn.
4. Nghiệm thu tem 16/A4 với số lượng 15, 16, 17 và nhiều trang; kiểm tra QR, LOT, Qty/Uom.

## 2026-12-22 — Tài liệu migration và diagnostics packaging 392/393

### R4 — Hướng dẫn chuỗi và runner

- Bổ sung hướng dẫn 391/392/393, prereq, tác động marker `QtyPerPallet` tạm của 391, cutover PO sang `FVN_PackagingSpec` ở 392 và CARTON-only sau 393 vào `SQL/FVN_PCTP/05_MES/Migrations/README.md`.
- `Tools/Apply-MesMigrations.ps1` trước đây sort theo tên và không đọc migration ledger, nên có thể chạy lại 393 dù migration này tự từ chối version đã ghi nhận. Đổi sang sort numeric + suffix, bỏ file READONLY/PRECHECK, dừng khi có version trùng/không rõ và skip version đã có trong `MES.FVN_SchemaMigration`.
- `SQL/FVN_PCTP/Tools/Run-MigrationChain.ps1` đã có numeric/suffix ordering, dry-run và ledger skip cho version đơn. Sửa lỗi `LogDir` default tham chiếu `$PSScriptRoot` quá sớm làm PowerShell 5.1 dừng ở bind tham số; runner vẫn báo duplicate version để người vận hành review, không tự suy diễn thứ tự giữa các migration trùng số.
- Hai runner được lưu UTF-8 có BOM để Windows PowerShell 5.1 parse được thông báo tiếng Việt; nếu không, gọi `-File` trên file UTF-8 không BOM có thể giải mã chuỗi sai và làm parser fail.

### R1 — Bảng reader/writer legacy và phân loại

| File/Object | Cách dùng hiện tại | Phân loại / hành động |
|---|---|---|
| `ComponentPoStatus.cs` | PackQty và kiểm tra PO thiếu quy cách | Đã chuyển sang active/effective `FVN_PackagingSpec`, category COMPONENT và supplier-specific trước supplier chung. |
| `ComponentSlipPrinter.cs` | Chọn supplier fallback từ quy cách | Đã chuyển sang `FVN_PackagingSpec` hiệu lực/category COMPONENT. |
| `ComponentReceivingQuery.cs` | Hiển thị PackQty cho LOT PO | Đã chuyển sang UnitsPerCarton trong `FVN_PackagingSpec`, có filter supplier/effective dates. |
| `HandlingUnitOperationService.cs` | Quy cách đóng gói cho operation HU | Đã chuyển reader sang UnitsPerCarton hiệu lực/category COMPONENT. |
| `LotAllocationService.cs` | Chia LOT/kiểm pack qty | Đã chuyển reader sang UnitsPerCarton hiệu lực/category COMPONENT. |
| `FormXuatLinhKienSanXuat.cs` | Quy cách thùng cho luồng top-up | Đã chuyển reader sang UnitsPerCarton hiệu lực/category COMPONENT. |
| `ComponentPackSpec.cs` | CRUD/import Bravo trực tiếp trên bảng cũ | Giữ adapter/import để đối chiếu và nhập nguồn cũ; không xóa bảng hay writer. Cần chạy script reconciliation và duyệt dữ liệu DB test trước khi lập kế hoạch ngắt adapter. |

- Tạo `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/392_PackagingSpec_Reconciliation_READONLY.sql`. Script đối chiếu từng source PackSpecId với bản ghi được migration 385 tạo, gồm supplier, category, UnitsPerCarton, UOM, MaxCloseQty, CartonsPerPallet và active flag; kết quả không ghi dữ liệu.
- Reader PO ưu tiên đúng SupplierCode rồi fallback supplier chung. Các reader theo LOT không có PO context chọn spec COMPONENT active/effective mới nhất; xác nhận quy tắc này trên DB test với dữ liệu hiệu lực chồng lấn trước cutover hoàn toàn.

### R3/R5 — Post-check sau 393

- Tạo `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/393_CartonOnly_Postcheck_READONLY.sql`. Script báo trạng thái ledger và kiểm tra definition của Save/SaveWithLabels, PackagePlan/Build, print view, resolver nhận kho, slot resolver, worklist, receipt view và ReceiptClaimCartonOnly.
- Script trả các dòng vi phạm nếu CARTON còn QtyPerPallet, voucher còn QR/LabelId, có PALLET row, hoặc carton thiếu liên kết trực tiếp DistributionLine. Không sửa dữ liệu/object và không thay đổi adapter `@PalletQr`.

### File tạo/sửa trong lượt này

- Sửa `SQL/FVN_PCTP/05_MES/Migrations/README.md`.
- Sửa `SQL/FVN_PCTP/05_MES/Migrations/Tools/Apply-MesMigrations.ps1`.
- Sửa `SQL/FVN_PCTP/Tools/Run-MigrationChain.ps1`.
- Tạo `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/392_PackagingSpec_Reconciliation_READONLY.sql`.
- Tạo `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/393_CartonOnly_Postcheck_READONLY.sql`.
- Sửa `CHANGELOG_AI.md`.

### Validation và checklist DB test

- Chạy `dotnet build --no-restore` tại root: solution aggregate thất bại do `FVNMESSYS.sln` tham chiếu `PCTP/PCTP.csproj` không tồn tại và project test báo `NU1301` khi truy cập NuGet.
- Chạy `dotnet build .\PCTP\PCTP.Net10.csproj --no-restore`: thành công, 0 lỗi; vẫn có `MSB3539` (`BaseIntermediateOutputPath`) và `DX1000` (DevExpress evaluation license).
- `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj --no-restore`: chưa chạy được do `NU1301` / không truy cập `api.nuget.org:443`.
- Checklist DB test: (1) chạy reconciliation 392 read-only và xử lý mọi `MISSING_385_CONVERSION`, `FIELD_DIFFERENCE`, `SOURCE_INVALID_OR_INCOMPLETE`; (2) xem dry-run runner và xác nhận chain theo số, không dùng `-Reapply`; (3) chạy migrations 391 → 392 → 393 theo ledger/prereq; (4) chạy 393 post-check, mong đợi các result set vi phạm rỗng và checks definition đều PASS; (5) thử CARTON-only không có voucher QR/LabelId/Pallet row và pallet lịch sử vẫn resolve/nhận; (6) giữ test nhận kho trong KhoCore/ReceiptComplete nguyên trạng; (7) nghiệm thu in 16 tem/A4 và trang tràn.
- Dry-run runner đã thử không kết nối DB: `Apply-MesMigrations.ps1 -From 391 -To 393 -WhatIfOnly` liệt kê đúng 391, 392, 393; `Run-MigrationChain.ps1 -FromVersion 391 -ToVersion 393` cũng liệt kê đúng thứ tự. Không chạy `-Execute` và không chạy diagnostics trên DB trong lượt này.
- Chưa chạy migration hay diagnostics trên DB thật/test trong lượt này.

## 2026-12-22 — Sửa post-check 393 để an toàn với schema chưa đủ migration

- Nguyên nhân Msg 207: post-check cũ tham chiếu trực tiếp `PackageMode` và `DistributionLineId` trong các truy vấn CARTON cuối file, không kiểm tra cột trước khi SQL Server biên dịch truy vấn. `QtyPerPallet` cũng được dùng trực tiếp nên gặp cùng vấn đề khi schema chưa có cột.
- Đối chiếu migration 386/391/392/393: schema đích của chuỗi dùng `MES.FVN_ProductionOutputPalletVoucher.PackageMode`, `MES.FVN_ProductionOutputPalletVoucher.DistributionLineId`, `MES.FVN_ProductionOutputDistributionLine.DistributionLineId`, `MES.FVN_ProductionOutputCarton.DistributionLineId` và `QtyPerPallet` trên voucher/line. 391 làm `QtyPerPallet` nullable; 393 đặt marker CARTON về NULL và dùng liên kết carton trực tiếp qua DistributionLineId. 386 tạo/cập nhật luồng PackagePlan/PackageBuild nhưng không phải migration khai báo các cột CARTON này.
- Post-check nay in danh sách object/cột MES liên quan từ catalog trước, sau đó dùng `COL_LENGTH`/`OBJECT_ID` để chỉ biên dịch mỗi truy vấn invariant khi đủ bảng/cột; nếu thiếu thì trả trạng thái `SKIP` nêu nhóm object cần có. Các kiểm tra definition/ledger vẫn phục vụ DB đã áp dụng chuỗi.
- Phân loại nguyên nhân cần đối chiếu trên DB test: (a) ledger chưa có đủ 391 → 392 → 393 hoặc có prereq bị thiếu; (b) tên cột trong live schema khác script, cần xem danh sách catalog đầu báo cáo so với migration và ledger; (c) ledger có 393 nhưng cột/definition kỳ vọng chưa hiện diện, có thể migration dừng giữa các batch hoặc schema drift. Việc hiện tại chỉ có Msg 207 chưa đủ kết luận trường hợp nào đúng.
- Chạy lại trên DB test: trước tiên chạy `393_CartonOnly_Postcheck_READONLY.sql` bản đã sửa. Đọc inventory cột và trạng thái ledger; nếu thiếu migration thì dùng runner theo thứ tự/prerequisite từ `SQL/FVN_PCTP/05_MES/Migrations/README.md` (chuỗi liên quan 386 → 391 → 392 → 393, bảo đảm 387–390/prerequisite cũng đã có theo ledger), không ép chạy lại migration đã ghi ledger. Nếu ledger đã ghi 393 nhưng cột hoặc object thiếu, lưu output inventory, so sánh definition live với file migration và xử lý forward repair đã review trước khi post-check lại. Script diagnostics không ghi dữ liệu/schema.
- Không sửa migration 391/392/393 và không thay đổi KhoCore/ReceiptComplete. Chưa kết nối hoặc chạy lại trên DB; chưa chạy kiểm thử tự động.

## 2026-12-22 — Post-check 393 aligned to test DB Output schema evidence

- Cập nhật `393_CartonOnly_Postcheck_READONLY.sql` để nhận diện CARTON qua `MES.FVN_ProductionOutputDistributionLine.LabelMode`; bỏ điều kiện dữ liệu invariant dựa trên `PackageMode`. Các invariant về QtyPerPallet, voucher/pallet identity và carton direct relation đều có guard object/cột; schema khác hoặc thiếu cột trả `SKIP` kèm điều kiện cần thiết.
- Theo schema facts DB test được cung cấp: DistributionLine có DistributionLineId/LabelMode/QtyPerCarton/QtyPerPallet; PalletVoucher và Pallet có DistributionLineId, VoucherId/PalletId/LabelId/QtyPerPallet; Carton có CartonId/PalletId/HandlingUnitId/PlannedQty/ReceivedQty, với `PalletId NOT NULL`, và danh sách cột không có `DistributionLineId`.
- Rủi ro cần xử lý trước khi coi CARTON-only khả dụng trên DB test: nhánh 393 tạo carton standalone với `PalletId=NULL` và dựa vào `Carton.DistributionLineId`. Nếu live `PalletId` còn NOT NULL, insert standalone carton sẽ thất bại; nếu `Carton.DistributionLineId` chưa tồn tại, insert/lookup trực tiếp CARTON cũng không đáp ứng được. `DistributionLineId` trên voucher không thay thế được FK/link trực tiếp cần trên Carton cho các truy vấn migration 393. Cần xác minh lại output đầy đủ vì nội dung paste trong yêu cầu hiện là placeholder, dù các facts được nêu rõ trong phần mô tả.
- Migration 393 đã có DDL dự định thêm `Carton.DistributionLineId` nullable và alter `PalletId` nullable, nên tình trạng schema trên nếu được xác nhận có thể cho thấy batch DDL chưa chạy/đã dừng hoặc schema drift. Chưa sửa migration cũ, chưa đề xuất chạy dữ liệu repair; nếu ledger ghi 393 nhưng schema vẫn như vậy, cần so definition và trạng thái batch, rồi review forward migration bổ sung sau 393 trước khi bật nhánh CARTON-only.
- Không sửa 386/391/392/393, không chạm KhoCore/ReceiptComplete và không sửa dữ liệu DB. Chưa kết nối DB hoặc chạy SQL.

## 2026-12-22 — Chẩn đoán lỗi compile khi chạy migration 393 trên DB test

### Nguyên nhân Msg 207

- Lỗi batch đầu không chứng minh rằng DDL `ADD PackageMode` hoặc `ADD DistributionLineId` dùng sai tên cột nguồn. `PackageMode` là cột mới dự kiến trên `FVN_ProductionOutputPalletVoucher`; `DistributionLineId` là cột mới dự kiến trên `FVN_ProductionOutputCarton`. Các lệnh `ALTER TABLE ... ADD` ở dòng 31–33 và 64–65 nằm cùng batch (không có `GO`) với CHECK constraint tham chiếu cột mới ở dòng 36/50/51 và 76. SQL Server có thể compile/name-resolve toàn batch trước khi chạy ALTER, gây Msg 207 ngay cả khi ADD đứng trước trong text. Batch lỗi không áp dụng an toàn các DDL trước đó; các batch SP/view tiếp theo vì thế gặp lại cột thiếu.
- Migration 393 cũng có kiểm tra prerequisite ledger chỉ cho `MES.FVN_SchemaMigration` version 392. Nó không xác nhận riêng 391, dù 392 vốn yêu cầu 391, và prerequisite ledger không ngăn lỗi compile trong batch DDL. Schema thực tế đã biết (line có `LabelMode`, carton thiếu direct `DistributionLineId`, `PalletId NOT NULL`) làm rõ hậu quả khi DDL đầu thất bại; không phải bằng chứng độc lập rằng tên nguồn `LabelMode` sai. Chưa xác minh trực tiếp ledger MES hoặc trạng thái batch trên DB.
- Ledger `dbo.FVN_SchemaMigrations` chỉ có baseline 1 (`PCTP-BASELINE-001`) không phải ledger mà các migration 391/392/393 đọc. Cần đọc `MES.FVN_SchemaMigration` và live schema/definitions trước khi quyết định chạy tiếp; không suy trạng thái 393 từ dbo ledger.

### SP/View lỗi và quan hệ dữ liệu

- `usp_FVN_ProductionOutput_PackageBuild`: đọc `DistributionLine.LabelMode` để chọn CARTON/FULL/SINGLE; `Voucher.PackageMode` là metadata/header được 393 thêm và có thể dùng khi header tồn tại. Tạo CARTON cần voucher `DistributionLineId` và carton `DistributionLineId` trỏ line; carton có `PalletId=NULL`.
- `vw_FVN_ProductionOutputPackagePrint`: có thể tiếp tục xuất `Voucher.PackageMode` như metadata, nhưng phân loại nghiệp vụ CARTON nên đối chiếu `DistributionLine.LabelMode`; join carton trực tiếp theo `Carton.DistributionLineId=Voucher.DistributionLineId`, hoặc join pallet cho dữ liệu pallet cũ.
- `usp_FVN_ProductionOutput_PalletCartonsForReceipt` và `usp_FVN_ProductionOutput_ReceivingSlots`: nhận diện CARTON qua `DistributionLine.LabelMode` và resolve QR carton qua HU/carton nối bằng `Carton.DistributionLineId`; PALLET cũ tiếp tục qua PalletId/Pallet QR. Adapter `@PalletQr` và cột kết quả `PalletQr` được giữ nguyên.
- `usp_FVN_ProductionOutput_ReceiptClaimCartonOnly`: chọn line CARTON qua LabelMode và carton qua direct DistributionLineId với `PalletId IS NULL`; giữ nguyên transaction contract/call path.
- `usp_FVN_ProductionOutput_WarehouseWorklist` và `vw_FVN_ProductionOutputReceiptStatus`: cần join pallet carton theo PalletId cho lịch sử PALLET và direct carton theo DistributionLineId cho CARTON-only. Nếu carton chưa có DistributionLineId, join CARTON-only này không hợp lệ.
- Do vậy, sửa check/điều kiện mode sang LabelMode ở line là phù hợp với nguồn mode thực tế; `Voucher.PackageMode` vẫn là cột header dự kiến của 393, không thể thay bằng LabelMode trong mọi output mà không đổi hợp đồng header.

### Checklist chạy lại trên DB test

1. Xác nhận target DB và đọc `MES.FVN_SchemaMigration` đầy đủ: versions 390, 391, 392, 393, tên migration và thời điểm/ledger; xem riêng `dbo.FVN_SchemaMigrations` chỉ là baseline khác.
2. Đọc sys.columns, defaults, CHECK/FK/indexes và definitions live cho Voucher/Pallet/Carton/DistributionLine; xác nhận chính xác `PalletId` nullable, `Carton.DistributionLineId` tồn tại, FK/index direct-line và các dependency có thể cản ALTER. Kiểm tra các SP/View trong danh sách đã compile/đang có definition nào mang tham chiếu thiếu cột.
3. Nếu DB test sạch và 393 chưa ledgered: xác nhận chain prerequisites `386,387,388,389,390,391,392`, đặc biệt migrations 391 và 392 trong MES ledger, rồi chỉ chạy 393 một lần trên DB test cô lập. Lỗi hiện tại nằm ở cùng-batch compile DDL; không nên đơn giản chạy lại nguyên file trên cùng trạng thái nửa áp dụng.
4. Nếu 393 đã ledgered hoặc một phần DDL/procedure đã áp dụng: không chạy lại 393 (file tự THROW nếu version 393 đã ledgered). Chụp schema/definition/ledger, lập forward migration idempotent version kế tiếp còn trống (ví dụ 394) để hoàn thiện schema rồi tạo lại/cập nhật các object phụ thuộc theo thứ tự; review trước khi chạy.
5. Sau đó chạy post-check read-only và kiểm tra PALLET cũ + CARTON-only trên DB test. Không chạm KhoCore/ReceiptComplete, không đổi `@PalletQr`/`PalletQr`, không sửa dữ liệu DB bằng diagnostics.

- Không sửa migration 386/391/392/393 trong lượt này. Chưa kết nối hoặc chạy SQL trên DB.

## 2026-12-22 — Forward repair migration 394 for 393 batch compile failure

- Added `SQL/FVN_PCTP/05_MES/Migrations/394_MES_ProductionOutputCartonDirectLineSchemaRepair.sql`. It separates guarded schema DDL from dependent module batches, repairs `Voucher.PackageMode`, `Carton.DistributionLineId` and nullable `Carton.PalletId`, then ensures the direct-line FK/CHECK and filtered unique indexes. It records MES version 394 idempotently after the repair.
- Migration 394 recompiles/redefines PackageBuild, package print view, pallet/carton receipt resolver, receiving slot resolver, carton receipt claim, warehouse worklist and receipt status view. CARTON classification uses `DistributionLine.LabelMode`; direct cartons join through `Carton.DistributionLineId`; legacy pallet relations continue through `PalletId`. The package header `PackageMode` remains metadata/compatibility output. Kept `@PalletQr` and its `PalletQr` adapter; did not alter KhoCore or ReceiptComplete behavior.
- Updated migration README with the `386 → 391 → 392 → 393 → 394` sequence, 394 prerequisites, MES-ledger guidance, and instructions for clean versus partially applied 393. `dbo.FVN_SchemaMigrations` baseline is explicitly not treated as MES migration evidence.
- Do not run 394 without reviewing DB-test ledger, definitions, constraints/indexes and existing carton data. The script drops the known legacy carton parent CHECK and `UQ_FVN_OutputCarton_No` before altering PalletId, then replaces the uniqueness contract with filtered indexes. Other dependencies or data violations can still stop guarded DDL and need review. No data repair is included.
- Not executed against SQL Server; no DB data changed. No migration 386–393 or app transaction code changed.

## 2026-12-22 — Trạng thái nghiệm thu sau 394 và rà soát dashboard nhận kho

- User reported that `394_MES_ProductionOutputCartonDirectLineSchemaRepair.sql` completed without SQL errors. Actual output from `393_CartonOnly_Postcheck_READONLY.sql`, the `MES.FVN_SchemaMigration` state, and UAT results (16/A4, PALLET receipt, CARTON-only receipt, retry, dashboard) were not included in the message. Each acceptance item remains **unverified**; no PASS/FAIL/SKIP or completed UAT result is recorded.
- Rà code ứng dụng: `ProductionOutputReceivingService.cs` (nhánh chọn ReceiptClaimCartonOnly, khoảng dòng 162–166) và `FormProductionOutputWarehouseReceiving.cs` (nhãn/UI theo `PackageMode`, khoảng dòng 261) tiêu thụ alias `PackageMode` từ read model. Giữ cách đọc này vì 394 phát alias từ `DistributionLine.LabelMode`; không dùng cột này như cột vật lý trên DistributionLine.
- Cập nhật `PCTP/Modules/NhapKho/NhapKhoDashboardRepository.cs`: bỏ join bắt buộc `Carton.PalletId → Pallet → Voucher`, chuyển sang `Voucher.DistributionLineId=Receipt.DistributionLineId` để dashboard vẫn đọc được receipt CARTON-only không có pallet. `@PalletQr`/`PalletQr` adapter không đổi.
- Xử lý ledger/post-check: đọc kết quả query thật của `MES.FVN_SchemaMigration` và các result set diagnostics. Nếu có SKIP do thiếu object/cột, kiểm tra schema và chạy 394 qua runner chuẩn khi 394 chưa ledgered; nếu 394 đã ledgered thì không dùng `-Reapply`, lập forward repair version kế tiếp sau khi đối chiếu definition/schema. Nếu FAIL là invariant có dữ liệu, điều tra record cụ thể và dùng quy trình dữ liệu được duyệt; nếu chỉ fail ở static definition check, so sánh live definition với logic yêu cầu trước khi kết luận lỗi runtime.
- Dọn trailing blank ở `393_CartonOnly_Postcheck_READONLY.sql` và `05_MES/Migrations/README.md`; `git diff --check` không còn báo trailing blank. Chưa chạy post-check, build, tests hoặc nghiệm thu DB trong lượt này.

### Checklist chốt PR/merge

1. Dán output post-check đầy đủ (bao gồm mọi PASS/FAIL/SKIP và result set invariant) vào PR; xác nhận ledger `MES.FVN_SchemaMigration` có 391, 392, 393 và 394, và schema xác nhận `Carton.PalletId` nullable cùng `Carton.DistributionLineId`/FK/index.
2. Chạy post-check lại sau 394; xử lý mọi FAIL/SKIP theo ledger và schema, không ép chạy lại migration lịch sử.
3. Nghiệm thu trên DB test: in tem 16/A4; nhận kho PALLET lịch sử và CARTON-only bằng QR HU; xác nhận dashboard receipt hiển thị CARTON-only; kiểm tra idempotency/retry không tạo receipt hoặc MOVE trùng. Ghi rõ các journeys chưa chạy.
4. Xác nhận thay đổi không chạm KhoCore/ReceiptComplete, giữ `@PalletQr` và result column `PalletQr`, rồi review diff SQL/C# và `git diff --check` trước merge.

## 2026-12-22 — Hồ sơ PO linh kiện: sửa phát hành/in tem và sắp xếp tab

- Chẩn đoán blocker `Invalid column name 'PackageSpecCode'`: migration 392 đổi `usp_FVN_ComponentPoLine_LabelPlanCore` để ghi `PackageSpecCode`/`PackageSpecVersion` (snapshot từ `FVN_PackagingSpec.SpecCode/SpecVersion`) vào caller `#Plan`, nhưng caller `usp_FVN_ComponentPO_IssueLabels` từ 381/383 vẫn khai báo bảng tạm 5 cột cũ. Đây là lệch schema bảng tạm giữa hai SP, không phải thiếu cột vật lý trên `FVN_ComponentLot`/`FVN_HandlingUnit`, và không nên thay spec snapshot bằng `LabelMode`.
- Tạo forward-only idempotent `SQL/FVN_PCTP/05_MES/Migrations/395_MES_ComponentPoIssuePlanSnapshotColumns.sql`: cập nhật định nghĩa `IssueLabels` để #Plan chứa cặp snapshot spec 40 ký tự, guard prereq/definition, dừng fail-closed nếu definition live khác mẫu cũ, rồi ghi ledger MES 395. Không sửa 386–394.
- Đổi thứ tự tab Hồ sơ PO: `1. Thông tin PO` → `Tem đã phát hành` → `2. Kế hoạch nhận hàng` → `3. Nhận hàng thực tế` → `5. Số tem của PO` → `6. Vòng đời HU` → `7. Đối soát nhập kho` → `8. Lịch sử PO`. Rà soát không thấy handler dùng số `TabIndex`; cập nhật hướng dẫn cũ “tab 4” trong flow phát hành/in lại sang tên tab mới. Ba nút PHÁT HÀNH TEM HU, IN TEM HU ĐANG CHỌN và IN BỘ TEM HU GỬI NHÀ CUNG CẤP (16 TEM/A4) vẫn nằm trên trang tem.
- Tem linh kiện phát hành trong contract hiện tại là HU loại COMPONENT/CARTON; `CartonsPerPallet` optional không tạo tem pallet trong flow PO hiện tại. In bộ nhà cung cấp dùng mẫu tem carton 16/A4; không đổi hợp đồng QR/FVN Label hoặc transaction nhận kho.
- Checklist kiểm thử DB test: xác nhận migrations 392 và 395 trong `MES.FVN_SchemaMigration`; kiểm tra active/effective `FVN_PackagingSpec` theo Site/Part/Supplier/category COMPONENT và UnitsPerCarton; phát hành PO RELEASED, xác nhận QR snapshot spec, HU/LabelId và không trùng khi retry; IN TEM HU ĐANG CHỌN; in bộ 16/A4 với 1, 16, 17 và nhiều hơn 16 tem, xác nhận page count/QR/Maker/Date; xác nhận pallet label chỉ xuất hiện nếu flow/master được mở rộng có chủ đích; mở 8 tab và xác nhận hướng dẫn điều hướng theo tên mới.
- Chưa chạy SQL migration 395, build, test tự động hoặc UAT in/PO trong lượt này. Không chạm KhoCore/ReceiptComplete, không đổi `@PalletQr`/`PalletQr`.
## 2026-12-22 — Sửa giới hạn QR ComponentLot trong phát hành/in bộ tem PO linh kiện

- Truy vết thông báo `QR ComponentLot rỗng hoặc vượt giới hạn QR HU 120 ký tự.` tới `MES.usp_FVN_ComponentLot_EnsurePreIssueHU` (định nghĩa lịch sử ở migration 338, ban đầu từ 325). Trigger ComponentLot ở migration 327 gọi helper trong transaction phát hành; vì vậy LOT/HU có thể bị rollback và lưới PO vẫn 0 dòng khi bấm phát hành hoặc in bộ NCC.
- Flow `ComponentPoLabelFlow.PrintSupplierSet` gọi `IssueMissing` trước `GetLabels`/in; PO RELEASED chưa có LOT/HU vốn có thể tự cấp theo contract này, miễn có `FVN_PackagingSpec` COMPONENT hiệu lực. Nếu chưa có spec hợp lệ hoặc lỗi phát hành, không có bộ tem nào để in.
- QR v3 của Component PO có snapshot spec và dùng giới hạn chuẩn `FvnLabelCodec.MaxQrLength = 850`; migrations 375/381 đã nới cột `ComponentLot.QrPayload` và `HandlingUnit.QrPayload` tới
varchar(850)`. Gate 120 cùng biến cục bộ 500 trong helper cũ không tương thích QR v3; SpecCode dài góp phần làm QR vượt 120 nhưng không vượt contract 850.
- Tạo forward-only idempotent `396_MES_ComponentPoQrV3PreIssueWidth.sql`: yêu cầu ledger 338/381/395 và cột QR 850; cập nhật helper sang biến/guard 850, sửa thông báo lỗi và hash applock resource để tránh truncate/collision khi QR dài; fail-closed nếu helper live khác shape đã biết; ghi MES ledger 396 sau thay đổi. Không sửa migration 386–394, không đổi format QR, dữ liệu, KhoCore/ReceiptComplete, hoặc adapter `@PalletQr`/`PalletQr`.
- Cập nhật README migrations với thứ tự 395 → 396 và checklist DB test. Chưa chạy migration trên SQL Server, chưa build/test hoặc UAT trong lượt này. Sau khi deploy trên DB test, xác nhận ledger 396, phát hành PO RELEASED có COMPONENT spec hiệu lực, xác nhận LOT/HU có QR 1–850 ký tự, rồi in bộ tem 16/A4.
- 2026-12-22 — Chẩn đoán lỗi duplicate `UQ_FVN_HandlingUnit_Qr` khi in bộ tem PO linh kiện: `IssueLabels` ghi ComponentLot; trigger 327 gọi `EnsurePreIssueHU`, đã tạo HU với cùng QR; sau đó thân `IssueLabels` cũ lại INSERT HU lần hai. Đây là double-create trong cùng transaction, không phải QR v3 thiếu khóa duy nhất. `PlanLabels` chỉ trả phần tem còn thiếu; `IssueMissing` dùng kế hoạch đó, và `PrintSupplierSet` gọi IssueMissing trước khi lấy tem in.
- Tạo migration forward-only idempotent `397_MES_ComponentPoIssueAdoptsPreIssueHu.sql`: IssueLabels khóa/tìm HU theo QR chính xác, nhận HU do trigger tạo và gắn LabelId; validate nội dung HU hiện có và tránh ghi trùng HU_CREATED event. Yêu cầu ledger 395/396; retry phát hành dùng lại flow PlanLabels/IssueMissing. Giao dịch IssueLabels lỗi trước đây rollback cả insert ComponentLot lẫn HU trong trigger, nên retry sau 397 không cần xóa dữ liệu để chữa lỗi đó. Không sửa 386–394, không bỏ unique constraint, không chạm KhoCore/ReceiptComplete hoặc adapter `@PalletQr`/`PalletQr`.
- Ghi thứ tự và checklist triển khai 397 vào migration README. Chưa chạy SQL Server/UAT; cần áp dụng 397 trên DB test, xác nhận MES ledger, bấm phát hành/in 16/A4 cho PO có spec hiệu lực, kiểm tra một QR ↔ một HU/ComponentLot/LabelId và retry không sinh duplicate.
- Sửa guard trong migration 397 sau lần chạy báo Msg 67811: điều kiện xác nhận đã chèn HU content nay khớp với `WITH(UPDLOCK,HOLDLOCK)` trong block migration. Lỗi trước đó dừng trước `ALTER PROCEDURE` và ghi ledger, nên chạy lại bản 397 đã cập nhật; kiểm tra ledger 397 sau khi runner báo thành công.
- 2026-12-22 — Compact QR FVN v3 cho tem PO linh kiện: giữ tiền tố riêng `FVN3C|`, mang LabelId/Site/PartNo/LotNo/Qty/Uom cho một LOT, bỏ các tên field JSON lặp và packageSpecCode/version khỏi QR. Chỉ phát hành dạng compact cho tem COMPONENT/CARTON một LOT có snapshot quy cách; metadata quy cách vẫn nằm trong dữ liệu kế hoạch/HU. Các token không thuộc alphabet ASCII gọn hoặc tem dạng khác tiếp tục dùng JSON `FVN|...`.
- Cập nhật `FvnLabelCodec` encode/parse, `QrKindRegistry`, `WarehouseVoucherRules` và inspector; parser đọc cả compact mới lẫn JSON v3 cũ trong DB. Luồng IssueMissing → PlanLabels → IssueLabels giữ nguyên LabelId/idempotency; IssueLabels SQL nhận JSON chuẩn hóa qua `ufn_FVN_QrV3Json`. Thêm migration 398 forward-only để SQL validator nhận compact và trả normalized JSON cho validator hiện hữu. `UQ_FVN_HandlingUnit_Qr` không đổi; compact QR chứa LabelId và validator so khớp LabelId.
- Thêm coverage codec/PO issue plan/QR registry cho độ dài <=120 ký tự trong case PO đại diện và compatibility cũ. Renderer 16/A4 tiếp tục in dữ liệu từ snapshot parser, nên LabelId/LOT/Qty và mô tả Maker/Date vẫn lấy đúng nguồn; QR dự kiến giảm từ khoảng 340 xuống khoảng 100 ký tự cho dữ liệu PO mẫu. `dotnet build PCTP.Net10.csproj -c Release` PASS (MSB3539 BaseIntermediateOutputPath warning; initial full build also reported DX1000 evaluation license warning). Lệnh focused `dotnet test` đã thử nhưng project không compile do `HuDomainFvnV3Tests.cs` không resolve `HuDomain` (CS0246/CS0103); test chưa chạy. Chưa áp migration hay UAT in. Migration 398 phải chạy trước khi deploy app phát QR compact; không sửa 386–394, không chạm KhoCore/ReceiptComplete, giữ `@PalletQr`/`PalletQr`.
- 2026-12-22 — Rà lỗi `QR không phải FVN v3 mang đúng LabelId.`: message xuất phát từ 66536 trong `MES.usp_FVN_ComponentPO_IssueLabels` (381/383), không phải print renderer. C# PlanLabels giữ LabelId theo PlanKey, FvnLabelIssuer dựng QR mang snapshot ID, và TVP dùng cặp ID/QR từ cùng FvnIssuedLabel; parser/inspector xử lý cả `FVN3C|` và `FVN|` JSON cũ. Rủi ro còn lại là SQL cursor đọc expected ID và QR bằng hai truy vấn riêng trong từng iteration.
- Tạo forward-only migration 399 để reset `@Id`/`@Qr` và join `@Labels` với `FVN_LabelIdentity` theo PlanKey/Site/Category/Type trong một lần đọc, tránh giá trị stale hoặc ghép chéo khi PO có nhiều dòng. C# `ToLabelQrTable` thêm chốt decode/so sánh LabelId theo từng QR và từ chối LabelId trùng trước khi gọi IssueLabels. LabelList trả thêm `HandlingUnitLabelId`; print preparation đối chiếu cả ComponentLot/HandlingUnit LabelId với ID trong QR. Không đổi UQ_FVN_HandlingUnit_Qr, không sửa 386–394, không chạm KhoCore/ReceiptComplete hay `@PalletQr`/`PalletQr`.
- Chưa chạy SQL migration/UAT trên DB. Sau migration 399, kiểm tra ledger, chạy phát hành PO nhiều dòng rồi đối chiếu từng `PlanKey → LabelId → QR → ComponentLot.LabelId → HandlingUnit.LabelId` trước khi in 16/A4. Nếu còn 66536, lấy PlanKey và embedded QR LabelId từ row lỗi để xác định function/schema deployed có đúng 398 hay không.
- Migration 399 có probe read-only cho live `ufn_FVN_QrV3Check`: QR compact mẫu phải pass với LabelId đúng và fail với ID khác; nếu probe fail thì dừng và sửa trạng thái triển khai 398 trước khi chạy tiếp. `dotnet msbuild PCTP.Net10.csproj /t:Compile /p:Configuration=Release` PASS; build đầy đủ trước đó bị chặn ở bước copy vì app đang giữ PCTP.exe/PCTP.dll. Chưa chạy SQL migration, test suite hay UAT.

## 2026-12-22 — Chuẩn hóa menu và soạn linh kiện PART

- Nhóm lại menu Linh kiện PART theo tổng quan/điều hành, đặt hàng/nhập kho, chuẩn bị/cấp phát và truy xuất/giám sát. Giữ nguyên `Name` của các mục hiện hữu để menu profile/caller cũ tiếp tục nhận diện; Control Tower linh kiện nằm trong nhóm truy xuất/giám sát.
- Màn Soạn linh kiện FIFO dùng `FvnSiteLookupEdit` theo Site được phép của `MES.COMPONENT_ISSUE`, và `FvnPartLookupEdit` nạp danh mục IFS theo Site. Validate Site, Part, số lượng và nguồn/chứng từ trước lập kế hoạch; chặn hoàn tất khi chưa có kế hoạch hoặc Site đã lệch.
- Sơ đồ luồng linh kiện đặt bước soạn/giữ hàng theo LOT FIFO sau nhập PART, trước yêu cầu/cấp phát. View `MES.vw_FVN_ComponentTemStatus` được tạo ở migration 234 nhưng bị migration 380 dọn; bỏ phụ thuộc view ở truy vấn đếm tem của tồn PART để màn đọc không lỗi nếu view vắng mặt. Không sửa migration 386–394, không chạm KhoCore/ReceiptComplete, giữ adapter `@PalletQr`/`PalletQr`.
- Checklist build: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release`; rà menu profile cũ và điều hướng Control Tower; kiểm tra dropdown Site/Part, đổi Site, validation nguồn và luồng lập/quét/hoàn tất kế hoạch FIFO.
- Checklist DB: xác nhận Site từ `dbo.vFVN_Site` và Part từ `IFS.FVN_InventoryPart` theo Site; xác nhận `MES.vw_FVN_ComponentTemStatus` có thể thiếu mà tra tồn PART vẫn tải; kiểm tra query truy xuất tem riêng nếu cần dùng dữ liệu trạng thái HU nâng cao. Không tự áp migration trong lượt này.
- Checklist UAT: thử quyền nhiều Site/1 Site/không có Site; chọn Part thuộc Site, đổi Site sau khi chọn Part; nguồn yêu cầu sản xuất/CORQ/FIFO có và thiếu số chứng từ; lập kế hoạch đủ/thiếu tồn, quét LOT theo FIFO, hoàn tất và kiểm tra tem kết quả tiếp tục được dùng ở màn xuất. Chưa chạy build/DB/UAT.
- Kết quả build lượt này: compile phase có chạy và không báo lỗi C# trước bước đóng gói/copy, nhưng `dotnet build` không hoàn tất do app đang giữ `PCTP.dll` và `apphost.exe` trong output Release; cần đóng app rồi chạy lại lệnh build chuẩn. Chưa có xác nhận DB hoặc UAT.

## 2026-12-22 — Sửa guard compact QR sau lỗi 68011 ở migration 399

- Đối chiếu 397–399: migration 397 sửa IssueLabels HU adoption; 398 là nơi `ufn_FVN_QrV3Check` nhận `FVN3C|` và `ufn_FVN_QrV3Json` chuẩn hóa về JSON; 399 guard test cả LabelId khớp/lệch trước khi sửa procedure. Probe 399 có format hợp lệ theo parser 398 (UUID 36 ký tự, Site/Part/LOT/Qty/UOM ASCII, đủ 7 trường), nên 68011 chỉ về live validator cũ/áp dở hoặc ledger không phản ánh object thực tế, không phải mẫu test sai.
- Thêm migration forward-only 400 để re-apply nguyên định nghĩa hai hàm từ 398 khi ledger 398 đã có nhưng live functions stale; chốt marker OBJECT_DEFINITION, LabelId đúng/sai và normalized JSON trước khi ghi ledger 400. Khi 399 dừng tại 68011: chạy 400 sau 398, kiểm tra probe, rồi chạy lại 399. Không thay migration 386–394, không sửa dữ liệu QR, không đổi `UQ_FVN_HandlingUnit_Qr`, KhoCore/ReceiptComplete hoặc `@PalletQr`/`PalletQr`.
- Bổ sung hướng dẫn vào migration README cùng ba truy vấn SQL nhanh: ledger 395–399, hai OBJECT_DEFINITION, và test compact QR. Chưa chạy trên SQL Server; cần chạy trên DB test bằng runner dừng khi batch lỗi, sau đó xác nhận ledger 400/399 và thử phát hành nhiều dòng PO.
- Đính chính sau khi xem điều kiện validator live do người dùng cung cấp: probe 399 hiện tại hợp lệ ở cả LabelId length/charset, token Site/Part/LOT/UOM, QtyText `1`, và so khớp LabelId binary vì chuỗi hai phía giống hệt. Hai hàm live được mô tả không giải thích được 68011; guard gộp hai assertions nên cần lấy từng kết quả riêng, nhất là probe LabelId khác. Đã bỏ draft migration 400 re-apply 398 để tránh ghi đè định nghĩa live chưa được rà đủ; README ghi rõ chẩn đoán và SQL test riêng. Chưa sửa 399 do ba điều kiện nêu ra không cho thấy sample sai format.
- Cập nhật tiếp theo trên DB test: probe tách vế trả `(MatchingIdResult=0, DifferentIdResult=0, NormalizedJson=NULL)` dù ledger 395–399 có đủ. Điều này xác nhận live function pair không thực hiện contract compact của 398; không thể quy cho casing/field/Qty của probe đã kiểm tra. Tạo lại migration forward-only 400 để áp lại hai định nghĩa `ufn_FVN_QrV3Check`/`ufn_FVN_QrV3Json` từ 398 và chỉ ghi ledger sau khi assert `1/0/JSON non-NULL`. README có một SELECT hậu kiểm. Chưa chạy migration 400 trên DB; phải kiểm tra hậu kiểm trước khi retry PO.
- Follow-up migration 400 review: `modify_date` proved both functions were altered but returned `0/0/NULL`. Reworked the compact token checks to remove allowed hyphens before `PATINDEX`, avoiding bracket-expression range ambiguity on UUID/Part/LOT tokens. Postcheck now emits the three actual results before throwing 68105. README documents rerunning only both ALTER batches plus postcheck when ledger 400 is already present; the ledger insert remains guarded for a full-file rerun. Not yet applied or verified on SQL Server.

## 2026-12-22 — Giới hạn Part lookup soạn LOT trong kho linh kiện PART

- Datasource của `FormLotPlanPicking` query trực tiếp `IFS.FVN_InventoryPart` theo Site nhưng chưa phân loại theo PART; nhánh catch còn gọi `_part.Load(Site())` nên có thể fallback về toàn bộ danh mục IFS của Site.
- Lookup nay giới hạn theo Site và chỉ nhận Part có `MES.FVN_ComponentLot` chưa CANCELLED, `MES.FVN_ComponentPurchaseOrderLine`, hoặc có tồn/balance tại `MES.vw_FVN_LocationArea.AreaCode='PART'`. Mặc định chỉ hiện mã còn `OnHandQty > ReservedQty` tại area PART; checkbox `Hiện cả mã PART hết tồn` mở rộng sang mã component lịch sử/balance PART đã hết tồn. Tồn khả dụng và danh sách LOT vẫn tính riêng từ area PART.
- Đổi Site reset và bind lại lựa chọn Part/tồn/LOT. Nếu truy vấn datasource lỗi, lookup để trống và báo lỗi thay vì fallback về toàn bộ `IFS.FVN_InventoryPart`.
- Cần kiểm tra DB/UI: (1) cùng Site có PART còn tồn, PART hết tồn và FG/non-component để xác nhận lọc đúng; (2) bật/tắt checkbox so sánh lựa chọn với AvailableQty/AvailableLots; (3) đổi Site xác nhận Part cũ và số tồn/LOT được nạp lại, lỗi query không hiện mã toàn Site.

## 2026-12-22 — Nhận PO nhiều dòng và QR compact trên màn Kiểm kê hàng về

- Rà đường phát hành: SQL PlanLabels cấp LabelId UUID chuẩn; `FvnLabelIssuer` kiểm LabelId 26/36 ký tự trước encode; `FvnLabelCodec.Encode` tạo compact `FVN3C|LabelId|Site|PartNo|LotNo|Qty|Uom`; `ComponentPoLabelIssuePlan.ToLabelQrTable` decode lại và đối chiếu đúng LabelId trước khi gọi IssueLabels; `ComponentPoLabelData.PrepareSheet` tiếp tục đối chiếu LabelId QR với ComponentLot/HU trước khi in bộ 16/A4. Không thấy generator hiện hành có đường phát QR với LabelId 35 ký tự; LabelId 35 trong ảnh là không hợp lệ theo contract, có thể là QR cũ/hỏng hoặc chuỗi quét bị cắt.
- Màn Kiểm kê hàng về trước đây chỉ so sánh nguyên chuỗi QR với ComponentLot và báo chung “QR không thuộc yêu cầu”. Query giờ nạp thêm ComponentLot.LabelId, HU ID, HandlingUnit.LabelId và HU QR; matcher giữ exact-match tương thích cũ, đồng thời cho fallback semantic chỉ khi PO hiện tại + Site + PartNo + LOT + Qty/UOM + LabelId khớp đồng thời ở ComponentLot/HU. Receipt SP nhận canonical QrPayload đã lưu.
- Khi LabelId compact có độ dài không hợp lệ (như 35), UI báo cụ thể nguyên nhân và hướng đối chiếu/in lại. Khi QR hợp lệ nhưng lệch PO/Part/LOT/LabelId/HU, UI nêu khóa nào lệch thay vì báo chung. Không nới chuẩn LabelId, không tạo HU/stock bằng matcher.

### Decision Log

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
| --- | --- | --- | --- |
| Giữ generator PO v3 hiện tại và dựa vào chốt validate hiện có | Allocator chỉ phát UUID 36; `FvnLabelIssuer`, `ToLabelQrTable` và print-data đều fail-closed khi QR/LabelId sai. QR 35 ký tự không phải output hợp lệ của generator hiện hành | Phát hành, TVP IssueLabels, in 16/A4 | Nếu có DB cũ chứa QR không chuẩn, exact-match vẫn nhận được đúng dòng đã lưu; không chấp nhận QR khác ID. Có thể rollback UI semantic fallback riêng mà không sửa QR/DB |
| Matcher nhận PO xác minh cả identity và nội dung, rồi chuyển canonical QR DB cho receipt | DB procedure lookup theo QrPayload đã lưu; exact string scan-only có thể che lỗi/không giải thích được Part/LOT/LabelId mismatch | Form Kiểm kê hàng về, query read-only LotSql, đầu vào receipt request | Fallback chỉ áp dụng với một QR v3 decode hợp lệ và cùng PO/Site/Part/LOT/Qty/UOM/ComponentLot.LabelId/HU.LabelId. Nếu lệch thì fail-closed. Rollback bằng cách bỏ semantic fallback và giữ exact-match |
| Không sửa migration 386–394, KhoCore/ReceiptComplete, constraint QR unique hoặc adapter `@PalletQr`/`PalletQr` | Bảo toàn contract nhập kho và tương thích package/pallet đang chạy | Không thay đổi schema stock/receipt, unique key hay adapter result/parameter | Không có rollback DB mới; chỉ thay UI/query read-model |
| Giữ filter Part theo ComponentLot/PO line/PART-area và checkbox hết tồn | IFS master riêng lẻ không xác định được domain PART; checkbox phân biệt mã component lịch sử đã hết tồn với mã còn khả dụng | Soạn LOT FIFO lookup theo Site | Nếu master classification thiếu bảng trên DB, lookup báo lỗi và rỗng, không lộ toàn bộ IFS catalog; rollback query/filter UI |

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` đã chạy; C# compile không báo lỗi, nhưng build thất bại ở bước copy apphost với MSB3027/MSB3021 vì `PCTP.exe` trong `bin-net10\Release\net10.0-windows` đang được tiến trình khác sử dụng. Đóng app PCTP rồi chạy lại đúng lệnh trên để xác nhận build hoàn chỉnh. Chưa thực hiện thao tác DB có ghi; SQL/UAT checklist cho PO-2026-0101 và PO-2026-0102 còn lại.


## 2026-12-22 - Align Component Console and PO dossier responsibilities

- PO Console, PO dossier, and receiving worklist now call `FormKiemKeHangVeScan.OpenForPurchaseOrder`. The same scanner continues to own authorization, QR matching, and receipt confirmation. The PO dossier receipt tab opens that scanner and has no separate receiving write path.
- PO dossier captions now describe their task and no longer imply a missing tab 4. There is no tab 4 hidden by permission/status in that dossier. Console tabs 0/1/3/4 are permission-gated; the old PO dossier numbering was legacy caption text, not a visibility rule. Stock reconciliation is read-only because the receipt transaction already posts stock atomically.
- `FormKhoLinhKien` remains the consolidated console: PO workflow and PO label issue/print live in the PO dossier; stock/LOT/HU read from the PART-area MES ledger; transfer and demand issue go through their owning services; advanced trace goes through ProductionTrace. Changing stock Site clears stale Part/LOT filters, syncs trace Site, and reloads stock. `ComponentStockRepository` filters by Site/PART area and falls back to persisted HU/ComponentLot data when `MES.vw_FVN_ComponentTemStatus` is absent.

### Decision Log

| Decision | Reason | Scope | Risk / Rollback |
| --- | --- | --- | --- |
| Route PO receiving through one `OpenForPurchaseOrder` entry point | Prevent the three launch points from drifting; scanner remains the owner of authorization, matching, and receipt | Console, PO dossier, receiving worklist | UI navigation only; restore direct constructor calls to roll back |
| Rename dossier tabs by role and remove legacy numbers | No permission or status rule hides tab 4; legacy numbers caused a false impression of a missing page | Eight PO dossier tabs | Order and handlers are unchanged; restore captions to roll back |
| Treat Console PART stock as the inventory read source and PO dossier reconciliation as read-only | Avoid a second stock write; receipt already updates receipt and stock in one transaction | PART inventory, labels/HU, receipt and reconciliation | Missing-view fallback has less lifecycle detail; full HU lifecycle remains in the dossier |
| Clear/reload filters and sync trace Site when stock Site changes | Prevent stale Part/LOT filters or trace context from crossing Site | Console stock and trace | Resets read filters only |

### Screen / tab responsibilities

| Screen / tab | Role | Allowed actions |
| --- | --- | --- |
| Component Flow Console | PART lifecycle overview and permission-aware navigation | View flow/badges; open allowed work areas |
| Console - PO orders | PO and workflow source | Upload, validate, release, close/cancel by permission; open PO dossier |
| Console - PO receiving | Entry to the standard receipt flow | Open receiving scanner; scan/confirm by permission |
| Console - PART stock / LOT / HU | PART-area inventory read source | Filter Site/Part/LOT/slot; view labels; navigate to transfer or trace |
| Console - LOT transfer | PART location transfer | Create/confirm transfer by permission |
| Console - production demand issue | WIP demand issue | Open demand issue service by permission |
| Console - material LOT trace | Advanced trace | Query lineage and supply/production by Site and LOT |
| PO dossier - PO lines | PO snapshot | View PO identity and lines |
| PO dossier - issue/print PO labels (16/A4) | Source for PO HU issuance, packaging and supplier print | Set spec before release; issue missing HUs; print selected or supplier set |
| PO dossier - receiving plan | Per-line delivery schedule | View/edit schedule by permission |
| PO dossier - actual receipt | Receipt read model and scanner entry | Open standard scanner; confirmation occurs there |
| PO dossier - issued labels/HU count | PO HU book and print status | View counts/status; reprint selected HU |
| PO dossier - HU lifecycle | HU lineage, split and merge | View lifecycle; split/merge by permission |
| PO dossier - stock reconciliation (read-only) | Confirm receipt reached PART stock/slot | Read reconciliation only; no second stock write |
| PO dossier - PO history | PO/receipt audit | Search history |

- DB/UAT remain pending: verify permission-gated Console tabs; change Site and verify stock/trace reset; remove the optional status view and open LOT label listing; launch receiving from all three entry points and confirm the same scanner; confirm reconciliation is read-only.
- Release build reached CSC without C# errors, then failed copying apphost (MSB3027/MSB3021) because `PCTP.exe` in Release output is in use. Close PCTP and rerun the Release build command to confirm packaging.


## 2026-12-22 - Restore direct HU v3 JSON/QR inspection entry

- Git history review: the inspector was present in `FormLabelCenter` by `e07568c0 fix gg` (Dec 21). Recent code did not delete or rename it; it was nested behind `menuLabelCenter` in Shipping configuration, whose menu permission is `ADMIN.DOCUMENT_DESIGNER`. The form is an inspector/preview tool, not a free-form label-definition JSON editor. PackagingSpec remains the configuration master for PO packaging rules.
- Added `HU FVN v3 QR / JSON inspector` under PART > Trace and monitoring, mapped to the existing `REPORT.COMPONENT_TRACEABILITY` visibility permission. The existing Label Center entry remains, so old navigation still works.
- The inspector continues to decode both legacy JSON envelope `FVN|...` and compact `FVN3C|...` through `FvnLabelCodec`; its summary now shows LabelId length and accepted UUID-36 / ULID-26 formats. Added an online SQL check button that calls `MES.ufn_FVN_QrV3Check` and `MES.ufn_FVN_QrV3Json`, displaying the SQL-normalized JSON and reporting validator/schema mismatch. A truncated 35-character LabelId is rejected by the existing codec before preview or SQL validation.

### Decision Log

| Decision | Reason | Scope | Risk / Rollback |
| --- | --- | --- | --- |
| Restore the inspector as a direct PART trace menu item | The form was only reachable through Label Center, gated by document-designer permission; its core workflow is QR inspection and trace validation | PART > Trace and monitoring; existing Label Center remains | Menu visibility uses component trace permission; remove the new item/map to roll back |
| Keep JSON read-only and use the shared codec | The inspector previews a QR snapshot; editing payload JSON would create a second source of QR contract beside the codec and SQL validators | `FVN|` and `FVN3C|` inspection/preview | JSON editor remains intentionally absent; PackagingSpec continues to configure packaging rules |
| Add live SQL validation beside offline decode | Offline C# parsing and deployed SQL functions can drift; checking both UDFs exposes that difference at the UI | Inspector database connection and validator functions only | Requires migrations 398/400 deployed for compact QR; offline inspection remains available when SQL is unavailable |

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` compiled through CSC without C# errors, then failed at apphost copy with MSB3027/MSB3021 because `PCTP.exe` in Release output is held by a running process. Close PCTP and rerun the command to finish packaging. No database write is part of this UI change.


## 2026-12-22 - De-duplicate Component Console PO entry points and repair stock visibility

- Tab 0 remains the cross-PO queue/workflow surface (upload, validate/release/close/cancel); its duplicate inline lines/LOTs/events grids were removed and replaced with a route hint. Opening a row still opens its eight-page PO dossier. Tab 1 is now a navigation surface: selected PO opens the dossier directly on Actual Receipt. The receive-selected action does the same. The old PO receiving worklist stays available as a clearly named compatibility shortcut and its existing shell menu remains unchanged.
- Tabs 2/3/4 remain because they cover cross-PO/post-receipt inventory, LOT transfer, and production-demand issue. Transfer/issue call their existing stock/demand services; transfer is enabled only for a positive AVAILABLE row with a mapped SlotId. PO dossier Actual Receipt remains the single receipt scanner/write path.
- Stock blank-result review found mandatory inner joins from PART inventory balance to MaterialLot and the PCTP Slot/Rack/Warehouse hierarchy. Those joins hid valid PART balances when a MaterialLot or slot hierarchy mapping was absent. MaterialLot and slot hierarchy are now left joins; PART classification still requires the unique `MES.vw_FVN_LocationArea` AreaCode=PART mapping. Site defaults to an authorized site, is passed to the stock query, and Site changes clear Part/LOT filters and reload stock/trace. Empty-result status now names Site and points to PART-area / zero-stock / slot mapping checks.

### Decision Log

| Tab | Decision | Reason | Risk / Rollback |
| --- | --- | --- | --- |
| 0. PO queue | Keep; route selected PO to dossier | Queue/workflow and upload are cross-PO; duplicate inline line/LOT/history read models are removed; dossier owns per-PO label, schedule, receipt, HU, reconciliation and history | Existing selection/caller remains; revert caption/handler if needed |
| 1. Receiving | Redirect to selected PO dossier receipt tab; keep legacy worklist shortcut | Avoid a second PO selection/receiving route inside the console while preserving the existing shell receiving-worklist entry | The worklist still opens the same scanner; restore prior list button if users need that shortcut inside tab 1 |
| 2. PART stock/LOT/HU | Keep and make joins non-blocking | This is the cross-PO inventory read source; missing slot/MaterialLot joins should not hide a PART-area balance | Rows without a mapped slot remain viewable but cannot start transfer; restore mandatory joins to roll back |
| 3. LOT transfer | Keep | Calls `ComponentStockService.Transfer` and requires a selected AVAILABLE balance plus destination PART slot and CONFIRM permission | Slot-less rows cannot transfer; existing transfer service and idempotency remain unchanged |
| 4. Production issue | Keep | Opens `FormYeuCauVaXuatLinhKien`, the owning demand/issue service workflow with separate permissions | Existing route remains available; no stock write is moved into Console |

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` reached CSC without C# errors, then failed at apphost copy with MSB3027/MSB3021 because `PCTP.exe` in Release output is held by a running process. Close PCTP and rerun the build to confirm packaging. DB/UI validation remains pending. No migration, KhoCore/ReceiptComplete, QR uniqueness, or pallet adapter changes are in scope.
# HU v3 template registry and packaging category visibility (2026-12-22)

## Decision Log

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Giữ nguyên query theo Site và enum `COMPONENT/WIP/FG`; bổ sung đếm tổng và active/effective theo từng loại. | Query hiện không lọc `IsActive`/effective date khi liệt kê. WIP/FG trống do không có row cho Site/category (hoặc DB chưa seed), không do enum alias hay hiệu lực bị lọc. | `FormFvnPackagingSpec`; đọc `MES.FVN_PackagingSpec`. | Không seed dữ liệu nghiệp vụ giả. Nếu quyền DB thiếu, trạng thái query sẽ báo lỗi; bỏ phần summary là rollback UI-only. Giữ nguyên các dòng COMPONENT hiện hữu (880 không bị cập nhật/xóa). |
| Thêm migration 401 để đăng ký JSON tem HU theo Site/category/version, không tái dùng PackagingSpec làm template store. | PackagingSpec lưu quy cách số lượng/LOT, không phải định nghĩa JSON/phiên bản tem HU. Repo trước đó chỉ có renderer/layout tĩnh, chưa có DB registry. | Migration 401: `MES.FVN_HuLabelTemplate` và 4 SP quản lý; yêu cầu ledger 400. | Chưa seed WIP/FG/COMPONENT template; DB phải được migration trước UI. Rollback vận hành bằng deactivate template; schema migration forward-only, không drop table. |
| Draft là phiên bản có thể sửa; Active/Inactive sửa thành phiên bản mới. Chỉ một Active default theo Site/category. | Giữ lịch sử và ngăn sửa âm thầm định nghĩa đang dùng; tránh nhiều default mơ hồ. | Catalog UI/SP/index filtered unique. | Nếu phiên bản được tạo sai, deactivate và tạo version tiếp; không xóa lịch sử. |
| Giữ `QR mẫu v3` làm công cụ chẩn đoán; thêm link catalog ở inspector và màn quy cách. Validate JSON v3 offline và payload qua live SQL UDF trước preview thành công. | Mẫu `PART-SAMPLE-01` không đại diện catalog theo Site/loại; cần hai mục đích tách bạch. | Inspector, `FormFvnHuTemplateCatalog`, packaging-spec screen. | Catalog hiện lưu metadata JSON, chưa thay renderer/in tem; rollback bằng ẩn nút/menu, dữ liệu catalog vẫn giữ. |

## Implementation / validation

- Migration 401 (`SQL/FVN_PCTP/05_MES/Migrations/401_MES_FvnHuLabelTemplateCatalog.sql`, already present on this branch) is idempotent after 400. No edits to 386–394; no changes to KhoCore/ReceiptComplete, `@PalletQr`/`PalletQr`, or `UQ_FVN_HandlingUnit_Qr`.
- New: `PCTP/Shared/Labels/FormFvnHuTemplateCatalog.cs`; add/edit Draft/new version, activate, set default, deactivate, JSON/codec/live-UDF validation.
- `FormFvnPackagingSpec` reports counts by COMPONENT/WIP/FG and explicitly marks categories with no rows. No automatic seed was added because Site/Part/UOM and packaging policy are business data.
- Build command requested: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` — compilation completed but final copy failed with MSB3027/MSB3021 because the running app held `PCTP.exe` and `PCTP.dll`. The same Release build succeeded with `-p:OutDir=H:\95 - Project\09. QRcode\MESSYS\PCTP\bin-buildcheck\` (0 errors; existing MSB3539 and DevExpress DX1000 warnings). Close the running PCTP application, then rerun the exact requested command to refresh the normal output directory.
- DB/UAT: apply 401 after ledger 400; run quick checks in migration README for each Site; verify WIP/FG counts, create approved Draft definitions, validate FVN JSON and eligible COMPONENT compact QR with live UDFs, activate/default/deactivate and confirm version history. Confirm existing 880 COMPONENT rows remain unchanged.

## UX Decision Log — Interactive Component Console, Tab 1 Nhận PO (QR)

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Giữ Hồ sơ PO 8 tab là luồng chuẩn; nút chính mở đúng PO tại tab Nhận hàng. | Tab Console không được tạo đường nhận/ghi receipt thứ hai. | `FormKhoLinhKien.OpenPoDetail`, Tab 1. | Điều hướng vẫn phụ thuộc quyền/view của form Hồ sơ PO; rollback UI bằng cách bỏ card mới, không ảnh hưởng nghiệp vụ receipt. |
| Hiển thị PO đang focus ở Tab 0 cùng NCC, Site, trạng thái và badge quyền `CONFIRM`. | Cho người dùng biết rõ ngữ cảnh và quyền trước khi thao tác. | Context card Tab 1, đồng bộ theo `FocusedRowChanged`. | Context rỗng khi chưa chọn PO là trạng thái chủ ý; selection vẫn thuộc Tab 0. |
| Thêm ô nhập/quét số PO để mở trực tiếp; chỉ mở khi tìm được duy nhất một PO trong tập `ListOrders()` đã giới hạn quyền. | Tab 0 có thể chưa chọn hoặc bị ẩn theo quyền; số PO trùng giữa Site cần được xử lý tường minh. | Tab 1, tra cứu read-only `IComponentPurchaseOrderService.ListOrders`. | PO trùng yêu cầu chọn ở Tab 0; truy vấn theo service được scope hiện hữu. Có thể bỏ entry point mà không đổi luồng receipt. |
| Đưa “Mở PO đang chọn → Nhận hàng” và “In lại tem HU theo QR…” lên cụm primary; chuyển danh sách Kiểm kê hàng về thành link phụ và bỏ chữ “shortcut cũ”. | Tách hành động chính khỏi màn tra cứu, giảm ba nút rời rạc xếp dọc. | Layout Tab 1; danh sách giữ nguyên form/caller. | Link phụ tiếp tục mở cùng `FormKiemKeHangVeList`; không thay đổi menu cũ. |

Build: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` biên dịch nhưng thất bại ở bước copy `PCTP.exe` vì process PCTP đang mở (MSB3027/MSB3021); build cùng cấu hình Release với `-p:OutDir=H:\95 - Project\09. QRcode\MESSYS\PCTP\bin-buildcheck\` thành công, 0 lỗi. Đóng app rồi chạy lại lệnh chuẩn để cập nhật output mặc định. UAT: chọn PO từ Tab 0, kiểm tra card cập nhật; thử quét số PO hợp lệ/không tồn tại/trùng Site; xác nhận badge và nút theo quyền; mở Hồ sơ PO đúng tab Nhận hàng; thử in lại tem và link danh sách; resize cửa sổ để kiểm tra wrap/dock.

## Decision Log — Tab 2 Tồn kho PART / LOT / HU

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Bắt buộc chọn Site được phép (mặc định Site đang hoạt động/đầu tiên); tự nạp tồn và Part lookup lúc mở tab/đổi Site, vẫn giữ nút Tìm và thêm Xóa lọc. | Tránh mở màn hình rỗng vì Site null/toàn Site; giảm thao tác lặp và giữ quyền scope hiện có. | Tab 2 trong `FormKhoLinhKien`; `IComponentStockService`. | Nếu query Site lỗi, status bar hiện lỗi; refresh thủ công vẫn còn. |
| Part lookup đọc IFS master theo Site nhưng chỉ trả mã có inventory balance thuộc location area duy nhất `PART`. | Danh mục IFS chung có thể chứa FG/WIP; tồn hiện tại đã lọc bằng `MES.vw_FVN_LocationArea` nên dùng cùng ranh giới. | `ComponentStockRepository.ListParts` và `StockSql`. | Mã chưa có balance PART không nằm trong gợi ý; có thể gõ mã thủ công, truy vấn tồn vẫn fail-closed theo khu PART. Không gọi `MES.vw_FVN_ComponentTemStatus`. |
| Grid trả header rõ cho mã/tên/area/LOT/HU-QR/slot/tồn/UOM/ngày nhập-FIFO/trạng thái; summary hiển thị số dòng và tổng tồn. | Dữ liệu đọc trước đây có ít cột định danh ở grid và khó phân biệt HU/LOT. | Read-only SQL `StockSql`, grid Tab 2. QR hiển thị là một HU đại diện cho LOT để tránh nhân dòng/tồn. | Dòng có nhiều HU vẫn xem đầy đủ ở “Xem tem của LOT”; bỏ cột đại diện không ảnh hưởng số dư. |
| Thêm mở vòng đời HU qua inspector với QR/LabelId dòng chọn; giữ chuyển sang Tab 3 qua selected-row flow hiện hữu. | Dùng nguồn QR trong inventory row, không tạo luồng lifecycle hoặc transfer ghi dữ liệu mới. | Inspector chỉ đọc/resolve; Tab 3 điều chuyển giữ service/KhoCore hiện có. | Nếu dòng chưa có HU/QR, nút vòng đời bị khóa; điều chuyển vẫn theo quyền và available quantity. |

Build Tab 2: lệnh chuẩn `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` được chạy; compilation qua nhưng bước copy `PCTP.exe` bị khóa bởi app đang mở (MSB3027/MSB3021). Build Release trạng thái cuối sang `PCTP\bin-stock-final\` thành công, 0 lỗi (cảnh báo MSB3539 và DevExpress DX1000). Đóng PCTP rồi chạy lại lệnh chuẩn để cập nhật output mặc định. UAT: Site được chọn mặc định; đổi Site reset Part/LOT/Slot và tự nạp; Part lookup chỉ gồm PART; thử tồn 0, Enter/Tìm/Xóa lọc; kiểm tra cột và tổng; mở HU/QR; chuyển LOT sang Tab 3 và xác nhận Site/Part/LOT/Slot nguồn đúng.

## Decision Log — Tab 3 Điều chuyển LOT

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Dùng cùng `IComponentStockService.Search` để hiển thị LOT nguồn; Tab 2 chuyển dòng hiện hành vào cùng flow, Tab 3 cho tìm lại theo Site + PartNo + LOT trong khu PART. | Không tạo danh mục FG hoặc nguồn tồn thứ hai; search tiếp tục áp dụng phạm vi Site/stock service. | `FormKhoLinhKien`, Tab 3 và query stock read-only. | LOT không có balance dương/map Slot không thể chọn ghi transfer; caller Tab 2 vẫn được giữ. |
| Slot đích dùng `GetActiveSlots` theo Site, giới hạn slot active thuộc area PART và có mapping primary MES; lookup tìm theo display gồm kho/kệ/area/slot và Location. Loại Slot nguồn khỏi lựa chọn. | Đây là master/contract đang được service xác nhận trong SP transfer. | Slot lookup dùng chung `ComponentSlotLookupRepository`; thêm các cột mô tả, giữ nguyên `SlotId/SlotDisplay/LocationNo`. | Thay đổi chỉ thêm cột; callers cũ vẫn đọc cùng key. SP vẫn là chốt cuối. |
| Kiểm tra destination khác source và `0 < TransferQty <= AvailableQty` ở UI; Reason để tùy chọn. | Stored procedure 043 đã chặn source=destination và thiếu tồn; `@Reason` có default NULL, không có quy tắc bắt buộc. | Tab 3 và form/service transfer hiện hành. | DB/service vẫn validate độc lập; không đổi quy tắc nghiệp vụ Reason. |
| History tự nạp theo Site, có refresh và xem chi tiết; query trả Part description/UOM, hai Slot, reason, actor và InventoryTransactionId. | Giúp đối soát phiếu và giao dịch mà không rời tab. | `ComponentStockRepository.TransferSql`, grid history. | Read-only; giới hạn gần đây TOP 200 như hiện tại. |

Build Tab 3: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` thành công, 0 lỗi; không bị khóa EXE/DLL (cảnh báo MSB3539 và DevExpress DX1000). UAT: chuyển LOT từ Tab 2; tìm LOT trực tiếp ở Tab 3; đổi Site và xác nhận source/history/destination refresh; xác nhận FG không xuất hiện; thử chọn Slot nguồn, quantity 0/vượt available, Slot không thuộc PART hoặc chưa map; kiểm tra reason tùy chọn; refresh và mở chi tiết history.

## Decision Log — Mã hiển thị tem HU và tra cứu

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Giữ nguyên `LabelId` UUID/ULID trong QR v3, DB và luồng validate; không thay `@PalletQr`, `PalletQr` hoặc unique constraint HU. | Đây là khóa nội bộ và thành phần QR bắt buộc; thay đổi mã đọc trên giấy không cần migration. | `ComponentPoLabelData`, report tem COMPONENT_CARTON, lookup HU. | Mã hiển thị được dựng từ ContainerCode hiện có hoặc PO + TemNo; nếu dữ liệu gốc thiếu, dòng tem vẫn có UUID nội bộ nhưng cần bổ sung PO context trước khi in. |
| Tem A4 16 ô ưu tiên `Số PO | Mã thùng HU`, giữ PartNo/LOT/SL như layout, không in UUID thô ở vùng đọc chính. | Người nhận hàng tra theo PO và thùng; UUID khó đọc và vẫn tồn tại trong QR. | `ComponentCartonLabelReport`, data preparation trước in. | QR vẫn đủ LabelId để nhận hàng/đối soát; rollback chỉ cần phục hồi text binding ở report. |
| Lưới nhận hàng hiển thị thêm mã thùng HU cạnh PO/Tem; lưới tồn hiển thị ContainerCode, để LabelId thành cột kỹ thuật phụ. | Đối chiếu theo mã thùng giảm nhầm lẫn giữa PO nhiều Part/LOT. | Query nhận hàng và Tab tồn PART/HU. | Nếu ContainerCode trống ở dữ liệu cũ, vẫn còn PO + LOT + TemNo và QR/LabelId cho tra cứu kỹ thuật. |
| Inspector chấp nhận mã ContainerCode hoặc cú pháp `PO|LOT|TemNo`, rồi resolve sang QR chuẩn; LabelId vẫn được chấp nhận như cũ. | Cho phép tra cứu nhanh mà không đổi contract DB hoặc matcher. | `FormFvnLabelInspector` và SELECT read-only từ HU/PO/ComponentLot. | Mã mơ hồ bị từ chối; nếu schema database cũ thiếu cột liên kết, thao tác trả lỗi rõ và LabelId vẫn dùng được. |

Build Release được chạy sau thay đổi; kết quả và mọi khóa file được ghi ở phần tổng kết cuối phiên. UAT: in/reprint một PO nhiều Part, xác nhận từng ô có PO + ContainerCode + PartNo/LOT/SL; quét QR kiểm tra nhận hàng vẫn khớp LabelId; tìm HU bằng ContainerCode và `PO|LOT|TemNo`; kiểm tra UUID chỉ còn ở QR/chi tiết kỹ thuật.

## Decision Log — Badge tồn PART và layout Tab 1 Nhận PO

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Giữ `FVN_InventoryBalance` + `FVN_MaterialLot` làm nguồn lượng/LOT chuẩn, nhưng bỏ phụ thuộc `MaterialLotId` ở các APPLY đọc `FVN_ComponentLot` và `FVN_HandlingUnit`; nối descriptive data bằng Site + PartNo + LotNo, HU qua ComponentLotId. | Các database có thể chưa backfill/triển khai `MaterialLotId` đồng đều trên bảng phụ; những cột này chỉ phục vụ PO, ngày nhận, mã HU, không làm thay đổi số lượng tồn canonical. | `ComponentStockRepository.StockSql`, dùng bởi badge sơ đồ và lưới tồn PART. | Khóa nối vẫn gồm Site + Part + Lot, tránh trộn cùng LotNo ở Part/Site khác. Nếu cần quay lại, có thể phục hồi APPLY cũ; số dư chính không đổi. |
| Đổi Tab 1 sang các card AutoSize với hàng quick-open wrap được; đưa link danh sách Kiểm kê vào card Tra cứu cạnh hướng dẫn. | Row height cố định cắt control khi DPI/chiều cao font thay đổi; link trôi dưới cùng do chiếm một hàng riêng. | `BuildReceiptTab` trong `FormKhoLinhKien`. | Nội dung có thể chiếm thêm chiều cao ở cửa sổ thấp; tab có AutoScroll và các cụm nút chính vẫn ở trên. Rollback layout độc lập nghiệp vụ. |

Build Release: lệnh chuẩn `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` compile qua nhưng copy EXE lỗi MSB3027/MSB3021 vì PCTP.exe đang được process hiện tại sử dụng. Build lại sang `PCTP\bin-layout-check\` thành công, 0 lỗi (MSB3539 còn hiện); đóng PCTP rồi chạy lại lệnh chuẩn để cập nhật output mặc định. UAT: mở sơ đồ ở Site có PART tồn, xác nhận badge stock có số và không báo Invalid column; thử Tab 1 ở cửa sổ/DPI nhỏ và lớn, xác nhận quick-open không cắt, hai nút chính cùng card, link danh sách nằm trong Tra cứu.

## Decision Log — Tab 3 Điều chuyển LOT: schema, tiếng Việt và bố cục

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Dùng chung `ComponentStockRepository.Search` cho danh sách nguồn PART của Tab 3 và badge Console; các thuộc tính PO/HU đọc qua `ComponentLot` theo Site + PartNo + LotNo, không yêu cầu `MaterialLotId` ở các bảng phụ. Số dư và khóa điều chuyển vẫn lấy từ `FVN_InventoryBalance`/`FVN_MaterialLot` chuẩn. | Môi trường có thể còn thiếu backfill khóa trên ComponentLot/HU; dữ liệu hiển thị vẫn ghép đúng theo bộ khóa nghiệp vụ đầy đủ. | `ComponentStockFilter.StockSql`, luồng badge và Tab 3. | Nếu bảng canonical balance thiếu MaterialLotId thì ghi chuyển bị chặn bởi query/Stored Procedure hiện hành; không suy đoán khóa để ghi sổ. Rollback read-only bằng cách phục hồi các APPLY cũ. |
| Lịch sử điều chuyển dùng query chuẩn khi có MaterialLotId; nếu SQL báo 207 thì fallback sang lịch sử chỉ đọc không hiển thị LOT. | Cho phép xem phiếu cũ ở schema chưa đồng bộ mà không bỏ qua validation của thao tác ghi. | `ListTransfers` và history grid. | Dòng lịch sử fallback thiếu LOT; số phiếu, Site, Part, lượng, slot, lý do và người chuyển vẫn xem được. |
| Việt hóa caption, placeholder, cảnh báo, nút và chi tiết; giữ `_xferPartFilter` là bộ lọc text nhưng chỉ search từ tồn thuộc area PART theo Site. | Giữ nhập nhanh và không nạp danh mục FG/WIP vào luồng điều chuyển. | Tab 3, lookup Slot đích, hai GridView. | Slot lookup tiếp tục lấy master PART active theo Site và loại slot nguồn; quy tắc ghi không đổi. |
| Bật horizontal scrollbar cho lưới, wrap action bar, và bật AutoScroll cho Tab 3. | Tổng chiều rộng cột lớn hơn cửa sổ; nút/nhãn dài cần không gian co giãn. | FormKhoLinhKien Tab 3. | Cửa sổ thấp có thể cuộn dọc; thao tác chính và lịch sử vẫn giữ nguyên. |

Build Release: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` thành công, 0 lỗi; không bị khóa DLL/EXE (cảnh báo MSB3539 và DevExpress DX1000). UAT: thử Site có LOT PART còn tồn; lọc mã Part/LOT bằng Enter, xóa lọc, chọn nguồn từ Tab 2; đổi Site kiểm tra nguồn/history/Slot đích refresh; xác nhận slot nguồn bị loại, SL chuyển 0/vượt tồn bị chặn; kéo ngang cả hai lưới và xem chi tiết lịch sử.

## Decision Log — Việt hóa GridView Tab 3 qua FvnGridLocalizer

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Gắn `FvnGridLocalizer` sau khi hai GridControl nhận GridView, và gọi `Apply` sau bind/column configuration. | Hai view trước đó được tạo trước khi có GridControl; captions tự sinh/refresh có thể giữ tên field tiếng Anh. | Hai lưới LOT nguồn và lịch sử điều chuyển trong `FormKhoLinhKien`. | Caption do form đặt rõ bằng tiếng Việt được giữ nguyên; mapping chỉ tác động caption mặc định. Có thể bỏ hook riêng mà không ảnh hưởng query. |
| Thêm mapping cho các field Tab 3 còn thiếu và ẩn `MaterialLotId`, `SlotId`, `ComponentLotTransferId`, `InventoryTransactionId` khỏi cột hiển thị. | Đây là khóa nội bộ; giữ DataSource phục vụ chọn LOT/điều chuyển và xem chi tiết nhưng không chiếm vùng đọc chính. | `FvnGridLocalizer` và cấu hình hai GridView. | ID giao dịch vẫn có trong dữ liệu để đối soát kỹ thuật; không đổi contract repository. |

Build lệnh chuẩn `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` compile qua nhưng bước copy `PCTP.exe` thất bại MSB3027/MSB3021 vì app đang mở và giữ file. Cùng build Release với OutDir `PCTP\bin-grid-localizer-check\` thành công, 0 lỗi; đóng PCTP rồi chạy lại lệnh chuẩn để cập nhật output mặc định. UAT: refresh/đổi Site ở hai lưới để xác nhận caption vẫn tiếng Việt; kiểm tra các cột ID kỹ thuật bị ẩn nhưng thao tác dùng dòng nguồn và xem chi tiết lịch sử còn hoạt động.

## Decision Log — Menu công cụ QR HU FVN v3 dùng chung

| Quyết định | Lý do | Phạm vi ảnh hưởng | Rủi ro / Rollback |
|---|---|---|---|
| Chuyển `menuFvnHuQrInspector` khỏi `Linh kiện PART > Truy xuất & giám sát` sang `Cấu hình hệ thống > Công cụ MES dùng chung`. | QR HU v3 và inspector hỗ trợ COMPONENT/PART, WIP, FG, nên không thuộc riêng luồng truy xuất linh kiện. | Chỉ đổi parent node trong `Main_APP.Menu.cs`; form/handler giữ nguyên và vẫn mở một `FormFvnLabelInspector`. | Giữ nguyên tag `menuFvnHuQrInspector` để tương thích menu profile/shortcut đã lưu. Có thể chuyển node về parent cũ mà không sửa contract form. |
| Giữ quyền `REPORT.COMPONENT_TRACEABILITY` cho tag hiện tại; không đổi menu item ID. Giữ các shortcut mở inspector từ tra cứu HU và Label Center. | Đổi parent không làm mất role hiện cấp quyền, đồng thời không tạo bản form hay luồng parser mới. | `ApplyAuthorizationToNavigation`, `OpenFvnHuQrInspector`, các caller từ Label Center/tra cứu HU. | Menu vẫn bị ẩn/chặn theo đúng quyền hiện hữu; quản trị quyền riêng có thể cấp permission hiện tại cho vai trò WIP/FG cần dùng. |
| Không đổi node truy xuất LOT sản xuất và các mục MES Control Tower. | Yêu cầu chỉ chuyển công cụ kiểm tra QR dùng chung, không thay quyền hay vị trí giám sát nghiệp vụ. | `menuBcTruyXuatLinhKien`, `menuMesComponentFlow` và các Control Tower khác không đổi. | Rollback độc lập bằng cách chuyển item có cùng tag trở lại nhóm cũ. |

Build lệnh chuẩn `dotnet build .\PCTP\PCTP.Net10.csproj -c Release` compile qua nhưng copy EXE lỗi MSB3027/MSB3021 do app đang mở và giữ `PCTP.exe`. Build Release sang `PCTP\bin-menu-qr-check\` thành công, 0 lỗi (còn cảnh báo MSB3539); đóng PCTP rồi chạy lại lệnh chuẩn để cập nhật output mặc định. UAT: đăng nhập role có `REPORT.COMPONENT_TRACEABILITY`, xác nhận mục dùng chung hiển thị và mở đúng inspector; thử role không có quyền; kiểm tra profile menu đã lưu theo tag; xác nhận Truy xuất linh kiện/LOT sản xuất và Control Tower vẫn hiện/mở theo quyền cũ.

## 2026-12-22 — Fix prerequisite diagnostics for migration 402 and HuDomain test compile

- Traced Msg 68204 against migrations 183, 184, 187 and 337: the table/column names used by 402 are correct. Migration 187 creates `MES.FVN_ComponentDemandReview` and requires 183 + 184; migration 337 adds `ProductPartSource` and requires 336. The reported message combined missing object/column conditions, so it cannot identify the exact absent ledger/schema condition without DB inspection.
- Updated 402 to check ledgers 183, 184 and 187 separately, then report schema drift separately for the exact request table, review table and `ProductPartSource` column. Kept all guards fail-closed. Updated migration README with prerequisite order: 183 → 184 → 187; 336 → 337; 400 → 401 → 402. Apply only missing migrations on DB test according to its ledger.
- Fixed `HuDomainFvnV3Tests` compile input by explicitly including `PCTP/Shared/HuDomain.cs` in the test project. The namespace and test contract were correct; the source file was omitted from the test project's explicit compile list.
- Isolated Release app build: succeeded, 0 errors, 2 warnings (MSB3539 and DevExpress DX1000).
- Isolated Release test: the HuDomain missing-type error is resolved; compilation proceeds until three pre-existing errors in `ComponentTemSplitCombineRulesTests.cs` (lines 12/17/33) call nonexistent `ComponentTemSplitCombineRules.ValidateCombine`. Current production source only exposes `ValidateTopUp` for that behavior. Left the stale test/API mismatch untouched rather than add an unrelated public business API; full suite did not run. Nullable/xUnit warnings are also present.
- No SQL execution or DB UAT. Hands-off boundaries remain unchanged.

## 2026-12-22 — Repair migration 337 ProductPartSource drift

- Confirmed migration 337's exact definition: `ProductPartSource varchar(8) NOT NULL DEFAULT('IFS') WITH VALUES`, named check `CK_FVN_ProductionPlanLine_ProductPartSource` allowing only `IFS`/`MANUAL`; no index references the column.
- Added forward-only idempotent migration 403. It requires ledger 337 and the plan-line table, adds only the missing source column/default/check, validates existing definition and fails closed on incompatible type/nullability/default/check. It does not alter 337 or migration ledger and does not recreate unrelated 337 side effects.
- DB test sequence recorded: verified backup → run 403 → verify column/default/check metadata → rerun 402, using the batch-aware runner. No DB execution performed in this source workspace.
- Hands-off boundaries remain unchanged.

## 2026-12-22 — Revalidate FG OK-to-warehouse flow

- Rechecked current branch `ai/auto-fix-review`: production OK distribution remains capped by final-operation `GoodQty`; NG is separate and unallocated OK remains WIP. FG carton/pallet package creation does not post inventory; warehouse receipt remains the inventory transfer point.
- Kept WIP HU/label optional and did not add a local-only toggle. WIP/FG `FVN_PackagingSpec` reader remains a documented dependency; existing FG rule path remains in place until site data and precedence are verified.
- Preserved FVN HU v3 identity (`FVN3C|`, LabelId/QR, `@PalletQr`/`PalletQr`, and `UQ_FVN_HandlingUnit_Qr`); operator-readable WO/Part/LOT/package/count/quantity and FvnGridLocalizer coverage are documented in the review.
- Release build succeeded with isolated `obj-fg-finalcheck` and `bin-fg-finalcheck`: 0 errors, 2 existing warnings (MSB3539, DX1000). Initial attempt was blocked before MSBuild by the default dotnet sentinel location; retry with workspace-local `DOTNET_CLI_HOME` completed.
- No tests or DB UAT run. No changes to migrations 386–394, KhoCore, or ReceiptComplete.

## 2026-12-22 — Autonomous end-to-end PART to customer delivery review

- Added the end-to-end audit matrix and Autonomous Decision Log ADL-01…ADL-05 to `MES_PRODUCTION_PART_REVIEW.md`, covering BOM/plan, MANUAL guards 337/402/403, PART→WIP issue, OK/NG/WIP output, HU v3 FG receipt, CORQ/customer dispatch and controlled cleanup.
- Kept the documented source boundary between MES FG receipt and customer dispatch: dispatch paths are Site/LOT/quantity/document scoped, and source does not prove every legacy CORQ channel is package-pallet HU linked. No guessed FK or mandatory scan rule was added.
- Kept public/legacy compatibility shims and historical SQL because absence of an in-repo caller does not prove absence of external callers or deployed DB dependencies.
- No application code or migrations changed in this audit pass; 337 and 386–394 remain untouched. 402/403 were read only; no SQL was executed.
- Isolated Release app build succeeded with `obj-e2e-review`/`bin-e2e-review`: 0 errors, 2 warnings (MSB3539, DX1000), no DLL/EXE lock.
- `dotnet test ... --no-restore` stopped before compile with NU1301 because `api.nuget.org` socket access is blocked by the environment; no test result is claimed. `git diff --check` passed.

## 2026-12-22 — Complete production/delivery review, tests, and MANUAL transition guard

- User confirmed migrations 403 and 402 completed on DB test. No DB connection/metadata was available here; production deployment is not claimed.
- Added forward-only idempotent migration 404 after finding the remaining source-transition gap: 337 validates the plan Part/source, while 402 guards writes to request/review rows but neither protects changing an IFS plan line to MANUAL while common rows are attached. 404 fails closed on existing violations and blocks that transition; it does not rewrite rows or modify 337/402.
- Updated the migration README and added migration contract tests for 402/403/404. Added tests verifying FG print data includes WO while preserving the original QR, and repaired stale component carton tests to exercise the current `CartonMergeRules.CheckTopUp` API instead of removed `ValidateCombine`.
- Added ADL-06/07 with evidence, rejected choices, reason, risk and rollback to `MES_PRODUCTION_PART_REVIEW.md`. No code touches to KhoCore/ReceiptComplete or migrations 337/386–394; no WIP/FG PackagingSpec reader guessed.
- Corrected stale test-project references to removed `ComponentPalletLabel.cs`; tests now assert the migration 320 pallet stop and current `ComponentPoLabelPrint.cs` route. Added ADL-08.
- Standard test restore hit NU1301 due blocked NuGet. Cache-only restore succeeded; QC test project compiled. Runtime test attempt aborted because testhost was omitted from isolated output; manually staging the cached host then timed out at vstest-to-testhost connection (90 seconds). No tests are claimed as executed/passing; no assertion failures were produced.
- Final app isolated Release build (`obj-e2e-final`/`bin-e2e-final`) succeeded, 0 errors, 2 warnings MSB3539/DX1000, no DLL/EXE lock. `git diff --check` passed. Migration 404 was not executed; take a verified backup and apply after 402 on DB test, then validate trigger behavior.

## 2026-12-22 — Control Tower stage/KPI alignment and pre-FIRM guidance

- Root cause: migration 047 can label a non-FIRM plan `COMPONENTS` based on workflow code; UI KPI 02 counted only rows with an existing demand, so the grid row was present while the card showed zero. KPI 01 only counted SQL rows already marked `PLAN`. KPI 03 subcounts also described orders globally instead of rows in stage 03.
- Added `ProductionFlowStageSummary` to normalize non-FIRM rows to stage 01 and count stage totals from the same DataTable used by the grid. KPI 02 now counts all stage-02 rows and separates ready/short/no-demand; stage 03 subtext is limited to stage-03 rows.
- Clarified the normal-mode button as `ĐIỀU HÀNH DÒNG` (the selection dialog keeps `CHỌN DÒNG FIRM`) and added a permission-aware instruction to open `KẾ HOẠCH` and have an authorized user confirm FIRM before refreshing for Demand. Control Tower remains read-only.
- Added isolated stage normalization/counter tests. Recorded ADL-09 in `MES_PRODUCTION_PART_REVIEW.md`. No migration, KhoCore/ReceiptComplete, QR/LabelId, or 402/403/404 guard was changed.
- Validation: isolated Release app build succeeded with 0 errors (MSB3539 and DX1000 warnings); focused test project compiled, but VSTest aborted before executing assertions because `vstest.console` could not connect to the testhost after 90 seconds. `git diff --check` passed. No app EXE/DLL lock occurred.

## 2026-12-22 — Help route catalog, searchable viewer, and real UI capture

- Reworked F1/help resolution to prefer explicit HelpKey/RouteKey/ContextId, then map MES production, PART, planning, execution, FG, WMS stock/locations, delivery/CORQ, reports, quality and QR forms. Unknown or invalid keys now emit Trace warnings and open `Help.NotMapped`, not Dashboard. Corrected WmsControlCenterBar's stale `MES Dashboard` key.
- Added Vietnamese business topics and subsystem grouping/search. Replaced object-bound ListBox rendering (which showed `PCTP.Shell.Help.WmsHelpTopic`) with explicit display strings. Removed the external WebView2/Mermaid runtime dependency after the real viewer showed a blocking missing-runtime dialog; screenshot area and article text resize natively.
- Added form→key/topic map, standardized short help articles, capture status and two PrintWindow scripts/tools. Real PNG captures: `help-viewer.png` (actual viewer) and `login-gate.png` (actual app login). Main MES/WMS operational screenshots remain marked pending because this Windows session has no DB-test credentials and the app stops at login; no blank or fabricated operational screenshots were added.
- Added mapping/title/image-reference contract tests. No business workflow, migration 337/386–394/402–404, KhoCore/ReceiptComplete, QR or LabelId changes.
- Final verification after the latest resolver aliases: isolated Release app build succeeded (0 errors; MSB3539 warning), and QC test project build succeeded (0 warnings, 0 errors). Focused VSTest runtime previously failed to connect to testhost after 90 seconds, so test execution remains unverified. `git diff --check` passed; generated isolated bin/obj and `.dotnet-cli-help` outputs are excluded from git.

## 2026-12-22 — Menu-wide Help and static contract audit

- Added HelpKey groups `MES.MasterData`, `System.Configuration`, and `PCTP.AI`; added source-based aliases for shell flow/runtime screens and the listed master, warehouse, delivery, QC, system and AI form routes. `Help.NotMapped` remains a safe banner only and is excluded from the tree.
- Added offline HelpCapture `--capture-help-all`, produced all 28 HelpKey PNGs, copied them to isolated `HelpAssets`, and recorded 28 manifest entries with `skipped: []`. Capture kind is explicitly `FormWmsHelp topic view`, not an operational business-form screenshot.
- Added focused contract checks for form routes, topic/manifest/PNG coverage and every Help Markdown image reference. Added three help articles and `MENU_AUDIT_OVERNIGHT.md` with one checkpoint row per requested menu item and SQL/runtime WARN boundaries.
- No SQL/migration, secret/config, KhoCore/ReceiptComplete, QR/LabelId, or 402–404 guard changes. DB-dependent menu behavior is marked WARN because no isolated DB fixture was available.
- Validation: isolated app Release (`bin-menuaudit-final`) 0 errors (MSB3539/DX1000 warnings); HelpCapture Release build 0 errors/0 warnings; QC test project compile 0 errors (20 existing warnings). Offline capture completed 28/28, 0 skipped; `-CheckCoverage` passed. Focused VSTest with a 30s hang watchdog produced no test output after discovery and was stopped at ~40s; runtime remains BLOCKED, no tests claimed passing. `git diff --check` passed.
## 2026-12-24 — Keep 120-character legacy HU QR caller boundary

- Audited eight logical operations and nine guard call expressions across PART issue, WIP consume, voucher and NG-return services. Kept `LegacySqlHuQrParameterGuard.MaxLength=120` and corrected its error text to describe the current boundary without implying a pending widening patch.
- Compared source signatures from migrations 186/192/196/310 with migration 377: 377 widens matching SQL QR parameters to 850, a safe SQL superset for C# callers capped at 120. No forward migration is needed; prior proposal P-001 is marked superseded. The SQL verifier remains SELECT-only and checks deployed SQL signature widths.
- Recorded the v3 tradeoff: 270–315-character payloads are rejected by these legacy operations. Compact QR is not guaranteed to fit all supported field values; LabelId is not accepted by current operation SPs and would need a separate guarded SQL contract. No QR/LabelId, `@PalletQr`/`PalletQr`, `UQ_FVN_HandlingUnit_Qr`, 337/386–394/402–404, KhoCore or ReceiptComplete changes; no DB writes.
- Updated `MENU_AUDIT_OVERNIGHT.md`, `MES_PRODUCTION_PART_REVIEW.md` and `docs/sql-audit/PATCH_PROPOSALS.md` with the decision and evidence.

\r\n
## 2026-12-25 — MES Control Tower department/line filters and grouping

- Added cascading Department and Production Line filters to the production Control Tower. Department/line values come from the existing scoped dashboard projection; selected values are passed to SQL and NULL/empty preserve the old result. Five stage KPIs recalculate from the selected Site/date/department/line dataset.
- Added default Department → Production Line grouping, a visible group panel for user-managed grouping, and per-group order count plus OK/NG quantity summaries. Grid continues to use `FvnGridLocalizer`.
- Flattened the filter bar into Site → Department → Line → From → To → Refresh order. “All” is resolved from selected index with nested binding suppression; Site changes preserve a department/line only when valid for the new Site. Default date bounds are blank so older plans remain visible. The legacy four-parameter SP call is retained when both new filters are All.
- Source audit: `dbo.FVN_ProductionDepartment` and `dbo.FVN_ProductionLine` are masters; active `MES.FVN_ProductionLotCodeMap` maps plan-line production line to DepartmentCode; `MES.FVN_ProductionDepartmentRelation` controls related-department visibility. No missing mapping column/table found. Added forward-only 406 for optional dashboard parameters; deploy it before the new app build.
- Decision: “Chỉ việc của tôi” stays a local actionability filter and does not redefine department ownership or the five KPI totals. No change to permissions, 337/386–394/402–404, KhoCore/ReceiptComplete, QR/LabelId, or live DB.
- Follow-up: Department/Line lookups now query active site mappings directly (`MES.FVN_ProductionLotCodeMap` joined to active IFS and dbo line/department masters), instead of deriving options from current plan rows. This allows configured options to show when no plan row currently matches. The read-only lookup applies the same department authorization scope; no migration or permission expansion was added. Empty results mean there is no complete active mapping for that Site/scope, which requires isolated DB data to distinguish.
- Extended the same scoped cascade to `FormDieuHanhSanXuat` → `LỆNH & DANH SÁCH FIRM`: Site/Department/Line filters, nested bind suppression, visible-grid/footer filtering, and optional Department → Line grouping with `FvnGridLocalizer`. Existing scoped dashboard load, FIRM-only and non-related-department guards remain. `ProductionLineCode` such as IFS `FACE_ASSY` maps through `MES.FVN_ProductionLotCodeMap` to the 3-character dbo LOT `LineCode`; equality between those codes is not assumed. No SQL or DB change.
