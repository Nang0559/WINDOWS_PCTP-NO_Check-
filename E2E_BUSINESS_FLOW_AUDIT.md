# E2E Business Flow Audit — 2026-12-23

Scope: source and migration review plus a controlled UI navigation fix. No real database was connected. Hands-off code and SQL were not edited: KhoCore, ReceiptComplete, migration 337 (including read-only review), migrations 386–394, QR/LabelId, guards 402–404, secrets, and real DB.

## Findings

| Mắt xích | Trạng thái | Bằng chứng code/SQL | Điểm đứt luồng | Lệnh/DB fixture cần để chạy UAT thật |
|---|---|---|---|---|
| 1. Nhập linh kiện PO/HU/LotNo/FIFO → yêu cầu PART→WIP hoặc CORQ PART→FG | WARN | Receipt: `ComponentReceivingService.Receive` → `ComponentReceivingRepository.Post` → `MES.usp_FVN_ComponentReceipt_PostScheduled` (326); guard Site/slot/Qty/idempotency và HU lifecycle. PART→WIP: `ComponentRequestService` / `ComponentRequestRepository`, `FormXuatLinhKienSanXuat`, `usp_FVN_ComponentIssue_ResolveHandlingUnit` + `usp_FVN_ComponentIssue_PostHandlingUnit` (186/310), issue qua ledger. CORQ: `CustomerOrderPartService`/`CustomerOrderPartRepository` → `usp_FVN_CustomerOrderPartRequest_Issue` (264/268) và receive procedure; request, LOT, Site, slots, qty/key → transit/MOVE + receive. `ProductPartSource` được đọc trong MES planning; MANUAL bị chặn khỏi IFS production order ở 337. | Chưa có fixture chứng minh FIFO receipt → issue → receive với cùng MaterialLotId/LOT. Contract QR xác nhận lệch: chín SP lịch sử nhận `nvarchar(120)` trong khi codec/caller hỗ trợ tối đa 850; tám có call site C# trực tiếp. C# hiện fail-closed với `LegacySqlHuQrParameterGuard`; QR >120 bị chặn trước SQL cho đến khi DBA duyệt forward patch. | Disposable FVN_PCTP: seed PO schedule + 2 LOT FIFO + HU COMPONENT v3; receipt/replay, issue partial/replay, CORQ issue/receive; so sánh ledger và HU theo Site/Part/MaterialLotId/UOM. Kiểm `docs/sql-audit/Verify_HuQrProcedureParameterWidths_READONLY.sql` trên QA. Không chạy SQL patch trên DB thật. |
| 2. Kế hoạch → FIRM → sinh nhu cầu linh kiện | WARN | `FormProductionPlanWorkflow.Transition` → `ProductionWorkflowService`/`ProductionWorkflowRepository.Transition` → `MES.usp_FVN_ProductionPlan_Firm` (038/181). 337 routes `ProductPartSource=IFS|MANUAL`; MANUAL gọi generator riêng. SQL transaction guards status, source, demand/BOM; repository create-order requires demand. Control Tower demand review (`FormMesProductionControlTower` → `ComponentRequestService`) là bước có quyền riêng, không phải FIRM tự tạo phiếu xuất kho. | Trên màn Kế hoạch cũ không có đường trực tiếp sang Điều hành; đã thêm nút `MỞ ĐIỀU HÀNH MES` cho dòng FIRM, truyền `ProductionPlanLineId` và Site. Tạo yêu cầu xuất vẫn ở Control Tower/review workflow để giữ quyền và không biến demand thành lệnh kho tự động. DB idempotency/chất lượng BOM chưa được runtime chứng minh. | Fixture IFS và MANUAL riêng; FIRM lần đầu/lặp, demand snapshot counts, thiếu BOM rollback; xác nhận nút chuyển đúng Site/line và review chỉ mở cho quyền `MES.COMPONENT_DEMAND/CREATE`. |
| 3. Điều hành → tạo lệnh/LOT → tiêu hao → OK/NG → FG/HU | FIXED | `FormDieuHanhSanXuat` chọn FIRM line → `ProductionExecutionService.CreateOrder` → `MES.usp_FVN_ProductionOrder_CreateFromPlan`. SQL hiện hành theo migration 190 insert CREATED rồi tự cập nhật `Status='RELEASED'`; 337 thêm guard MANUAL. Lệnh lấy materials từ ComponentDemand(Expansion), chặn lặp LOT key (Site/Product/Date/Shift/Line/Department) và duplicate OrderNo. UI Release chỉ chạy khi status 0; status 10 mở tạo LOT. `ProductionExecutionService.CreateLot` → LOT SP; operation completion kiểm `GoodQty + NgQty <= InputQty`; cuối công đoạn/distribution và FG receipt đi theo output package/receipt path. | Nút `RELEASE LỆNH` là dư thừa sau CreateFromPlan ở DB có migration 190+: create tự RELEASE. Không phải hard stop vì status 10 cho phép tạo LOT; nhưng text cũ nói chờ thao tác RELEASE gây hiểu nhầm. Đã sửa hint để nói rõ tự RELEASE và giữ nút cho lệnh CREATED từ DB/compatibility khác. OrderNo nhập tay vẫn là input bắt buộc của UI/service/SP; repo không có quy tắc sinh mã an toàn, SQL uniqueness guard là Site+OrderNo. | Disposable fixture: IFS FIRM line có demand đủ, map LOT line/routing/PartPolicy/BOM, create order; assert RELEASED ngay sau create, duplicate order/key bị chặn; create LOT, issue consumption idempotency, output OK/NG, partial distribution/HU, repeat receipt và ledger exact-once. |
| 4. Giao hàng/QR/LOT → đối soát PART/WIP/FG/đã giao | WARN | Canonical quantity authority: `MES.FVN_InventoryBalance` keyed by Site/Part/MaterialLotId/Location/StockState; canonical views in 135/136 and Slot inventory view 096/135. Delivery: `usp_FVN_Delivery_ConfirmStockPlan` (118) preflight + `dbo.usp_FVN_Delivery_ConfirmStock` (119); session path uses `MES.usp_FVN_Delivery_Confirm` (141) with allocations/reservations and transaction idempotency. `DeliverySession_ReadModel` (143/170) and QR allocation path retain LOT/line trace. | Inventory balance is the quantity authority. Demand issued qty, HU events, package allocations, delivery outbox, and delivered counters are evidence/state, not extra stock ledgers. Need verify UOM conversion and Site map on actual fixture; no runtime proof in this review. | Disposable fixture only: reserve/confirm QR delivery; compare per Site+Part+MaterialLotId+Location+StockState and UOM before/after, delivery transaction once, QR/LOT trace, shipped quantity separately; include cross-site and duplicate/replay negatives. |

