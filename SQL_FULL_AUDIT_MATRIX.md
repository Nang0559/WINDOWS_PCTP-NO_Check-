# SQL_FULL_AUDIT_MATRIX — 2026-12-23

## Scope and method

The checked-in SQL root is `SQL/` (Windows path spelling is case-insensitive; there is no second lowercase `pctp\sql` tree). Inventory includes every file under that root, including `SQL/SyncData`. No database was connected. Migration source and C# call sites were compared statically; migration corpus does not prove the deployed database's current definitions.

The project README classifies `05_MES/Migrations` as ordered versioned history, but the tree also contains diagnostics, rollback, repair, operations, and tools. LegacyCandidates, Candidates, Archive, Diagnostics, Rollback, SourceReview, evidence, and source extraction are not approved deployment steps. Do not execute every `.sql` file as a batch. See `SQL/FVN_PCTP/README.md` and `SQL/FVN_PCTP/05_MES/Migrations/README.md` for execution and prerequisite rules.

## Complete file inventory

| Root-relative directory | Files | Notes |
|---|---:|---|
| `SQL/` | 1 | Root SQL entrypoint |
| `SQL/SyncData/` | 8 | Sync/data utilities; review target and direction per script |
| `SQL/FVN_PCTP/00_Governance/` | 4 | Governance SQL |
| `.../00_Governance/SchemaEvidence/` | 8 | Evidence, not deployment |
| `.../00_Governance/SourceExtractionTools/` | 4 | Read-only extraction tooling |
| `.../01_Baseline/Candidates/` | 1 | Candidate only |
| `.../03_Warehouse/Diagnostics/` | 3 | Read-only diagnostics |
| `.../03_Warehouse/LegacyCandidates/` | 6 | Legacy candidates, not deployment |
| `.../04_Delivery/Diagnostics/` | 1 | Read-only diagnostics |
| `.../04_Delivery/LegacyCandidates/` | 6 | Legacy candidates, not deployment |
| `.../05_MES/` | 3 | MES root scripts |
| `.../05_MES/Db57/` | 1 | DB57 evidence/tool |
| `.../05_MES/Diagnostics/` | 64 | Diagnostics; no writes assumed from folder name alone |
| `.../05_MES/LegacyCandidates/` | 1 | Legacy candidate |
| `.../05_MES/Migrations/` | 408 | Versioned history; includes nested support files below |
| `.../05_MES/Migrations/Diagnostics/` | 27 | Read-only pre/post checks and state diagnostics |
| `.../05_MES/Migrations/Rollback/` | 144 | Rollback scripts, not forward deployment |
| `.../05_MES/Migrations/Tools/` | 1 | Migration tooling |
| `.../05_MES/Ops/` | 6 | Operational scripts; inspect individually |
| `.../05_MES/Repair/` | 3 | Repair scripts; separately approved only |
| `.../05_MES/SourceReview/` | 2 | Review/evidence |
| `.../06_Programmability/IndexCandidates/` | 1 | Candidate only |
| `.../06_Programmability/LegacyCandidates/QR/` | 12 | Legacy QR candidates; hands-off logic applies |
| `.../06_Programmability/LegacyCandidates/Reports/` | 2 | Legacy candidates |
| `.../06_Programmability/LegacyCandidates/Warehouse/` | 1 | Legacy candidate |
| `.../06_Programmability/Procedures/QR/` | 1 | Programmability source; QR hands-off |
| `.../06_Programmability/Procedures/Report/` | 1 | Report procedure |
| `.../06_Programmability/Views/` | 1 | View source |
| `.../08_Security/` | 13 | Security scripts; permissions are environment-specific |
| `.../09_Tests/` | 1 | Test script |
| `.../09_Tests/Fixtures/` | 2 | Test fixtures |
| `.../09_Tests/LegacyRegression/` | 1 | Legacy regression |
| `.../09_Tests/MES/` | 5 | MES tests |
| `.../09_Tests/Smoke/` | 1 | Smoke test |
| `.../90_Archive/PendingRetirement/` | 1 | Archived/pending retirement |
| `.../Tools/Repair/` | 2 | Repair tooling |
| **Total** | **848** | **747 `.sql`, 46 `.md`, 32 `.csv`, 2 `.json`, 1 `.log`, 2 `.ps1`, 15 `.py`, 3 `.txt`** |

### Static SQL token inventory

