# CHANGELOG_AI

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