## Hai màn hình được phản ánh

1. **Kế hoạch sản xuất:** FIRM thực hiện sinh demand trong SQL, nhưng đây không đồng nghĩa tạo phiếu xuất kho; yêu cầu kho cần review/quyền riêng ở Control Tower. Màn workflow trước đó không có shortcut điều hành sau FIRM. Đã thêm `MỞ ĐIỀU HÀNH MES`: chỉ nhận dòng FIRM, nạp `ProductionPlanLineId` và ưu tiên Site của màn kế hoạch. Màn MES vẫn kiểm tra quyền riêng.
2. **Điều hành MES:** `CHỌN KẾ HOẠCH FIRM` → `TẠO LỆNH TỪ KẾ HOẠCH` → (SQL tự RELEASE theo 190) → tạo LOT/ghi OK-NG là đường code hiện hành. UI vẫn yêu cầu nhập `OrderNo` vì tham số là bắt buộc xuyên service/SP và không có allocator được chứng minh trong repo; đây là dữ liệu định danh lệnh, không phải dấu hiệu mất mapping PlanLine. Nút RELEASE cần thiết chỉ khi trạng thái thật là CREATED. `DIRECT`/`VIA_WIP` là `TransferMode` ở routing: migration 034 không post tồn WIP cho DIRECT; VIA_WIP yêu cầu input/output slot và transfer qua ledger. Guard đó thuộc SQL, không phải cảnh báo UI thay thế kiểm tra tồn.

## Validation và UAT tối thiểu

```powershell
# Build Release cô lập để không ghi đè obj/bin đang dùng
dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore `
  -p:BaseIntermediateOutputPath=obj-e2e-review\ -p:MSBuildProjectExtensionsPath=obj-e2e-review\ `
  -p:IntermediateOutputPath=obj-e2e-review\Release\net10.0-windows\ -p:OutDir=bin-e2e-review\

git diff --check
git status --short

# Source regression (trên QA agent có VSTest hoạt động):
dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release --filter "FullyQualifiedName~ProductionPlan|FullyQualifiedName~ProductionFlow|FullyQualifiedName~ProductionOutput"

# SQL engine harness chỉ với disposable PCTP_QC_CI, loopback, và cờ allow ephemeral theo README:
$env:PCTP_QC_ALLOW_EPHEMERAL_SQL = 'true'
$env:PCTP_QC_EPHEMERAL_SQL_CONNECTION = '<loopback SQL connection to PCTP_QC_CI; test-only credentials>'
dotnet run --project .\PCTP.QC.SqlIntegration\PCTP.QC.SqlIntegration.csproj -c Release -- --engine-only
```

