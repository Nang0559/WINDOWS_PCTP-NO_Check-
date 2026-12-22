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