Regex scan over all SQL text (including comments, candidates, rollback scripts, dynamic SQL, and repeated definitions) found 433 distinct table-name tokens, 133 view-name tokens, 547 procedure-name tokens, 47 function-name tokens, 114 trigger-name tokens, and 2,267 constraint-name tokens. These are corpus token counts, not counts of unique deployable objects or live database objects. Definitions may be repeated/renamed by later migrations; dynamic SQL and synonyms limit static certainty.

## Business object inventory and three-way trace

The following are named source-corpus objects found for the scoped flows. This is a locator list, not a claim that every version is simultaneously deployed. Objects are listed by SQL kind so DBA/UAT can compare the live catalog.

### Named tables, views, procedures, functions, triggers, constraints

| Kind | Related names (representative names from SQL corpus) |
|---|---|
| Tables | `MES.FVN_ComponentPurchaseOrder`, `MES.FVN_ComponentPurchaseOrderLine`, `MES.FVN_ComponentReceipt`, `MES.FVN_ComponentLot`, `MES.FVN_MaterialLot`, `MES.FVN_HandlingUnit`, `MES.FVN_HandlingUnitContent`, `MES.FVN_HandlingUnitMaterialEvent`, `MES.FVN_ComponentDemandHeader`, `MES.FVN_ComponentDemandLine`, `MES.FVN_ComponentDemandReview`, `MES.FVN_ComponentRequest`, `MES.FVN_ComponentIssue`, `MES.FVN_ProductionPlan`, `MES.FVN_ProductionPlanLine`, `MES.FVN_ProductionOrder`, `MES.FVN_ProductionOrderMaterial`, `MES.FVN_ProductionLot`, `MES.FVN_ProductionOperationExecution`, `MES.FVN_ProductionOperationTransfer`, `MES.FVN_ProductionOutputDistribution`, `MES.FVN_ProductionOutputDistributionLine`, `MES.FVN_ProductionOutputCarton`, `MES.FVN_ProductionOutputReceipt`, `MES.FVN_InventoryTransaction`, `MES.FVN_InventoryBalance`, `MES.FVN_CustomerOrderPartRequest`, `MES.FVN_CustomerOrderPartRequestIssueLine`, `MES.FVN_DeliverySession`, `MES.FVN_DeliverySessionLine`, `MES.FVN_DeliveryAllocation`, `MES.FVN_DeliveryScan`, `MES.FVN_WhComponentVoucher`, `IFS.FVN_InventoryPart`, `IFS.FVN_SalesPart`, `IFS.FVN_Customer`, `IFS.FVN_Site`, `IFS.FVN_WorkCenter`, `IFS.FVN_ProductionLinePart`, `MES.FVN_AiForecast`, `MES.FVN_AiRiskPrediction`, `MES.FVN_AiDemandReference`, `MES.FVN_AiUnansweredQuestion`. |
| Views | `MES.vw_FVN_HandlingUnitWipBalance`, `MES.vw_FVN_HandlingUnitCurrent`, `MES.vw_FVN_ComponentDemandLineTrackingPolicy`, `MES.vw_FVN_ComponentStockReconciliation`, `MES.vw_FVN_ProductionLotComponentReconciliation`, `MES.vw_FVN_ProductionLotFgReconciliation`, `MES.vw_FVN_ProductionOutputReceiptStatus`, `MES.vw_FVN_FgCartonBalance`, `MES.vw_FVN_CustomerOrderPartRequestReconciliation`, `MES.vw_FVN_CustomerOrderPartIssueDelivery`, `MES.vw_FVN_DeliveredLot`, `MES.vw_FVN_IfsMasterMapHub`, `MES.vw_FVN_IfsSalesMapHub`, `MES.vw_FVN_IfsLineCodeStatus`, `MES.vw_FVN_AiPlannedMaterialDemand7d`, `MES.vw_FVN_AiShortageRisk7d`, `MES.vw_FVN_AiDeliveryRiskFeatures`, `dbo.vFVN_PCTP_SlotInventory`, `dbo.vFVN_STOCKTP`. |
| Procedures | `MES.usp_FVN_ComponentReceipt_PostScheduled`, `MES.usp_FVN_ComponentIssue_ResolveHandlingUnit`, `MES.usp_FVN_ComponentIssue_PostHandlingUnit`, `MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit`, `MES.usp_FVN_ComponentDemandReview_Open`, `MES.usp_FVN_ComponentDemandReview_Submit`, `MES.usp_FVN_GenerateComponentDemand`, `MES.usp_FVN_GenerateManualComponentDemand`, `MES.usp_FVN_ProductionPlan_Firm`, `MES.usp_FVN_ProductionOrder_CreateFromPlan`, `MES.usp_FVN_ProductionLot_Create`, `MES.usp_FVN_ProductionOperation_Complete`, `MES.usp_FVN_ProductionOutputDistribution_Save`, `MES.usp_FVN_ProductionOutput_ReceiptClaim`, `MES.usp_FVN_ProductionOutput_ReceiptComplete`, `MES.usp_FVN_WhVoucher_ResolveReturnCarton`, `MES.usp_FVN_WhVoucher_PostCarton`, `MES.usp_FVN_ComponentNgReturn_ReceiveWip`, `MES.usp_FVN_ComponentReplacement_IssueHandlingUnit`, `MES.usp_FVN_DeliverySession_ReadModel`, `MES.usp_FVN_Delivery_ScanAndAllocate`, `MES.usp_FVN_Delivery_Confirm`, `dbo.usp_FVN_Delivery_ConfirmStock`, `dbo.usp_FVN_Delivery_ConfirmStockPlan`, `IFS.usp_ApplyInventoryPartDefaultLocationBatch`, `IFS.usp_ApplySalesPartBatch`, `MES.usp_FVN_AI_Nightly`, `MES.usp_FVN_AI_ForecastRun`, `MES.usp_FVN_AI_DeliveryRisk_Generate`. |
| Functions | `MES.fn_FVN_ComponentDemandNet`, `MES.fn_FVN_ComponentDemandLineShortage`, `MES.fn_FVN_ProductionPartTrackingMode`, `MES.ufn_FVN_ComponentLotFifoDate`, `MES.ufn_FVN_FgLotFifoKey`, `MES.fn_FVN_StockPartOfCustomerPart`, `MES.fn_FVN_StockPartCandidates`, `MES.fn_FVN_DeliveryPartCheck`, `MES.fn_FVN_ProductionOutput_Destination`, `MES.ufn_FVN_QrV3Check`, `MES.ufn_FVN_QrV3Json`, `MES.ufn_FVN_QrV3SingleLotMatches`, `dbo.ufn_FVN_FifoDecision`, `dbo.FVN_fn_DeliveryKey`. |
| Triggers | `MES.tr_FVN_ComponentPO_ReceiptWorkflow`, `MES.tr_FVN_ComponentReceiptLine_PoOpenGuard`, `MES.tr_FVN_ComponentDemandLine_NetAgainstWip`, `MES.tr_FVN_ComponentRequest_BlockManualPlan`, `MES.tr_FVN_ComponentDemandReview_BlockManualPlan`, `MES.tr_FVN_ProductionPlan_GenerateComponentDemand`, `MES.tr_FVN_ProductionPlanLine_PartSourceGuard`, `MES.tr_FVN_ProductionOrder_RequireFirmPlan`, `MES.tr_FVN_ProductionOrder_RequireFulfilledDemand`, `MES.tr_FVN_ProductionOperationExecution_WorkflowSync`, `MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced`, `MES.tr_FVN_ProductionOutputReceipt_IfsOutbox`, `MES.tr_FVN_DeliveryAllocation_HandlingUnitShip`, `MES.TR_FVN_InventoryBalance_OutputHold`, `dbo.TR_FVN_STOCKTP_NoQuantityWrite`. |
| Constraints / indexes | `CK_FVN_ProductionPlanLine_ProductPartSource`, `CK_FVN_ComponentDemandLine_Qty`, `CK_FVN_ComponentDemand_Status`, `UQ_FVN_ComponentDemand_PlanLine`, `UQ_FVN_ComponentIssueLine_Idempotency`, `UQ_FVN_HandlingUnit_Qr` (**preserved**), `UQ_FVN_HandlingUnitContent_HuLot`, `CK_FVN_HandlingUnit_Status`, `CK_FVN_InventoryBalance_SlotId`, `UQ_MES_ProductionOrder` (SiteCode, OrderNo), `UQ_FVN_OperationExecution_LotStep`, `UQ_FVN_OutputReceipt_Idempotency`, `UQ_FVN_OutputReceipt_InventoryTxn`, `CK_FVN_DeliveryAllocation_Status`, `CK_FVN_DeliveryAllocation_StockState`, `UQ_FVN_DeliveryScan_SessionScan`, `UQ_FVN_CustomerOrderPartRequest_Idempotency`, `UQ_FVN_CORQIssue_InventoryTxn`, `CK_FVN_ProductionLot_Qty`, `CK_FVN_ProductionOutputDistributionLine_Received`. Constraint names are static corpus hits; compare exact live definitions before UAT. |