Engine harness cần `PCTP_QC_ALLOW_EPHEMERAL_SQL=true` cùng connection string loopback tới đúng `PCTP_QC_CI`; xem `PCTP.QC.SqlIntegration/README.md`. Harness này không chứa seed business MES end-to-end. UAT đầy đủ cần disposable FVN_PCTP + seed ẩn danh được DBA duyệt; không dùng DB chia sẻ/production. Chưa chạy UAT DB ở lượt này. PASS runtime không được suy ra từ build hoặc source-contract.

## DEEP_TRACE_MATRIX

### Chặng 1 — FIRM demand, review, cấp PART→WIP / CORQ

| Path | Code → SQL → data | Input → output | Guard/điểm đứt |
|---|---|---|---|
| FIRM → demand | `FormProductionPlanWorkflow.Transition` → `ProductionWorkflowService.TransitionPlan` → `ProductionWorkflowRepository.Transition` gọi `MES.usp_FVN_ProductionPlan_Firm`; base 038, repair 181, MANUAL routing được 337 thêm. Data: `MES.FVN_ProductionPlan/Line`, `MES.FVN_ComponentDemandHeader/Line`, demand expansion (189+). | PlanId/status/actor → status FIRM và snapshot demand theo BOM; `ProductPartSource=IFS` đi generator IFS, MANUAL đi generator riêng. `UQ_FVN_ComponentDemand_PlanLine` giới hạn demand gốc mỗi plan line. | Workflow kiểm status expected; generator chạy trong transaction và phải rollback cả trạng thái nếu BOM/generation lỗi. `ProductionPlanService` import key Site+PlanNo+LineNo; SQL recheck. MANUAL không được đưa vào IFS order/material path; 337 guard, 404 transition guard. Chưa có fixture chứng minh retry và complete expansion. |
| Review → yêu cầu kho | Control Tower `FormMesProductionControlTower.OpenComponentDemandReview` → `ComponentRequestService.OpenReview/SubmitReview` → `ComponentRequestRepository.OpenReview/SubmitReview` gọi review SP (187+). `LoadBomWithRequests` tính `ToRequestQty=max(OutstandingQty-RequestedOpenQty,0)`, bỏ `MAKE`; review yêu cầu `MES.COMPONENT_DEMAND/CREATE`. | Site + PlanLineId + demand lines → request review → submit thành request kho; không post inventory tại FIRM/review. | Service xác minh Site/PlanLine/scope; SQL là guard cuối. Cần bảo đảm submit lặp không mở thêm requested qty. Thiếu fixture thì review/list và posted stock không được coi là cùng trạng thái. |
| PART→WIP tracked | `FormXuatLinhKienSanXuat` → `ComponentDemandService` → `usp_FVN_ComponentIssue_ResolveHandlingUnit` / `usp_FVN_ComponentIssue_PostHandlingUnit` (186; multi LOT 310, FIFO policy later). Data `FVN_ComponentIssue`, demand line, HU/content/material events, `FVN_InventoryTransaction` + `FVN_InventoryBalance`. | Sealed component HU QR, Site, demand line, source/destination slot, qty, actor/idempotency → ISSUE PART→WIP và `IssuedQty` tăng đúng theo issue. | SP re-resolves QR/HU; Site/Part/LOT/area/available balance và FIFO policy kiểm trong transaction. QR/LOT không được đoán từ HU name. HU nội dung có nhiều LOT phải phân rã đúng lots; request thiếu LotNo hoặc không map MaterialLotId phải fail closed. Contract 120 vs max 850 đã xác nhận trên source migrations; `LegacySqlHuQrParameterGuard` chặn payload >120 trước call, bảo vệ khỏi truncation nhưng tạm BLOCKED với QR dài. Đề xuất nâng contract chỉ trong patch forward riêng `docs/sql-audit/PATCH_PROPOSALS.md`. |
| NO_TRACK / extra / return | `FormChungTuKhoLinhKien`, `FormLapChungTuKhoLinhKien`, `WarehouseVoucherService/Repository`; voucher types `NO_TRACK_ISSUE`, `EXTRA_ISSUE`, `RETURN_TO_PART`; migration 196 gắn posting với `usp_FVN_ComponentIssue_PostHandlingUnit`/consume. | Demand NO_TRACK hoặc reason ngoài BOM, sealed HU, Site, slots, qty → voucher + stock posting ngay khi quét theo loại; trả thừa là movement về PART, không làm giảm consumption history giả. | NO_TRACK là policy exclusion khỏi tự động ComponentRequest (198), nên chứng từ tay phải đúng demand/policy và line; repeated scan/post cần replay idempotency. Return/excess phải đối chiếu transaction đảo/return cụ thể; không trừ bù ở `IssuedQty` bằng suy diễn. |
| CORQ PART→FG | `CustomerOrderPartService`/`CustomerOrderPartRepository` → `FormCustomerOrderPartIssue` queue/confirm → `usp_FVN_CustomerOrderPartRequest_Issue` (264/268), receive confirmation SP; reconciliation view. Tables CORQ request/issue line, outbox, `FVN_InventoryBalance/Transaction`. | Customer request + exact Site/Part/MaterialLotId + source PART slot + qty → issue/transit and later FG receive; idempotency per request/line. | This is customer-order fulfillment, separate from BOM demand. FIFO and remaining request checked at SQL. Outbox PENDING is not stock. Need exact LOT/Site and receive confirmation; legacy CORQ is not automatically HU genealogy. |

