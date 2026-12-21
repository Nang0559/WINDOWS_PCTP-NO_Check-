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