Object-family lists above were collected by searching migration definitions and programmable SQL, then checked against C# literal calls for the primary flow procedures. Dynamic migration-generated definitions and old aliases can add versions; this is why the read-only QA catalog capture is still required.

| Domain | SQL objects and source families | C# owner / call surface | Markdown contract / audit finding |
|---|---|---|---|
| Component PO, receipt, HU, LOT/FIFO | `MES.FVN_ComponentPurchaseOrder*`, `FVN_ComponentLot`, `FVN_MaterialLot`, `FVN_HandlingUnit`, `FVN_InventoryTransaction`, `FVN_InventoryBalance`; `usp_FVN_ComponentReceipt_*`, `usp_FVN_ComponentIssue_*`, `usp_FVN_HandlingUnit_GetMaterialBalance`, `vw_FVN_HandlingUnitWipBalance`; migrations 031–033, 186, later FIFO/receipt contracts | `ComponentReceivingService/Repository`, `ComponentDemandService/Repository`, `WarehouseVoucherRepository`, HU read/operation services | E2E §DEEP_TRACE_MATRIX chặng 1. Confirmed QR parameter mismatch: source procedures use 120 while codec max is 850. C# now rejects >120 before SQL. FIFO and same-LOT runtime proof remains UAT-required. |
| Demand, ProductPartSource, FIRM | `FVN_ProductionPlan/Line`, `FVN_ComponentDemandHeader/Line`, `FVN_ComponentDemandReview*`; `usp_FVN_ProductionPlan_Firm`, demand expansion and review procedures; views for demand/BOM; migrations 038, 181, 187–190, 337 and guards 402–404 | `ProductionWorkflow*`, `ProductionPlanRepository`, `ComponentRequestService/Repository`, `FormMesProductionControlTower` | FIRM produces demand snapshot; authorized Control Tower review creates requests. FIRM is not a warehouse issue. `ProductPartSource` remains on plan line and guards remain unchanged. |
| Production order, LOT, material consume, OK/NG | `FVN_ProductionOrder`, `FVN_ProductionLot`, `FVN_ProductionOrderMaterial`, operation execution/transfer and material events; `usp_FVN_ProductionOrder_CreateFromPlan`, `usp_FVN_ProductionLot_Create`, `usp_FVN_ProductionMaterial_ConsumeHandlingUnit`, operation-complete procedures; migrations 034, 190, 192, 196 and routing revisions | `ProductionExecutionService/Repository`, `FormDieuHanhSanXuat` | CreateFromPlan's current source body returns RELEASED (migration 190 rework); unique Site+OrderNo is database-backed. DIRECT vs VIA_WIP is routing/ledger behavior. Verify live proc and UOM on disposable UAT. |
| FG receiving and HU v3 | Output distribution/carton/receipt tables, `FVN_InventoryTransaction/Balance`; `usp_FVN_ProductionOutputDistribution_Save` and receipt claim/complete path; migrations 094, 250 and later output work | `ProductionOutputReceivingService/Repository`, distribution forms | FG receipt is a canonical WIP→FG movement; receipt/output rows are evidence, not additive ledgers. HU v3 and `FVN3C|` contract are preserved. Do not infer QR category. |
| Delivery and trace | `FVN_DeliverySession/Line/Allocation`, queue/command ledger and inventory transaction; `usp_FVN_Delivery_ConfirmStockPlan`, `dbo.usp_FVN_Delivery_ConfirmStock`, MES session confirm/read-model procedures; migrations 088, 095, 107–119, 141, 143, 170 | delivery session/read-model, upload, QR scan/claim, allocation and confirmation repositories | Only posted allocation with its delivery ISSUE changes stock. Queue, reserved, allocated, shipped counters and outbox are not extra stock. Compare Site+Part+MaterialLotId+Location+StockState+UOM. |
| Stock and warehouse | `MES.FVN_InventoryBalance`, `FVN_InventoryTransaction`, `FVN_MaterialLot`, slot/area/location maps, canonical inventory views and reconciliation procedures; migrations 002, 019, 025–026, 083, 093, 096, 108 | KhoCore command boundary, component voucher repositories, stock/reconciliation read models | Balance projection is quantity authority. No direct edit to balance; no summing source events as a second ledger. KhoCore is hands-off. |
| IFS/master/maps | `IFS.FVN_InventoryPart`, IFS staging/apply tables, site/customer/sales-part/warehouse/location/work-center maps, `FVN_ItemIdentity`; sync and map procedures/views; migrations 012, 027–030, 067–090, 097–106, 120–127 | IFS sync repositories, master-data map screens and query services | IFS is read-only source; identity is `(SiteCode, PartNo)` where applicable. Cross-site mapping must fail closed. Compare exact SQL parameter names/types for environment-specific map calls before UAT. |
| AI | AI prompts/assist/usage/audit/config objects and their procedures are present in migration/programmability corpus; classify by the corresponding `AI`/`Assist` token references and migration history rather than treating diagnostics as deployed objects | AI/assistant services and UI under `PCTP` | Documentation must not treat generated recommendations as stock or authoritative MES transitions. No DB runtime verification was performed in this audit. |