### Chặng 2 — điều hành, OrderNo, LOT, consume, OK/NG

| Path | Code → SQL → data | Guard/điểm đứt |
|---|---|---|
| Select FIRM line | `FormProductionPlanWorkflow.OpenExecution` passes selected `ProductionPlanLineId` and Site to `FormDieuHanhSanXuat.PreloadContext`; `ResolveSite` prefers that Site in the execution+flow allowed list; `LoadWorklist/ApplyWorklist` locates the same line then `WorkRowChanged` reads existing OrderId/LOT. | If Site is not allowed or line is outside execution department scope, dashboard/service must fail/omit it; UI should not replace the ID with first grid row. Existing line with an order is selected from worklist so Create is not offered as a fresh line. UAT must cover cross-Site and existing-order selection. |
| Create Order | `CreateOrderClick` → `ProductionExecutionService.CreateOrder` resolves Site and Department from `ProductionPlanLineId`, checks FIRM and demand existence/outstanding; repository executes `MES.usp_FVN_ProductionOrder_CreateFromPlan` (034, reworked 190, MANUAL guard in 337). Reads plan/BOM/routing/policy, inserts order/material snapshot. | `OrderNo` is required and trimmed. SQL checks duplicate `(SiteCode,OrderNo)`, plan line status/source, BOM/routing, duplicate LOT identity `(Site,Part,Date,Shift,Line,Department)`, demand materials. Base UQ on `(SiteCode,OrderNo)` is the concurrency backstop; application precheck alone would not suffice. Do not silently generate OrderNo. Wrong Site is derived server-side from PlanLine, not trusted from editable UI. |
| Release/status | Same `CreateFromPlan` body sets `CREATED` then `RELEASED`; UI `ApplyOrderState` enables `RELEASE` only for status 0 and create LOT for 10/20/30. | Normal current create result should be 10, so release button is already done/disabled. If refreshed DB status says 0, explicit release remains valid. Unexpected/unknown status disables downstream actions. This is an intentional auto-release contract from source, but live DB definitions must be exported/compared before UAT because DB can lag migrations. |
| LOT/consumption | `CreateLotClick` → `ProductionExecutionService.CreateLot` → `MES.usp_FVN_ProductionLot_Create`; MaterialLot/LOT code generated through configured line/shift maps. Consume tab → production execution/material service and HU issue SP; genealogy links consumed component LOTs to production LOT. | Plan/order/LOT Site + unique identity, positive GoodQty, nonnegative NG, part policy/routing and idempotency; consume validates HU exact identity, component material remaining demand, LOT and stock. `GoodQty+NgQty<=InputQty`. Do not infer a missing component LOT from scanned QR or consume same HU twice. |
| Routing and output | `ProductionExecutionService.CompleteOperation` → `MES.usp_FVN_ProductionOperation_Complete`; tables `FVN_ProductionOperationExecution/Transfer`, routing `TransferMode`. | DIRECT: operation trace without inventory WIP transfer and next step cannot claim a WIP input slot. VIA_WIP: transfer is posted/received through canonical ledger with mapped slots; source/target and quantity guarded in SQL. Final GoodQty/NgQty are execution facts; NG is not FG stock. SQL is final guard; UI warning/banner does not establish balance correctness. |

