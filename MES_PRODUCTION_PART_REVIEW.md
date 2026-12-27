# Rà soát Sản xuất MES khớp với Linh kiện PART

Ngày rà soát: 2026-12-22  
Phạm vi: đọc code và migration trong workspace; không kết nối/chạy SQL trên database.

## Ranh giới đã giữ

- Không sửa migration 386–394.
- Không thay đổi KhoCore, `ReceiptComplete`, transaction nhận kho, adapter `@PalletQr`/`PalletQr` hoặc `UQ_FVN_HandlingUnit_Qr`.
- Không sửa artifact build đang bị `.gitignore` bỏ qua.
- Rà soát này không xác nhận migration hay dữ liệu đã triển khai trên DB test/production.

## Luồng IFS đang vận hành

| Chặng | Nguồn/đường xử lý | Kết luận |
|---|---|---|
| BOM → kế hoạch | Kế hoạch nhập từ IFS; `ProductionPlanService` và `MES.usp_FVN_ProductionPlan_ImportRow` xác nhận Part/UOM và Part thuộc line. FIRM gọi demand generator theo BOM hiệu lực (038). | Phù hợp với luồng IFS hiện hữu; kế hoạch không tự tạo dòng BOM từ UI. Cần DB test xác nhận BOM hiệu lực/alternative và dữ liệu line đã đồng bộ. |
| Demand → yêu cầu linh kiện | `ComponentDemandRepository`/`ComponentRequestRepository` gọi `GenerateComponentDemandV2`, `ComponentDemand_ListV2`, `ComponentRequest_Create`. Migration 184 trừ tồn WIP khi tính thiếu; demand có PART availability để tham khảo, không tự trừ tồn PART. | Đúng hướng cấp bù PART → WIP. Cần xác nhận các số liệu on-hand/reserved/issued/request-open khớp trên DB test. |
| Yêu cầu → xuất kho/HU | UI gọi dịch vụ demand/request; cấp kho lấy LOT PART, quét QR, kiểm Site/Part/qty/slot; HU lifecycle và posting thuộc service/procedure hiện hữu. | Giữ một đường ghi kho. Không đưa posting vào Control Tower hoặc form rà soát. |
| Quy cách đóng gói | Các reader nghiệp vụ PART đã chuyển sang `MES.FVN_PackagingSpec`, category COMPONENT, active/effective và supplier-specific trước generic khi có PO. | Khớp phần PART đã chốt. Không tìm thấy bằng chứng từ source để kết luận WIP/FG đã có spec hợp lệ; cần kiểm tra dữ liệu theo Site trên DB test. |

## MANUAL Part/BOM: giới hạn có chủ ý

Migration 336 quản lý Part/BOM nội bộ và preview; migration 337 nối MANUAL vào import kế hoạch/FIRM để lưu demand snapshot đa cấp riêng. Snapshot có common `FVN_ComponentDemandHeader` làm anchor, còn dòng chi tiết nằm trong `FVN_ManualComponentDemandLine`/`Expansion`; nó không phát sinh LOT hoặc tồn kho PART/WIP. Migration 337 chặn tạo ProductionOrder MANUAL vì order/material, stock và genealogy hiện vẫn dựa trên IFS.

Đây là ranh giới fail-closed đã ghi ngay trong migration, không phải đường cấp linh kiện hoàn chỉnh. Các màn hình/dịch vụ dùng common demand procedures cần được xác nhận không trình bày MANUAL anchor như demand có thể request/issue: `ProductionFlowRepository.GetComponentDemandLines`, `ComponentDemandRepository.GetDemandLines`, `ComponentRequest_Create`, demand review/reclassify và các views/dashboard liên quan. Source cho thấy repository gọi procedure chung; chưa thể kết luận kết quả khi chạy DB vì cần đọc định nghĩa runtime đầy đủ và thử trên DB test.

Không mở MANUAL cho request/issue chỉ bằng cách thêm dòng vào bảng common: cần thiết kế rõ identity Part, tồn PART/WIP, HU/QR, transaction/idempotency, genealogy, order/material/routing và rollback/reconciliation. Đây là hạng mục integration riêng sau rà soát.

## Việc cần nghiệm thu trên DB test

1. Kiểm tra ledger và dữ liệu master `FVN_PackagingSpec` theo Site, category COMPONENT/WIP/FG, Part, UOM, supplier và hiệu lực; chỉ duyệt spec thật, không seed giả.
2. Với kế hoạch IFS đại diện, đối chiếu BOM/revision/alternative, demand snapshot, tồn PART, tồn WIP, đã issue, yêu cầu còn mở và số lượng được request.
3. Thực hiện request/issue theo luồng chuẩn, xác nhận QR/HU, Site/Part/LOT/slot và idempotency; đối chiếu PART giảm và WIP tăng đúng một lần. Không sửa hoặc thay thế transaction đang sở hữu thao tác này.
4. Với kế hoạch MANUAL, xác nhận UI/dashboard không đưa demand anchor vào thao tác request/issue hoặc tạo lệnh sản xuất; BOM preview/snapshot phải giữ đúng revision, UOM, hệ số hao hụt và nhánh VIRTUAL/MAKE/BUY/NO_TRACK.
5. Chỉ sau khi có bằng chứng DB test mới chốt phần WIP/FG packaging và đề xuất integration MANUAL riêng.

## Kết luận lượt này

Source hiện thể hiện hai phạm vi khác nhau: IFS là luồng Sản xuất có request/issue nối với tồn PART; MANUAL mới dừng ở BOM và demand snapshot, bị chặn trước production order/stock. Những gì xác nhận được ở source giữ đúng hands-off. Không có sửa code/SQL nghiệp vụ trong lượt rà soát vì các điểm cần chốt còn phụ thuộc schema/runtime/data DB và việc mở MANUAL sẽ vượt qua chủ đích migration 337.

## Audit Matrix — source sweep