## Confirmed SQL ↔ C# ↔ Markdown mismatch

| SQL evidence | C# evidence / fix | Markdown evidence / fix | Status and risk |
|---|---|---|---|
| Nine MES procedures declare `@HandlingUnitQrPayload nvarchar(120)`: `ComponentIssue_ResolveHandlingUnit`, `HandlingUnit_GetMaterialBalance`, `ComponentIssue_PostHandlingUnit`, `ProductionMaterial_ConsumeHandlingUnit`, `HandlingUnit_WipOpeningBalance` (186); `WhVoucher_ResolveReturnCarton`, `WhVoucher_PostCarton` (196); `ComponentNgReturn_ReceiveWip`, `ComponentReplacement_IssueHandlingUnit` (192). Migration 310 redefines the component issue posting body without widening its parameter. | Eight C# call sites had used `FvnLabelCodec.MaxQrLength` (850). New `LegacySqlHuQrParameterGuard` runs before each bound call and parameter size is now 120. No direct C# literal caller for `HandlingUnit_WipOpeningBalance` was found. Project explicitly includes helper. | E2E and MENU audit now state that >120 is blocked and reference the DBA proposal and read-only verifier. | **FIXED in C# fail-safe; BLOCKED for long QR operational support** until forward SQL patch and UAT. Truncation could resolve the wrong or no HU. No existing QR implementation or migration was edited. |
| `MES.usp_FVN_ComponentIssue_PostHandlingUnit` has later body patches (196/310) but retains the 186 parameter signature. Replacement/NG and voucher paths have independent 120 declarations. | Exact mapped caller list is in patch proposal. | `docs/sql-audit/PATCH_PROPOSALS.md` captures proposed ALTER scope and required UAT; `Verify_HuQrProcedureParameterWidths_READONLY.sql` checks live signature without writes. | DBA must compare current live definitions before new forward migration; do not replay historical SQL. |