### Chặng 3 — output FG, HU v3, NG/QC and stock-once

`ProductionOutputRepository.GetContext` totals final-step GoodQty and execution NG; `FormProductionOutputDistribution` → `usp_FVN_ProductionOutputDistribution_Save` (250) creates distribution with `GoodQty`, `AllocatedQty`, `WipRemainderQty`; allocation must not exceed final GoodQty. Package/HU build uses current label contract (386–394 are read-only in this audit) and receipt is through `ProductionOutputReceivingService` / claim+complete transaction, with canonical MOVE WIP→FG. `MES.FVN_ProductionOutputReceipt` has idempotency key/transaction link and POSTED status; packaging/distribution rows are not inventory.

**QR category correction:** `FVN3C|` (`FvnLabelCodec.CompactComponentPrefix`) is compact v3 for one-LOT COMPONENT/CARTON PO labels. It is not an FG QR. General v3 JSON begins `FVN|` and `labelCategory` differentiates `COMPONENT`, `WIP`, `FG`; FG delivery HU acceptance must use category FG and exact LabelId/HU content. The registry/parser must reject category mismatch. Preserve QR/LabelId implementation unchanged.

NG from production output remains NG quantity and is excluded from allocated/received FG. Component NG handling is a separate flow: `FormComponentNgReturnConsole` → `ComponentNgReturnService.Open/List/ReceiveWip/ScrapConsumed/Dispose` → `MES.usp_FVN_ComponentNgReturn_Open`, `_ListByContext`, `_ReceiveWip`, `_ScrapConsumed`, `_Dispose`; replacement uses `ComponentReplacement_Create/IssueHandlingUnit/Close`. A QC “pending orientation/final confirmation” record is not a release movement until its disposition SP posts a release/return/scrap transaction. Verify both `StockState` and transaction id; do not count QC queue or HU event as stock. No current source evidence says component NG automatically becomes production FG NG or vice versa.

Accounting invariant by `(SiteCode, PartNo, MaterialLotId, UomCode)`:

- `WIP ending = WIP beginning + posted production/transfer into WIP - posted component consumption - posted MOVE WIP→FG - other posted WIP issues/returns`.
- `FG ending = FG beginning + posted MOVE WIP→FG + posted CORQ receive/approved FG return - posted delivery ISSUE - other posted FG movements`.
- `OK` is a final-operation quantity fact, not a separate inventory bucket. Once received it is represented in FG balance; before receipt it may be WIP/production output pending. Never add `GoodQty` to WIP and FG again.
- `Đã giao` is a posted delivery ISSUE flow counter, not an on-hand stock state. Delivery allocations/reservations and unconfirmed queue lines are not posted delivery. For reconciliation, group exact Site+Part+MaterialLotId+UOM and never add state balances across incompatible UOM.

### Chặng 4 — upload order, delivery document/queue, QR/LOT and reconciliation

Order ingest is adapter-specific (MP/SP upload repository writes delivery/order source rows); `PhieuService`/delivery document repository resolves customer/factory part through source keys and `DeliveryPartKeyCheck` (100–106). Wait-to-deliver staging is not stock. Canonical session route: `DeliverySessionOrderAdapter` → `MES.FVN_DeliverySession/Line` (137/170), QR router/scan allocation → `FVN_DeliveryScan/Allocation` (138/139), reservation/preflight (140), confirm `MES.usp_FVN_Delivery_Confirm` (141). Each allocation holds Site+Part+MaterialLotId+Location+StockState and confirmation posts one canonical ISSUE with idempotency `DELIVERY:<session>:ALLOC:<id>`; read model 143/170 supports queue/trace. Legacy delivery uses preflight 118 and confirm 119; it must not be mixed with session flow for the same document.

BLOCKED before UAT if customer/factory part mapping is ambiguous, profile requires shipment but absent, Site/warehouse location mapping does not point to FG, QR resolves to wrong category/LOT, reserved qty cannot be atomically released at confirm, or `InventoryBalance` does not reconcile to movement transactions. Also BLOCKED if tester counts both posted session allocation and its ISSUE transaction, or counts outbox/queued/allocated quantities as another ledger.

