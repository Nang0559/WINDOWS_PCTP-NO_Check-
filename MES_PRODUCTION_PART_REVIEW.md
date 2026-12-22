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
| Migrations `336_MES_ManualPartAndBom.sql`, `337_MES_ManualProductionPlanningDemand.sql` | KEEP | Tạo schema/endpoint đang được BOM MANUAL screen và production plan import/FIRM dùng. | Không rewrite migration lịch sử; 337 chặn ProductionOrder MANUAL theo đúng phase boundary. |
| `183_MES_ComponentRequest.sql`, `184_MES_ComponentRequestNetAgainstWip.sql`, `187_MES_ComponentDemandReviewAndTrackingPolicy.sql`, `195_MES_ComponentDemandReclassify.sql`, `196_MES_WarehouseComponentVoucher.sql` | KEEP | Caller trong ComponentRequest/ComponentDemand service, Control Tower và warehouse voucher forms. | Không deprecate IFS paths; migration 402 thêm SQL fail-closed trigger tại request/review header. |
| Migration `386–394` | KEEP / HANDS-OFF | Label/HU/receiving contracts; handover cấm sửa. | Không sửa hoặc dùng làm nơi chèn hotfix. |
| SQL production migration 047/049/082/173/216/217/250–259/333–337 và `Migrations/README.md` | KEEP | Dashboard, plan validation, execution/output and MANUAL authoring/runtime references. | Chưa thấy bằng chứng để xóa/cô lập; verify deployed ledger trên DB test trước khi dọn historical SQL. |
| `SQL/FVN_PCTP/05_MES/SourceReview/*`, `Repair/*`, `Ops/*`, `Db57/*`, `Diagnostics/*`, `LegacyCandidates/*`, rollback scripts | KEEP (operator/reference) | Không phải migration chain; có loại read-only, repair hoặc target-specific. Caller không nhất thiết là C# app. | Không xóa khi chưa xác nhận target DB/incident/history; luôn chạy theo README và phạm vi riêng. |
| Migration `402_MES_ManualDemandRequestIssueGuards.sql` (mới) | UPDATE | Forward-only guard, requires 337 + 401. | Chặn SQL trực tiếp tạo/sửa common request/review cho plan MANUAL; chưa áp lên DB. |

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
- Exact requested build failed at SourceLink write (Access denied), not PCTP.exe lock; isolated no-restore build to `PCTP/bin-autofixcheck/` succeeded with 0 errors and the existing MSB3539/DX1000 warnings. Details are recorded in `CHANGELOG_AI.md`. SQL migration remains unapplied.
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
