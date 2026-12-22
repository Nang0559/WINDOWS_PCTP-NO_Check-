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