## UAT_READONLY_QUERIES

Run only against an approved disposable FVN_PCTP fixture after applying its reviewed schema. Replace sample literals with test identifiers. These statements are SELECT-only; they do not reserve, post, repair, or clean records. Run before and after each action and save result sets with the test run ID. Do not run these against a real/shared database.

```sql
/* Q0: fixture readiness and expected objects. Missing version/object means BLOCKED, not zero business rows. */
SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN ('033','034','038','181','186','190','196','198','250','252','264','268','310','326','337','348','398','400')
ORDER BY MigrationVersion;
SELECT s.name AS SchemaName, o.name AS ObjectName, o.type_desc
FROM sys.objects o JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE (s.name='MES' AND o.name IN
 (N'FVN_ProductionPlan',N'FVN_ProductionPlanLine',N'FVN_ComponentDemandHeader',N'FVN_ComponentDemandLine',
  N'FVN_ProductionOrder',N'FVN_ProductionLot',N'FVN_MaterialLot',N'FVN_InventoryBalance',
  N'FVN_InventoryTransaction',N'FVN_ProductionOutputReceipt',N'FVN_DeliveryAllocation'))
   OR (s.name='dbo' AND o.name IN (N'usp_FVN_Delivery_ConfirmStock',N'usp_FVN_Delivery_ConfirmStockPlan'));

/* Q1: plan/demand/order identity. Site + PlanLine must match; source column is gated for pre-403 detection. */
DECLARE @Site nvarchar(30)=N'<TEST_SITE>', @PlanLineId bigint=<TEST_PLAN_LINE_ID>;
IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    SELECT N'BLOCKED: ProductPartSource missing; inspect/apply approved repair 403 only in disposable fixture.' AS Gate;
ELSE
    SELECT p.SiteCode,p.PlanNo,p.Status AS PlanStatus,l.ProductionPlanLineId,l.ProductPartSource,
           l.ProductPartNo,l.PlannedQty,l.UomCode,d.ComponentDemandId,d.Status AS DemandStatus,
           dl.ComponentPartNo,dl.RequiredQty,dl.NetRequiredQty,dl.IssuedQty,dl.UomCode AS DemandUom,
           o.ProductionOrderId,o.OrderNo,o.Status AS OrderStatus,o.SiteCode AS OrderSite
    FROM MES.FVN_ProductionPlanLine l
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
    LEFT JOIN MES.FVN_ComponentDemandHeader d ON d.ProductionPlanLineId=l.ProductionPlanLineId
    LEFT JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId=d.ComponentDemandId
    LEFT JOIN MES.FVN_ProductionOrder o ON o.ProductionPlanLineId=l.ProductionPlanLineId
    WHERE p.SiteCode=@Site AND l.ProductionPlanLineId=@PlanLineId;

/* Q2: exact current balance by test LOT; do not sum multiple UOMs. */
DECLARE @Part nvarchar(100)=N'<TEST_PART>', @LotNo nvarchar(120)=N'<TEST_LOT_NO>';
SELECT b.SiteCode,b.PartNo,ml.LotNo,ml.LotType,b.MaterialLotId,b.LocationNo,b.StockState,
       ip.UnitMeas AS MasterUom,b.OnHandQty,b.ReservedQty,b.UpdatedAtUtc
FROM MES.FVN_InventoryBalance b
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=b.SiteCode AND ip.PartNo=b.PartNo
WHERE b.SiteCode=@Site AND b.PartNo=@Part AND ml.LotNo=@LotNo
ORDER BY b.LocationNo,b.StockState;

/* Q3: immutable movement trail for the same exact lot. Transaction rows explain changes; balance remains the on-hand projection. */
SELECT t.InventoryTransactionId,t.TransactionAtUtc,t.MovementType,t.Quantity,t.UomCode,
       t.FromLocationNo,t.FromStockState,t.ToLocationNo,t.ToStockState,
       t.ReferenceType,t.ReferenceNo,t.ReferenceLineNo,t.IdempotencyKey,t.ReversalOfTransactionId
FROM MES.FVN_InventoryTransaction t
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=t.SiteCode AND ml.PartNo=t.PartNo AND ml.MaterialLotId=t.MaterialLotId
WHERE t.SiteCode=@Site AND t.PartNo=@Part AND ml.LotNo=@LotNo
ORDER BY t.TransactionAtUtc,t.InventoryTransactionId;

/* Q3a: HU material event links issue/consume to the same LOT and canonical transaction. */
SELECT e.HandlingUnitMaterialEventId,e.EventType,e.SiteCode,e.PartNo,ml.LotNo,e.Quantity,
       e.FromSlotId,e.ToSlotId,e.ComponentIssueLineId,e.ProductionLotId,
       e.InventoryTransactionId,e.ReferenceNo,e.IdempotencyKey,e.EventAtUtc
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=e.MaterialLotId
WHERE e.SiteCode=@Site AND e.PartNo=@Part AND ml.LotNo=@LotNo
ORDER BY e.EventAtUtc,e.HandlingUnitMaterialEventId;

/* Q4: production output receipt is evidence of the one WIP->FG movement, not another quantity ledger. */
SELECT r.ReceiptId,r.ReceiptStatus,r.Qty,r.IdempotencyKey,r.InventoryTransactionId,
       d.DistributionId,d.Status AS DistributionStatus,d.GoodQty,d.AllocatedQty,d.WipRemainderQty,
       tx.MovementType,tx.Quantity AS PostedMovementQty,tx.FromStockState,tx.ToStockState,
       tx.SiteCode,tx.PartNo,ml.LotNo,tx.UomCode
FROM MES.FVN_ProductionOutputReceipt r
JOIN MES.FVN_ProductionOutputCarton c ON c.CartonId=r.CartonId
JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionLineId=c.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=dl.DistributionId
LEFT JOIN MES.FVN_InventoryTransaction tx ON tx.InventoryTransactionId=r.InventoryTransactionId
LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=tx.MaterialLotId
WHERE tx.SiteCode=@Site AND tx.PartNo=@Part AND ml.LotNo=@LotNo
ORDER BY r.ReceiptId;

/* Q5: delivery queue vs posted allocations. Only POSTED allocations should have a delivery ISSUE transaction. */
DECLARE @SessionId uniqueidentifier='<TEST_DELIVERY_SESSION_GUID>';
SELECT s.DeliverySessionId,s.SiteCode,s.SessionStatus,l.DeliverySessionLineId,l.FactoryPartNo,
       l.RequiredQty,l.AllocatedQty,l.ShippedQty,l.LineStatus,
       a.DeliveryAllocationId,a.MaterialLotId,ml.LotNo,a.LocationNo,a.StockState,a.AllocatedQty,
       a.AllocationStatus,a.InventoryTransactionId,tx.MovementType,tx.ReferenceType,tx.ReferenceNo,tx.Quantity,tx.UomCode
FROM MES.FVN_DeliverySession s
JOIN MES.FVN_DeliverySessionLine l ON l.DeliverySessionId=s.DeliverySessionId
LEFT JOIN MES.FVN_DeliveryAllocation a ON a.DeliverySessionId=s.DeliverySessionId
                                    AND a.DeliverySessionLineId=l.DeliverySessionLineId
LEFT JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=a.SiteCode AND ml.PartNo=a.PartNo AND ml.MaterialLotId=a.MaterialLotId
LEFT JOIN MES.FVN_InventoryTransaction tx ON tx.InventoryTransactionId=a.InventoryTransactionId
WHERE s.DeliverySessionId=@SessionId AND s.SiteCode=@Site
ORDER BY l.DeliverySessionLineId,a.DeliveryAllocationId;
```