| Item / nhóm file | Trạng thái | Caller / bằng chứng | Quyết định |
|---|---|---|---|
| `PCTP/Modules/MesPlanning/ProductionPlan*`, `ProductionExecution*`, `ProductionFlow*`, `ComponentDemand*`, `ComponentRequest*`, `WarehouseVoucher*`, `HandlingUnit*` (`.cs`) | KEEP | Được compose bởi `MesWorkflowComposition`/`MesProductionFlowComposition`, form và service hiện hành; chứa import, workflow, request, QR HU v3 và posting adapter. | Không dọn chỉ vì tên cũ; giữ contract IFS. Thêm guard MANUAL ở đường đọc/review common. |
| `PCTP/Modules/MesPlanning/UI/FormUploadKeHoachSanXuat.cs` | KEEP (compatibility) | Không có `new FormUploadKeHoachSanXuat` caller và README ghi menu đã chuyển sang `ProductionPlanUploadFlow`, nhưng public form vẫn compile vào app, có constructor/service contract dùng được. | Chưa xóa/cô lập vì public entry có thể được gọi ngoài repo; đánh dấu legacy trong audit, giữ tương thích ngược. |
| `PCTP/Modules/MesBom/FormManualBomManagement.cs`, `FormProductStructureGraphic.cs`, `BomWhereUsedQuery.cs` | KEEP | Manual BOM menu/form; stored procedures 336/337 và query where-used có caller. | Giữ phần authoring/preview/snapshot MANUAL; không mở inventory/order path. Đã gắn FvnGridLocalizer vào các grid BOM. |
| Migrations `336_MES_ManualPartAndBom.sql`, `337A_MES_ManualProductionPlanningDemand.sql` | KEEP | Tạo schema/endpoint đang được BOM MANUAL screen và production plan import/FIRM dùng. | Không rewrite migration lịch sử; 337 chặn ProductionOrder MANUAL theo đúng phase boundary. |
| `183_MES_ComponentRequest.sql`, `184_MES_ComponentRequestNetAgainstWip.sql`, `187_MES_ComponentDemandReviewAndTrackingPolicy.sql`, `195_MES_ComponentDemandReclassify.sql`, `196_MES_WarehouseComponentVoucher.sql` | KEEP | Caller trong ComponentRequest/ComponentDemand service, Control Tower và warehouse voucher forms. | Không deprecate IFS paths; migration 402 thêm SQL fail-closed trigger tại request/review header. |
| Migration `386–394` | KEEP / HANDS-OFF | Label/HU/receiving contracts; handover cấm sửa. | Không sửa hoặc dùng làm nơi chèn hotfix. |
| SQL production migration 047/049/082/173/216/217/250–259/333–337 và `Migrations/README.md` | KEEP | Dashboard, plan validation, execution/output and MANUAL authoring/runtime references. | Chưa thấy bằng chứng để xóa/cô lập; verify deployed ledger trên DB test trước khi dọn historical SQL. |
| `SQL/FVN_PCTP/05_MES/SourceReview/*`, `Repair/*`, `Ops/*`, `Db57/*`, `Diagnostics/*`, `LegacyCandidates/*`, rollback scripts | KEEP (operator/reference) | Không phải migration chain; có loại read-only, repair hoặc target-specific. Caller không nhất thiết là C# app. | Không xóa khi chưa xác nhận target DB/incident/history; luôn chạy theo README và phạm vi riêng. |
| Migrations `402_MES_ManualDemandRequestIssueGuards.sql`, `403_MES_RepairProductionPlanProductPartSourceDrift.sql` | UPDATE | 402 guards common request/review; 403 repairs only ProductPartSource drift. | User reports both completed on DB test; no production DB claim. Keep 337 untouched. |

**DEPRECATE_OR_REMOVE:** chưa xóa file nào. `FormUploadKeHoachSanXuat.cs` là ứng viên deprecate về UI vì không có caller/menu nội bộ, nhưng vẫn giữ do public constructor và yêu cầu tương thích ngược. Không phát hiện một `.sql` hoặc `.cs` nào đủ bằng chứng vừa không còn caller vừa an toàn để cô lập mà không ảnh hưởng lịch sử/DB runtime.

## Quyết định cập nhật — 2026-12-22

1. Common demand detail và Control Tower demand panel không hiển thị MANUAL anchor như common demand; application service chặn detail, review và reclassify, có Site scope trên source check. IFS behavior tiếp tục đi qua procedures hiện hành.
2. Migration mới 402 dùng trigger trên `FVN_ComponentRequest` và `FVN_ComponentDemandReview` làm lớp bảo vệ SQL cho cả caller ngoài app. Triggers từ chối insert/update của MANUAL; không chỉnh migrations 183/184/187/337.
3. BOM MANUAL giữ đường xem riêng `FVN_ManualComponentDemandLine`; không xóa dữ liệu hay public legacy form.
4. `FvnGridLocalizer` được gắn vào bốn grid BOM MANUAL; các grid trong Control Tower, Kế hoạch và Live Execution đã gắn. Sơ đồ chức năng dùng flow canvas, không có query `MaterialLotId` hoặc GridView cần localize. Rà source năm màn không thấy truy vấn `MaterialLotId`/dead view trong code form.
5. Đối chiếu spec: COMPONENT có reader nghiệp vụ; `FVN_PackagingSpec` schema/UI hỗ trợ COMPONENT/WIP/FG, nhưng source production không có reader WIP/FG tương ứng. Migration 391/production-output paths và HU template catalog là các contract riêng; không suy diễn template JSON thành quy cách số lượng. Không seed spec hoặc sửa output SQL trong lượt này. DB test phải chạy summary query ở migrations README cho từng Site; nếu WIP/FG count thiếu, quyết định nghiệp vụ rồi mới nối reader.

### Files changed / validation

- App: `ComponentDemandRepository.cs`, `ComponentDemandService.cs`, `ComponentRequestRepository.cs`, `ComponentRequestService.cs`, `ProductionFlowRepository.cs`, `ProductionFlowService.cs`, `IComponentDemandRepository.cs`, `IProductionFlowRepository.cs`, `FormManualBomManagement.cs`.
- SQL/docs: migration 402 and `SQL/FVN_PCTP/05_MES/Migrations/README.md`.
- Exact requested build failed at SourceLink write (Access denied), not PCTP.exe lock; isolated no-restore build to `PCTP/bin-autofixcheck/` succeeded with 0 errors and the existing MSB3539/DX1000 warnings. This is historical validation; user later reported 402/403 completed on DB test. Production deployment is not claimed.
## Luồng chốt OK → giao kho FG và số lượng — 2026-12-22

### Hiện trạng đã xác nhận từ source