## Guard/schema conflict register

| Area | Preserved contract | Audit disposition |
|---|---|---|
| Product source | `MES.FVN_ProductionPlanLine.ProductPartSource` | Keep column and 337/402–404 source guards; no proposed removal or bypass. |
| HU v3 / QR | `FVN3C|`, existing `@PalletQr`, `UQ_FVN_HandlingUnit_Qr`, `LabelId`, migrations 386–394 | Hands-off. Width mismatch concerns separate `@HandlingUnitQrPayload` SP parameter declarations only; helper prevents truncation. |
| Migration history | KhoCore, ReceiptComplete, migration 337 except pre-existing repair 403, 386–394, guards 402–404 | No edits. Any needed SQL change is forward-only proposal plus DBA/UAT. |
| Stock | Inventory transaction + balance projection | Do not add a parallel table/ledger or directly set balance. Reconciliation grouped by Site, Part, MaterialLot, location/state and UOM. |

## Patch proposals for locked/history SQL

See [`docs/sql-audit/PATCH_PROPOSALS.md`](docs/sql-audit/PATCH_PROPOSALS.md). Proposal P-001 is to widen nine `@HandlingUnitQrPayload` procedure parameters in a new forward migration after DBA review, preserving procedure bodies and all guards. The companion verifier is SELECT-only. No proposed statement should be applied to a real database from this audit.

## Verification boundary

Build and source checks prove compile-time integration only. There was no real DB access, migration run, SQL Server metadata capture, or business fixture execution. The read-only verifier must be run against the intended QA database; full pass requires a disposable FVN_PCTP fixture and the UAT sequence already in `E2E_BUSINESS_FLOW_AUDIT.md`.

## DBA_UAT_HANDOFF