## UAT checklist (fixture only)

| Case | Input → thao tác | SQL read-only trước/sau | Kỳ vọng | Rollback/cleanup |
|---|---|---|---|---|
| A. FIRM & demand | Seed IFS plan line, BOM có BUY/MAKE/NO_TRACK, Site/shift/line; FIRM một lần, refresh/retry. | Q0, Q1, Q2 cho component lots. | Một active demand/line; source IFS; expansion đủ disposition; lần lặp không nhân đôi. Missing BOM/source mapping => SQL rollback, status không FIRM một nửa. | Xóa fixture theo FK trong disposable DB sau khi export evidence; nếu setup có transaction harness thì rollback toàn transaction. Không dùng delete trên DB ngoài fixture. |
| B. Review & supply | Review/submit bằng quyền phù hợp; nhập 2 FIFO LOT sealed component HU, issue một phần rồi replay key; thử thiếu LOT, sai Site, NO_TRACK, extra và return. | Q1–Q3 từng component LotNo; thêm read-only HU event/request view của fixture. | Requested/open/issued counts khớp; FIFO chọn LOT theo policy; issue replay không đổi balance lần hai; invalid Site/LOT/HU fail; NO_TRACK chỉ qua voucher policy; return là movement có reference riêng. | HU/request/voucher/transaction test-only; rollback fixture transaction nếu runner hỗ trợ; nếu đã commit thì cleanup order theo FK trên DB disposable. |
| C. MES & output | Chọn dòng FIRM ở Site khác user scope (negative), dòng có order (positive reopen), duplicate OrderNo, create valid order/LOT, consume HU, complete DIRECT và VIA_WIP route, output OK/NG và phân phối. | Q1–Q4 trước/sau. | Site/PlanLine không lệch; unique OrderNo và LOT identity; Create status đúng live definition; consumption exact-once; DIRECT không thêm WIP transaction; VIA_WIP có MOVE/receive; allocated <= final GoodQty; NG không được receipt FG. | Hủy lệnh chỉ khi pre-run/được workflow cho phép; sau stock posting dùng fixture teardown/known reversal API trong disposable DB, không sửa trực tiếp balance. |
| D. FG/HU/QC | Tạo FG carton/pallet labels đúng category, thử `FVN3C|` component QR ở FG reader (negative); receive một carton partial + retry; QC disposition/release route cho test NG. | Q0, Q2–Q4 và read-only HU/QC event tables hiện có trong fixture. | `FVN3C|` không nhận như FG; FVN| category FG resolve exact Site/LabelId/LOT. Mỗi posted receipt gắn đúng một transaction MOVE WIP→FG; pending QC không tăng AVAILABLE/FG; chỉ confirmed disposition mới có movement. | Dùng test labels/LabelIds tổng hợp; cancel unposted distributions/claims theo workflow. Posted movement chỉ dọn bằng reverse/test teardown trên disposable database. |
| E. Delivery & accounting | Upload test order MP/SP, lưu phiếu, resolve factory part, stage queue, reserve/scan QR exact LOT, confirm, replay same session. | Q2, Q3, Q5. | Preflight mapping/profile/location pass; before/after balance đúng; một DELIVERY ISSUE/posted allocation; queue/allocated/outbox không cộng thêm tồn; compare per Site+Part+LotNo+UOM. `OK` không cộng riêng; delivered là ISSUE flow, FG on-hand giảm đúng. | Cancel session trước confirm để release reservation. Sau confirm dùng rollback fixture database/restore snapshot; không xóa transaction hoặc sửa balance bằng tay. |