- `FormDieuHanhSanXuat.CompleteOperationClick` nhập `GoodQty` và gọi execution service/SQL. Màn phân chia FG chỉ mở từ lần hoàn thành cuối; `ProductionOutputRepository.GetContext` lấy GoodQty của execution đó, NG cộng riêng theo LOT, và plan difference là đối soát cấp lệnh. NG không được cộng vào Qty OK.
- `FormProductionOutputDistribution.AddLine` chặn tổng Qty phân chia ở UI. SQL `ProductionOutputDistribution_Save` là chốt cuối: `SUM(line.Qty) <= final execution GoodQty`, `WipRemainderQty = GoodQty - AllocatedQty`, và kiểm tra free WIP sau khi trừ các output đang giữ. Dòng không phân chia là phần để ở WIP; NG là trường riêng.
- Packing rule hiện lấy từ destination rule rồi fallback `MES.FVN_ProductionPackSpec`, không phải `MES.FVN_PackagingSpec`. Có `QtyPerPallet` thì FULL tạo nhiều pallet với thùng con; thùng cuối/pallet cuối có thể lẻ. SINGLE tạo một pallet; CARTON khi thiếu pallet rule tạo thùng độc lập không pallet theo nhánh hậu 393. `PackageBuild` có idempotency theo distribution line và QR/LabelId được cấp trước qua PackagePlan.
- FG carton và pallet dùng Category FG, FVN v3 issuer/LabelId; nhập kho cho phép scan pallet hoặc carton trực tiếp và nhận HU cartons. Package handover/print không tự cộng FG inventory. Nhập kho mới MOVE từ WIP sang FG; ledger là nguồn tồn FG.
- Không thấy cách đếm trùng tồn trong source flow: `AllocatedQty` là số giữ để giao, không phải một bút toán tồn riêng; package build chỉ tạo HU/metadata. Kho chờ nhập tính outstanding theo `Qty - ReceivedQty`; pending WIP được hold để ngăn dùng trùng. Receipt giảm WIP và tăng FG theo transaction hiện có. `WipRemainderQty` là snapshot của phân chia, không được cộng thêm vào tồn.

### Thay đổi an toàn đã triển khai

- Thêm `OrderNo` vào context lần hoàn thành và join output package line; tem FG thùng nay in thêm mã lệnh SX (WO). Phiếu pallet nối OrderNo vào tên hàng để người nhận đối soát. Mã dễ đọc `ContainerCode`, Part, LOT, số pallet/thùng và Qty tiếp tục hiển thị. QR, LabelId, PackagePlan/Build, key/idempotency và DB uniqueness không đổi.
- Grid của màn phân chia đã dùng `FvnGridLocalizer`; màn nhập kho FG và execution picker cũng đang dùng localizer. Không thêm reader `MaterialLotId` mới.

### WIP label và unified packaging spec — quyết định

- WIP HU/tem không phải prerequisite của giao FG: phần `GoodQty` giữ WIP vẫn được ghi trong LOT/balance, và output FG phân bổ theo execution/LOT. Màn `FormHandlingUnitPacking` hiện cho đóng HU/QR WIP riêng theo quyền; không có cấu hình bật/tắt site-level được persist. Không thêm checkbox chỉ ở client vì nó sẽ không phải cấu hình vận hành chung và dễ tạo kỳ vọng sai về trạng thái/stock. Toggle site-level cần một config owner/permission và phải định nghĩa rõ nó điều khiển in tem công đoạn hay tạo HU WIP; chưa có contract đó.
- `FVN_PackagingSpec` schema/catalog hỗ trợ WIP/FG nhưng current FG output đọc `FVN_ProductionPackSpec`/destination rule; WIP HU operation reader cũng không resolve category WIP nhất quán. Không có dữ liệu DB trong lượt này để biết spec WIP/FG đã seed hay QtyPerCarton/CartonsPerPallet/UOM có thể map an toàn. Không nối reader hoặc fallback vào bảng khác theo giả định; cần DB test và quyết định migration cutover/ưu tiên rule trước.
- Không sửa migration 386–394, không thay KhoCore/ReceiptComplete, adapter QR hoặc unique constraint.

### Decision Log

| Quyết định | Lý do | Tác động / rủi ro |
|---|---|---|
| Giữ `GoodQty` cuối công đoạn làm trần Qty phân chia; NG riêng; WIP remainder = OK - allocated. | Đây là số liệu SQL hiện hành và đã có guard UI/DB. | Không đổi transaction hoặc số dư. UAT phải thử allocated bằng 0, bằng OK, và vượt OK (UI + SQL). |
| Giữ packing rule FG hiện tại tới khi unified spec được xác minh. | `FVN_PackagingSpec` chưa có production reader và dữ liệu Site chưa được kiểm tra; silent fallback có thể đổi kích thước thùng/pallet. | Chưa đồng nhất với COMPONENT; cần DB test + forward migration riêng nếu approved. |
| WIP HU label remains optional, outside FG handoff. | Tạo/in HU WIP hiện là thao tác đóng gói độc lập; chưa có shared site toggle contract. | Không chặn delivery FG; toggle quản trị chưa làm. |
| In WO trên human-readable text; giữ QR/LabelId làm identity. | WO có sẵn ở ProductionOrder và giúp trace; QR v3/DB contract không cần thay đổi. | Nếu output context view thiếu OrderNo trên DB cũ, code query join Order hiện hành phải được nghiệm thu; không đổi schema. |
| Pallet đóng theo ngưỡng sản lượng, thùng cuối được phép lẻ. | PackageBuild chia từ Qty/QtyPerCarton/QtyPerPallet và hỗ trợ pallet cuối lẻ. | Không tạo pallet giả ở CARTON mode. Nghiệm thu 1 thùng, pallet đủ, pallet cuối lẻ, CARTON-only. |

### Files changed / next checks

- `ProductionOutputRepository.cs`, `UI/FormProductionOutputDistribution.cs`, `ProductionLabels/ProductionOutputPrintData.cs`, `ProductionLabels/ProductionOutputLabelReports.cs`.
- DB/UAT cần xác nhận lệnh `OrderNo` đã có trên production order, in/read WO + QR, pallet/carton scan, nhận một lần, và reconcile WIP/FG ledger sau partial receipt.
- Run packaging summary per Site for COMPONENT/WIP/FG from migration README. Chưa thay `FVN_ProductionPackSpec` bằng unified spec.
### Validation — FG pass