All QR cases below are **BLOCKED for payloads over 120 characters** until a reviewed forward SQL patch is deployed in disposable QA and verified. The eight C# callers use `LegacySqlHuQrParameterGuard`; the ninth SP currently has no direct C# literal caller.

| SP | Source | C# caller / guard |
|---|---|---|
| `MES.usp_FVN_ComponentIssue_ResolveHandlingUnit` | 186 | `ComponentDemandRepository.GetHandlingUnitForIssue`; `WarehouseVoucherRepository.ResolveIssueCarton` — guarded |
| `MES.usp_FVN_HandlingUnit_GetMaterialBalance` | 186 | `ComponentDemandRepository.GetHandlingUnitMaterialBalance` — guarded |
| `MES.usp_FVN_ComponentIssue_PostHandlingUnit` | 186, body revisions 196/310 | `ComponentDemandRepository.PostIssueHandlingUnit` — guarded |
| `MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit` | 186, body revision 196 | `ProductionExecutionRepository.ConsumeMaterialByQr` — guarded |
| `MES.usp_FVN_HandlingUnit_WipOpeningBalance` | 186 | No direct C# caller found in static call-site review |
| `MES.usp_FVN_WhVoucher_ResolveReturnCarton` | 196 | `WarehouseVoucherRepository.ResolveReturnCarton` — guarded |
| `MES.usp_FVN_WhVoucher_PostCarton` | 196 | `WarehouseVoucherRepository.PostCarton` — guarded |
| `MES.usp_FVN_ComponentNgReturn_ReceiveWip` | 192 | `ComponentNgReturnService.ReceiveWip` — guarded |
| `MES.usp_FVN_ComponentReplacement_IssueHandlingUnit` | 192 | `ComponentNgReturnService.IssueReplacement` — guarded |

Patch proposal: [`docs/sql-audit/PATCH_PROPOSALS.md`](docs/sql-audit/PATCH_PROPOSALS.md). Read-only live signature verifier: [`docs/sql-audit/Verify_HuQrProcedureParameterWidths_READONLY.sql`](docs/sql-audit/Verify_HuQrProcedureParameterWidths_READONLY.sql). Run the verifier against the intended QA database before any forward patch; never replay historical migrations as a repair.

### UAT sequence and acceptance

1. **Linh kiện:** in disposable QA seed PO schedule, two component LOTs with known FIFO order, HU and one exact Site/Part/UOM. Receipt then issue a partial quantity to WIP. Recheck LOT identity, Site, quantity and movement rows with read-only queries; retry the same idempotency key. Accept only exact FIFO/LOT, one posting per key, correct PART decrease/WIP increase, and explicit rejection for wrong Site or missing LOT. QR >120 must be rejected by the current application guard before SQL.
2. **FIRM/Demand:** create an eligible plan line with verified `ProductPartSource`, BOM and mappings; FIRM once, then refresh/retry and review demand in Control Tower with authorized test role. Accept one demand snapshot per line, correct component/UOM quantities, no duplicate request on retry, and SQL status/guard evidence matching the application. Missing source/BOM or unauthorized review must fail closed.
3. **MES/OK-NG/FG:** select the same FIRM line/Site, create an order with unique `OrderNo`, verify current SQL status, create LOT, consume exact component LOTs, and run both DIRECT and VIA_WIP routing cases. Record OK and NG; distribute and receive FG in HU v3. Accept same Site/PlanLine, duplicate OrderNo rejection, consumption idempotency, DIRECT without an extra WIP movement, VIA_WIP with expected ledger movement, `OK + NG <= input`, NG excluded from FG, and exactly one WIP→FG receipt transaction.
4. **Giao hàng:** upload a test order, create the delivery session/queue, allocate exact FG QR/LOT and confirm once; replay the same confirmation. Accept one posted delivery ISSUE per allocation, exact QR/LOT trace, correct Site/Part/UOM and balance decrease; queue/outbox/reservation counters must not be counted as additional stock.

**Overall acceptance:** all four stages pass on an isolated disposable database; read-only before/after evidence reconciles by `Site + Part + MaterialLotId/LotNo + Location + StockState + UOM`; repeated requests do not post twice; no cross-Site, wrong LOT, missing mapping, or QR truncation is accepted. Any discrepancy, unavailable live signature, or long QR case before approved SQL patch remains BLOCKED. Cleanup only by fixture rollback or disposable database reset; do not manually edit inventory balances or run this sequence on a real/shared DB.