**UAT stop conditions:** source and live object definition mismatch; migration prerequisite absent; `ProductPartSource` missing; QR category/LabelId mismatch; HU LotNo cannot resolve to one Site/Part/MaterialLot; inconsistent UOM; non-idempotent retry; reserve quantity exceeds available; output receipt lacks unique transaction; delivery allocation lacks its posted ISSUE; or any aggregate only matches after counting an event/outbox row as stock. Treat each as `BLOCKED`, capture read-only evidence, and do not continue writes in the fixture until reset.

### SQL cross-audit follow-up — 2026-12-23

`SQL_FULL_AUDIT_MATRIX.md` records the full SQL directory inventory, named object families, three-way SQL/C#/Markdown comparisons, guard/schema conflicts, and source-only limits. Confirmed nine `@HandlingUnitQrPayload nvarchar(120)` procedure signatures against 850-character C# caller allowance; eight have direct C# call sites. The application now blocks lengths above 120 before reaching SQL; long payload support remains BLOCKED pending DBA-reviewed forward migration. See `docs/sql-audit/PATCH_PROPOSALS.md`; the companion verifier is SELECT-only.

Validation performed:

- Isolated Release build: `dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore -p:IntermediateOutputPath=obj-sql-full-audit\Release\net10.0-windows\ -p:OutDir=bin-sql-full-audit\` — succeeded, 0 errors, 2 warnings (MSB3539 isolated-path warning and DevExpress evaluation-license warning).
- `git diff --check` — passed.
- No VSTest, SQL integration, live schema query, or migration execution was performed. The prior UI and E2E source changes in this branch remain in scope; no hands-off file was edited.

### Current validation result

- Isolated Release build of `PCTP.Net10.csproj`: **0 errors**, one MSB3539 warning from overriding intermediate output path. Output: `PCTP/bin-e2e-review/`; source build is successful.
- `git diff --check`: run after this audit update; expected no whitespace errors.
- No VSTest or SQL integration run in this deep-trace pass. The SQL runner is not an MES business fixture and no DB was connected.