- `dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -p:IntermediateOutputPath=obj-fgoutputcheck\Release\net10.0-windows\ -p:OutDir=bin-fgoutputcheck\`: succeeded, 0 errors; existing MSB3539 and DX1000 warnings.
- Requested test `dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release --no-restore` stopped before compile because ignored `PCTP.QC.Tests/obj/Release/net10.0/PCTP.QC.Tests.AssemblyInfoInputs.cache` was not writable. Isolated-obj retry reached compile but the existing test project failed on missing `HuDomain` in `HuDomainFvnV3Tests.cs` (lines 51–53); suite did not run.
- No DB or renderer/print-runtime UAT. Migration 386–394 remain unchanged.

### Revalidation trên nhánh `ai/auto-fix-review` — 2026-12-22

- Working tree sạch trước lượt revalidation; các thay đổi FG nêu trên đã có trên nhánh. Không bổ sung reader WIP/FG vì chưa có bằng chứng schema/runtime/data để chọn quy cách an toàn.
- Lệnh build Release với `--no-restore`, `IntermediateOutputPath=obj-fg-finalcheck\\Release\\net10.0-windows\\` và `OutDir=bin-fg-finalcheck\\` thành công: 0 lỗi, 2 cảnh báo MSB3539/DX1000. Cần đặt `DOTNET_CLI_HOME` trong workspace vì CLI mặc định không ghi được sentinel dưới profile người dùng.
- Không chạy test hoặc DB UAT trong revalidation này. Ranh giới cấm và contract QR/unique key được giữ nguyên.

## Rà soát liên tục PART → sản xuất → giao khách — 2026-12-22

### Ma trận kết luận end-to-end

| Chặng | Bằng chứng source | Kết luận / điều kiện còn lại |
|---|---|---|
| BOM và kế hoạch | IFS FIRM dùng demand generator hiện hành; MANUAL lưu snapshot BOM riêng, có revision/hiệu lực/alternative và phân nhánh SupplyMode/TrackingMode. Import MANUAL yêu cầu MAKE/UOM và 337 chặn tạo ProductionOrder. | Không nhập chung BOM MANUAL vào tồn hoặc issue IFS. Hiệu lực, dữ liệu master, routing và số lượng chỉ xác nhận được trên DB test. Không suy đoán quy đổi PART/WIP/FG. |
| MANUAL request/issue | App service chặn detail/review/reclassify MANUAL; migration 402 thêm AFTER trigger trên request/review; 403 chỉ sửa phần schema `ProductPartSource` nếu drift. | Đường chặn có ở app và SQL cho common request/review. 403 không tạo ledger 403 và không thay 337; nếu cần chạy chữa drift thì backup đã xác minh → kiểm tra ledger 337/object → chạy 403 → xác minh metadata → áp/rerun 402 sau khi đủ 183/184/187/337/401. Không áp SQL tại đây. Kiểm tra caller ngoài DB là UAT bắt buộc. |
| PART cấp cho WIP | Service/repository request gắn Site + plan line; kho chọn tồn PART theo LOT/HU, SQL/SP là chốt cho tồn/slot/FIFO/idempotency. Các query hiển thị descriptive LOT/HU fallback dùng Site + Part + Lot khi bảng phụ thiếu `MaterialLotId`; canonical balance/ghi sổ vẫn giữ khóa chuẩn. | Không thấy bằng chứng cộng/trừ từ view UI; ledger/SP sở hữu posting. Nghiệm thu một lần PART giảm/WIP tăng, FIFO, HU, Site scope và phiên bản schema trên DB test. |
| Chốt sản xuất | `GoodQty` cuối operation là trần FG allocation; NG là số riêng; allocated OK giữ chỗ đầu ra, unallocated OK là WIP. | Tránh cộng `WipRemainderQty` như ledger riêng. Test UI + SQL với 0, bằng OK, vượt OK và partial receipt. |
| Đóng gói/in FG | PackagePlan cấp LabelId idempotent, PackageBuild tạo HU carton/pallet v3; label data đưa WO, Part, LOT, package index/count, Qty. WIP HU packing vẫn là thao tác tùy chọn. | Không thay identity/QR. Pallet scan resolve cartons; carton direct cũng nhận được. Chưa có bằng chứng rằng `FVN_PackagingSpec` WIP/FG là reader production; giữ destination rule/`FVN_ProductionPackSpec` hiện hành. |
| Nhận FG và xuất giao | `ProductionOutputReceivingService`/`ReceiptComplete` nhận package và chuyển WIP → FG; `FgFlowService` là read-only. Giao khách có các command/session và CORQ/dispatch flows riêng, kho/LOT/quantity được chốt trong SP/command ledger; báo cáo trace nối chứng từ giao ↔ LOT. | Phân biệt receipt FG khỏi dispatch khách. Từ source không xác nhận mọi đường CORQ legacy bắt buộc scan HU FVN3C hoặc có FK trực tiếp đến package pallet; một số delivery APIs hoạt động theo LOT/command key. Nghiệm thu đối chiếu LOT/qty/trạng thái chứng từ và truy ngược HU trên DB test theo đúng loại giao; không gắn thêm HU constraint giả định. |

### Ma trận dọn nhiễu có kiểm soát

| Trạng thái | Phạm vi | Căn cứ / quyết định |
|---|---|---|
| KEEP | `HANDOVER_COMPONENT_MES.md`, migration 337, migrations 386–394, production/receipt/warehouse SQL, shipping/CORQ SQL và source, `FormUploadKeHoachSanXuat.cs`, FG legacy facades | Có contract lịch sử, caller/menu/profile, schema/ledger hoặc public API. Legacy FG methods có `[Obsolete]` và ném `NotSupportedException` sau migration 380; giữ shim để caller cũ fail rõ, không xóa binary surface. |
| UPDATE | `MES_PRODUCTION_PART_REVIEW.md`, `CHANGELOG_AI.md`, migration README khi có thay đổi triển khai | Bổ sung audit/Decision Log và prerequisites; không thay lịch sử migration. Các thay đổi code/SQL đã ghi ở các mục audit trước. |
| DEPRECATE_OR_REMOVE | Chưa có mục `.md`/`.sql`/`.cs` nào đủ chứng cứ an toàn để xóa hoặc cô lập trong phạm vi lần này | Không có build/runtime/DB evidence đầy đủ cho caller ngoài repo hoặc lịch sử triển khai. Không dọn file dựa trên tên/cảnh báo Obsolete đơn lẻ. |

## Autonomous Decision Log (Tự quyết)

| Mã | Phạm vi/File | Phương án đã chọn | Phương án bị loại | Lý do | Rủi ro / Rollback |
|---|---|---|---|---|---|
| ADL-01 | `MES_PRODUCTION_PART_REVIEW.md`, migrations 337/402/403, production plan/demand/request services | Giữ IFS và MANUAL ở hai nhánh; giữ MANUAL snapshot-only, app + DB guard fail-closed. Chạy 403 chỉ như repair drift sau backup và trước khi 402 được áp/rerun. | Mở MANUAL qua common request/issue; sửa 337; biến 403 thành migration ledger/runtime feature. | Chưa có MANUAL inventory, LOT/HU, genealogy, posting hoặc rollback contract; 337 chủ ý chặn production order. | Caller SQL ngoài dự kiến có thể gặp THROW; rollback là không áp trigger mới trước khi xem ledger/schema, hoặc dùng quy trình rollback migration được duyệt trên DB test. Không chạy DB ở lượt này. |
| ADL-02 | `ProductionPlan*`, `ComponentDemand*`, `ComponentRequest*`, warehouse/HU path, `FvnGridLocalizer` grids | Giữ Site-scoped service/SP và canonical inventory keys; fallback chỉ đọc descriptive data theo Site + Part + LOT ở schema cũ; localizer hiện có tiếp tục dùng. | Tự thêm cột/reader MaterialLotId ở bảng phụ hoặc đổi FIFO/posting từ UI. | Cột phụ có thể chưa backfill; tồn/posting thuộc SP và ledger, còn UI cần tương thích schema. | Query ghi vẫn fail-closed nếu canonical key thiếu; fallback history có thể giảm LOT detail. Rollback thay đổi read-only độc lập, không sửa ledger. |
| ADL-03 | `FormDieuHanhSanXuat`, `ProductionOutput*`, FG label reports, HU v3 | Giữ Qty OK/NG/WIP tách bạch; package/print không cộng tồn; nhận FG là điểm chuyển WIP→FG; giữ LabelId/QR identity và WO ở text dễ đọc. | Cộng allocated Qty thêm lần nữa vào stock; bắt buộc WIP label; đổi unique key/QR; nối reader unified spec khi chưa xác minh. | Tránh đếm trùng và giữ contract v3; quy cách WIP/FG cần DB evidence. | Partial receipt/pallet/carton mismatch cần UAT. Rollback phần human-readable text có thể độc lập; không rollback posting thủ công. |
| ADL-04 | `FgFlowService`, `FormMesFgControlTower`, CORQ/customer delivery repositories/SP và trace reports | Giữ luồng nhận FG và luồng giao khách riêng, đối soát theo Site/LOT/qty/chứng từ; chỉ kết luận HU linkage ở nơi source/SP chứng minh. | Bắt mọi CORQ legacy phải scan FG pallet hoặc thêm FK HU/package bằng giả định. | Hiện có command/session ledger và LOT-based dispatch/trace paths; chưa xác nhận contract HU thống nhất cho mọi kênh. | Có thể thiếu liên kết package-level ở một số chứng từ legacy; UAT cần phân loại kênh giao và đối chiếu LOT/HU. Thiết kế thêm chỉ sau bằng chứng DB. |
| ADL-05 | Source cleanup `.md`/`.sql`/`.cs`, obsolete delivery facades | Giữ file và API compatibility; phân loại KEEP/UPDATE/DEPRECATE_OR_REMOVE, không xóa ứng viên chưa đủ bằng chứng. | Xóa public legacy form/facade hoặc lịch sử SQL vì không thấy caller nội bộ. | External caller, menu profile, deployed ledger và operator references không thể suy ra từ rg source. | Nhiễu còn tồn tại; rollback không cần thiết. Có thể deprecate/remove ở change riêng sau inventory caller + DB ledger + approval. |
| ADL-06 | `404_MES_ManualPlanSourceTransitionGuard.sql`, `PCTP.QC.Tests/ManualDemandGuardMigrationContractTests.cs`, migration README | Thêm guard forward-only: migration fail-closed nếu phát hiện common request/review gắn MANUAL; trigger chặn đổi `ProductPartSource` sang MANUAL khi còn common rows. | Sửa migration 337/402 hoặc xóa/reparent request/review rows tự động. | 337 trigger kiểm tra Part/UOM/SupplyMode nhưng không kiểm tra common request/review đã gắn khi đổi nguồn; 402 trigger chỉ chạy lúc request/review insert/update. | Migration 404 có thể dừng do dữ liệu cũ cần đối soát thủ công. Backup, chạy 404 sau 402 trên DB test; nếu lỗi thì rollback transaction tự động, không dọn dữ liệu. |
| ADL-07 | `ComponentTemSplitCombineRulesTests.cs`, `ProductionOutputRoutingAndPrintTests.cs` | Sửa test cũ gọi `ValidateCombine` không còn trong production source để kiểm `CartonMergeRules.CheckTopUp`; thêm assertion WO và QR không đổi trong dữ liệu in. | Thêm lại API `ValidateCombine` chỉ để làm test cũ biên dịch. | `CartonMergeRules` là rule đang được HU merge dùng; `ProductionOutputPrintData` đưa `OrderNo` vào text và chuyền QR gốc nguyên vẹn. | Test source compile được; runtime chưa có kết quả do testhost không kết nối. Có thể rollback test-only nếu contract production thay đổi; không đổi QR/LabelId. |
| ADL-08 | `PCTP.QC.Tests.csproj`, `ComponentPreReceiptLabelGuardTests.cs`, `SharedLabelPrintIdentityContractTests.cs`, `QrPrefixRegistryGuardTests.cs` | Bỏ fixture trỏ tới `ComponentPalletLabel.cs` đã bị migration 379 loại khỏi source tree; kiểm guard pallet cũ qua migration 320 và tem COMPONENT hiện hành qua `ComponentPoLabelPrint.cs`. | Khôi phục file production đã bị loại hoặc bỏ assertions kiểm contract label. | Đường hiện hành phát hành tem HU/QR v3 qua ComponentPoLabelPrint; file production cũ không còn tồn tại, nên test config sai làm build dừng ở copy source fixture. | Có thể bỏ/sửa lại contract tests nếu kiến trúc tem đổi; không ảnh hưởng app hoặc QR identities. |
| ADL-09 | `ProductionFlowStageSummary.cs`, `FormMesProductionControlTower.cs`, QC stage-summary tests/project includes | Chuẩn hóa mọi plan chưa `FIRM` về stage 01; dùng chung normalized stage cho grid/KPI; KPI 02 đếm mọi dòng `COMPONENTS` và tách `đủ/thiếu/chưa Demand`. Đổi nút trong chế độ thường thành `ĐIỀU HÀNH DÒNG`; giữ `CHỌN DÒNG FIRM` cho picker. Hiện hướng dẫn mở `KẾ HOẠCH` để user có quyền xác nhận FIRM. | Sửa migration 047/SQL trong DB, cho KPI đếm riêng số dòng có Demand, hoặc mở quyền ghi trên Control Tower. | 047 phân nhánh PLAN theo workflow code trước khi kiểm Demand; UI KPI 02 loại dòng không có Demand. Control Tower vốn là read-only; FIRM là thao tác plan workflow có quyền riêng. | Mọi non-FIRM được đưa về stage 01 theo business sequence; kiểm chứng trên fixture và UAT theo Site/date/department scope. Rollback độc lập bằng cách phục hồi stage value/KPI rendering và nút text; không ảnh hưởng DB, guards 402/403/404 hoặc posting. |

### Test/build trong lần rà liên tục

- `dotnet build .\\PCTP\\PCTP.Net10.csproj -c Release --no-restore` với `obj-e2e-final`/`bin-e2e-final`: thành công, 0 lỗi, 2 cảnh báo MSB3539 và DX1000; không bị khóa DLL/EXE.
- QC tests restore được từ package cache cục bộ; test project biên dịch thành công (các warning nullable/xUnit hiện hữu). Test runner abort trước test execution vì testhost không có runtime config trong output cô lập; khi staged thủ công, vstest không kết nối testhost sau 90 giây. Không có assertion nào được chạy.
- `git diff --check`: chạy sau cập nhật và không phát hiện whitespace error.
- Không có DB integration test vì không cấu hình isolated target/credential trong workspace.
- UAT DB thủ công: xác minh thứ tự/prerequisite migrations; test MANUAL direct SQL reject; cân bằng PART→WIP; Qty OK/NG/WIP và package partial; receipt FG pallet/carton exactly-once; rồi CORQ/dispatch cùng LOT/HU, trạng thái và trace theo từng kênh.

## UAT Checklist (Pha 1 & Pha 2)

Chạy trên DB test, nhập `PASS` hoặc `FAIL` sau mỗi ca. Script chỉ đọc: `SQL/FVN_PCTP/05_MES/Verify_402_403_404_And_CORQ_UAT.sql`.

| # | Thao tác | Kết quả kỳ vọng | Kết quả |
|---|---|---|---|
| 1 | Thử tạo request và review từ plan `MANUAL`. | 402 từ chối; không phát sinh common request/review. | PASS / FAIL |
| 2 | Với plan `IFS` đã có common request hoặc review, đổi `ProductPartSource` sang `MANUAL`. | Sau khi áp 404, update bị từ chối; plan vẫn `IFS`, dữ liệu request/review không đổi. | PASS / FAIL |
| 3 | Với plan `IFS`, tạo request/issue theo FIFO. | PART giảm, WIP tăng đúng một lần cùng Site/Part/LOT; không nhận LOT/slot khác Site. | PASS / FAIL |
| 4 | Chốt `Qty OK`, ghi NG riêng, để phần chưa phân bổ ở WIP; tạo thùng/pallet và nhận kho. | Tổng phân bổ không vượt OK; tem có WO, QR `FVN3C|` và LabelId giữ nguyên; nhận HU đúng một lần. | PASS / FAIL |
| 5 | Giao hàng/CORQ và đối chiếu phiếu. | Site + LOT + Qty + HU/Pallet + chứng từ khớp; ghi nhận rõ nếu legacy chỉ liên kết LOT/location; WIP/OK/FG/đã giao không bị cộng trùng. | PASS / FAIL |

### Cập nhật sau khi người dùng xác nhận DB test chạy 403/402

- Ghi nhận theo xác nhận người dùng: 403 và 402 đã chạy trên DB test. Chưa có bản chụp metadata/ledger trong workspace để xác minh độc lập.
- Migration 404 là phần bổ sung sau đợt chạy đó; cần backup DB test và chạy 404 sau khi kiểm tra hiện trạng 402/403, sau đó xác minh ledger/trigger và chạy test IFS/MANUAL/source-transition. Không chạy 404 hoặc SQL nào từ agent.
- Phase 1 source/tests được hoàn thiện trong phạm vi code/document; DB/UAT vẫn pending. Phase 2 giữ guard dispatch và không ép pallet lên CORQ legacy; kiểm tra trực tiếp theo Site/LOT/Qty/HU/chứng từ vẫn là UAT.
- Cache-only restore của QC tests thành công; QC test source biên dịch thành công sau khi sửa stale fixture. Runtime attempt abort: isolated output thiếu testhost theo chuẩn; thử host package thủ công thì vstest không kết nối testhost trong 90 giây. Không có unit test nào được xác nhận chạy; đây là test-runner/output sandbox limitation, không phải test assertion failure.
- App isolated Release build mới nhất: `obj-e2e-final`/`bin-e2e-final`, 0 lỗi, 2 cảnh báo MSB3539/DX1000; không khóa DLL/EXE. `git diff --check` đạt.

## Xử lý phản hồi DB test và test source — 2026-12-22

### Migration 402: tiền đề và schema

- Guard trước đây gộp ba điều kiện vào Msg 68204, nên không chỉ ra điều kiện nào thiếu. Đối chiếu source migration xác nhận không có lệch tên/schema: migration 183 tạo `MES.FVN_ComponentRequest`; migration 187 tạo `MES.FVN_ComponentDemandReview` và yêu cầu 183 + 184; migration 337 thêm `MES.FVN_ProductionPlanLine.ProductPartSource` và yêu cầu 336. Migration 402 còn yêu cầu 401.
- Msg 68204 tự nó không chứng minh migration nào thiếu. Nếu 337 và 401 đã qua guard mà nhận 68204, nhiều khả năng thiếu migration 183/187 hoặc có schema drift; hiện không có kết nối/ledger DB để phân biệt hồi cứu.
- Đã sửa migration 402 để đòi ledger 183, 184, 187 riêng, rồi kiểm tra object/cột đúng tên riêng. Không hạ guard và không đổi object target. Cập nhật README với thứ tự: `183 → 184 → 187`; `336 → 337`; `400 → 401`; sau đó chạy 402 qua batch-aware runner. Chỉ chạy các migration còn thiếu theo ledger trên DB test. Nếu ledger có nhưng object thiếu, xử lý schema drift trước, không sửa tên đoán mò.

### Test `HuDomainFvnV3Tests`

- Test lines 51–53 dùng đúng `PCTP.Shared.HuDomain` và `HuDomainProfile`; namespace đã import. Lỗi do test project khai báo Compile tường minh nhưng thiếu `PCTP/Shared/HuDomain.cs`, trong khi các dependency `QrKindRegistry` và `FvnLabelCodec` đã được include.
- Đã thêm source include vào `PCTP.QC.Tests.csproj`; contract test đang kiểm đúng logic dùng chung của UI/QR nên không đổi assertion hay tầng test.

### Decision Log

| Quyết định | Lý do | Tác động |
|---|---|---|
| Giữ object/schema checks chính xác; phân biệt missing ledger với schema drift. | Tên trong 402 trùng khớp định nghĩa ở 183/187/337; thông báo tổng hợp làm khó xác định setup lỗi. | DB test sẽ chỉ rõ tiền đề cần chạy; trigger vẫn fail-closed. |
| Chạy tiền đề theo hai nhánh dependency đã ghi, rồi 402. | 187 yêu cầu 183 và 184; 337 yêu cầu 336; 402 yêu cầu 337, 401, cùng schema review. | Không chạy lặp migration đã ledgered; không đụng 386–394. |
| Include `HuDomain.cs` vào test compile items. | File là source contract mà test đang gọi, không phải reference sai tầng. | Test suite có thể compile và kiểm chứng QR domain rules thực tế. |

### Validation

- Isolated Release app build thành công, 0 lỗi, 2 cảnh báo MSB3539/DX1000.
- Isolated Release test project đã qua lỗi `HuDomain` sau khi thêm source include, nhưng toàn test suite chưa compile do ba lỗi tồn tại độc lập ở `ComponentTemSplitCombineRulesTests.cs` dòng 12/17/33 gọi `ComponentTemSplitCombineRules.ValidateCombine`, method này không tồn tại trong production source; source hiện chỉ định nghĩa `ValidateTopUp` cho case đó. Không thêm API nghiệp vụ chỉ để làm qua test cũ. Cảnh báo nullable/xUnit hiện hữu cũng được phát ra. Xem log kết quả đầy đủ trong `CHANGELOG_AI.md`.
- Không chạy SQL trên DB; chưa thể xác định chính xác migration ledger/object thiếu trong DB test chỉ từ Msg 68204. Hands-off với 386–394, KhoCore/ReceiptComplete, `@PalletQr`/`PalletQr` và `UQ_FVN_HandlingUnit_Qr` được giữ nguyên.

## Bù drift migration 337 trên DB test — 2026-12-22

### Định nghĩa gốc và schema quan sát

- Migration 337 khai báo `MES.FVN_ProductionPlanLine.ProductPartSource varchar(8) NOT NULL CONSTRAINT DF_FVN_ProductionPlanLine_ProductPartSource DEFAULT('IFS') WITH VALUES`.
- Constraint `CK_FVN_ProductionPlanLine_ProductPartSource` được thêm `WITH CHECK`, biểu thức `ProductPartSource IN ('IFS','MANUAL')`. 337 không tạo index nào chứa cột này.
- Danh sách cột DB test cung cấp có đủ các cột nền đến `ProductionDate` nhưng không có `ProductPartSource`, khớp lỗi 68212. 337 cũng cài trigger `tr_FVN_ProductionPlanLine_PartSourceGuard`, tạo endpoint `ProductionPlan_ImportRowV2`, tạo/đổi một số demand procedures/triggers và các bảng snapshot MANUAL. Chúng tham chiếu source này và có thể drift riêng; tuy nhiên 402 chỉ cần cột để cài hai trigger request/review. Script 403 không tự tái tạo toàn bộ side effects 337.

### Quyết định và thứ tự thao tác DB test

| Quyết định | Lý do | Tác động |
|---|---|---|
| Tạo migration forward-only 403 riêng, không sửa 337 hoặc ledger. | Ledger 337 đã có nhưng cột thiếu; đây là drift cần bù idempotent, không rewrite migration lịch sử. | Chỉ bổ sung cột theo đúng kiểu/default/check khi thiếu; dữ liệu dòng cũ nhận IFS. |
| Fail-closed nếu cột tồn tại sai type/length/nullability hoặc named default/check mâu thuẫn. | Ép kiểu/nullability hay thay policy có thể làm mất/đổi dữ liệu hiện hữu. | Dừng để DBA rà dữ liệu; không tự DROP/ALTER policy đang có. |
| Trước tiên backup DB test, chạy 403, xác minh schema, rồi chạy lại 402. | 402 chỉ được chạy sau khi object/column prerequisites đúng. | Không chạy 337 lần nữa; không ghi thêm migration ledger; 403/402 chạy bằng batch-aware runner. |

Thứ tự: **backup đã xác minh → `403_MES_RepairProductionPlanProductPartSourceDrift.sql` → kiểm tra metadata cột/default/check → chạy lại `402_MES_ManualDemandRequestIssueGuards.sql`**. Nếu 403 báo cột đã tồn tại nhưng định nghĩa khác, dừng và xử lý drift thủ công sau khi kiểm tra dữ liệu. Không đụng migrations 386–394, migration 337, KhoCore/ReceiptComplete, QR adapter hoặc unique key.
## QR legacy parameter boundary — 2026-12-24

### Decision Log

| Vấn đề / phương án | Quyết định | Lý do và đánh đổi | Rủi ro / bước kiểm soát DBA |
|---|---|---|---|
| Tám thao tác legacy có chín lời gọi `LegacySqlHuQrParameterGuard` (resolve issue có hai caller). C# codec hỗ trợ QR v3 tới 850 ký tự; QR thực tế được nêu 270–315 ký tự. | Giữ `MaxLength=120`, giữ guard ở mọi caller, không bind payload quá giới hạn. | Chặn trước SQL tránh cắt QR hoặc tra cứu sai HU. Payload v3 dài hiện không dùng được trong các thao tác legacy PART/WIP/voucher/NG-return; đây là giới hạn tương thích được chấp nhận. | QA xác nhận 120 được nhận và 121 bị từ chối trước DB; không chạy write trên DB thật. |
| SP nguồn 186/192/196 và 310 dùng `nvarchar(120)`; migration 377 có dynamic widening các tham số QR liên quan lên `nvarchar(850)`. | Không tạo forward migration: chữ ký SQL rộng hơn caller C# nên không gây truncation cho caller này. Giữ nguyên lịch sử 377. | Thu hẹp SP sẽ có thể phá caller SQL khác; mở C# lên 850 sẽ trái quyết định kiến trúc và làm thay đổi contract vận hành. Verifier read-only đo SQL signature, không quyết định app guard. | DBA chỉ chạy verifier SELECT trên DB test để ghi nhận width thực tế. Không sửa/replay migration đã áp và không đổi SP trực tiếp. |
| Cân nhắc compact/reference token ≤120 hoặc map riêng qua `LabelId`. | Không chuyển đổi ở DTO/caller; hoãn luồng LabelId. | Compact `FVN3C|` có thể ngắn với dữ liệu ngắn nhưng không đảm bảo ≤120 ở mọi Site/Part/LOT/UOM hợp lệ. Các SP hiện resolve chính xác `QrPayload`, không nhận LabelId; token cần SQL contract riêng bảo toàn Site, category, lifecycle, FIFO, idempotency và transaction. | Thay đổi sau này cần thiết kế/kiểm thử riêng và phê duyệt DBA; không đụng QR/LabelId core hoặc uniqueness. |

Evidence inventory and the withdrawn historical proposal are in `docs/sql-audit/PATCH_PROPOSALS.md`; live widths can be checked with the SELECT-only `docs/sql-audit/Verify_HuQrProcedureParameterWidths_READONLY.sql`.

\r\n
## Control Tower filter by department and production line — 2026-12-25

### Decision Log

| Quyết định | Lý do | Ảnh hưởng / giới hạn |
|---|---|---|
| Dùng `MES.FVN_ProductionLotCodeMap` (Site + `ProductionPlanLine.ProductionLineCode`) làm nguồn department/line; giữ bộ lọc authorization XML hiện hữu. | `dbo.FVN_ProductionDepartment` và `dbo.FVN_ProductionLine` là master mã nội bộ; `MES.FVN_ProductionDepartmentRelation` mở rộng quyền xem liên quan, không xác định department sở hữu plan line. Migration 047 đã join active map và trả `DepartmentCode`/`ProductionLineCode`. | Không cần migration bảng/mapping mới. Migration 406 chỉ thêm optional filter params vào dashboard SP; NULL/rỗng giữ kết quả cũ. Cần deploy 406 trước application build mới. |
| Bộ lọc Department/Line áp dụng ở SQL trước projection, KPI 5 chặng dùng đúng dataset đã lọc; mặc định không giới hạn ngày. | Tránh client-side lọc sau khi tính KPI và tránh mặc định 7 ngày trước / 30 ngày sau làm ẩn kế hoạch cũ. “Tất cả” được nhận diện bằng SelectedIndex; C# không gửi tham số 406 khi cả hai filter là All để tương thích với SP cũ. | Related-department rows vẫn theo access policy hiện tại; lựa chọn chỉ thu hẹp scope, không mở rộng quyền. Khi chọn mã cụ thể, DB cần migration 406. |
| Giữ `Chỉ việc của tôi` là lọc hành động trên lưới; KPI vẫn phản ánh toàn bộ Department/Line đang chọn trong permission scope. | Task actionability không đồng nghĩa với ownership của `ProductionPlanLine`/mapping; KPI tiếp tục mô tả khối lượng sản xuất đã chọn. | Tooltip/trạng thái phân biệt quyền, bộ lọc, và tập việc thao tác. Chưa xác minh mapping/data trên DB test trong lượt source-only này. |

### Lookup follow-up — 2026-12-25

Department/Line lookup now reads active `MES.FVN_ProductionLotCodeMap` rows joined to active `IFS.FVN_ProductionLine`, `dbo.FVN_ProductionDepartment`, and `dbo.FVN_ProductionLine` for the selected Site. It no longer depends on currently visible production-plan rows, so configured values appear even when the dashboard has no matching plan rows. The query applies the same resolved department authorization scope: site-wide users receive all active mappings; scoped users receive mappings for their authorized departments. `MES.FVN_ProductionDepartmentRelation` remains a dashboard visibility rule and does not grant lookup ownership. This is read-only and needs no migration. If the lookup is empty after this change, the Site has no complete active IFS-to-LOT-to-master mapping in DB or the user's scope excludes it; this cannot be confirmed without querying the isolated DB.

### Interactive Execution Console FIRM worklist — 2026-12-25

Added Site → Department → Line SX controls to `FormDieuHanhSanXuat` tab `LỆNH & DANH SÁCH FIRM`. Options reuse `IProductionFlowService.GetFilterOptions(site)`, which resolves the existing authorization scope; selecting a department narrows line options, and binding-depth suppression prevents combo event loops. The worklist still loads through scoped `GetDashboard`, then keeps its existing `PlanStatus = FIRM` and `IsRelatedDepartment = False` conditions while applying Department/Line to the visible table. Footer summaries recalculate on the filtered grid, and users can group/ungroup by Department and Production Line via the group panel. Mapping note: plan `ProductionLineCode` (IFS `PlanProductionLineCode`, e.g. `FACE_ASSY`) is not assumed equal to dbo `FVN_ProductionLine.LineCode` (3-char LOT code); `MES.FVN_ProductionLotCodeMap` is the required bridge to `LotLineCode` and `DepartmentCode`. Source confirms this contract, but current DB values were not queried.

\r\n
