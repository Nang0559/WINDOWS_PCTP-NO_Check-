# FG Receipt and Delivery E2E Audit

Date: 2026-12-23  
Branch: `ai/auto-fix-review`

## Result

| Slice | Status | Code / SQL evidence | E2E boundary |
|---|---|---|---|
| Production output, package and HU creation | PASS (source contract) | `MES.FVN_ProductionOutput*`, `MES.FVN_FgLot*`, `MES.FVN_HandlingUnit*`; package/output migrations 250–258 and later carton/lot repairs 290–313, 335, 386, 391, 393–394 | The full production execution and packaging path requires an isolated DB fixture to prove rows and quantities end-to-end. |
| FG receipt lookup and slot guard | PASS (source contract) | `ProductionOutputReceivingService.GetHandlingUnitCartonsForReceiving`, `GetHandlingUnitReceivingSlots`; `usp_FVN_ProductionOutput_PalletCartonsForReceipt`, `usp_FVN_ProductionOutput_ReceivingSlots`; migrations 332–334, 393–394 | SQL objects are not executed against a DB in this task. |
| FG receipt posting and idempotency | PASS (source contract) | `ProductionOutputReceivingService.ReceiveHandlingUnit`; carton claim (`ReceiptClaim` or `ReceiptClaimCartonOnly`), canonical `MesStockBalanceRepository` MOVE WIP → FG slot, then `usp_FVN_ProductionOutput_ReceiptComplete` inside one `UnitOfWork` | No claim/write was run against a database. Hands-off claim/complete and KhoCore behavior remains untouched. |
| HU v3 identity | PASS (contract preserved) | C# passes `FvnLabelCodec.MaxQrLength` to the compatibility parameter `@PalletQr`; migrations 393–394 retain `@PalletQr`/`PalletQr` adapters and resolve carton-only HUs | QR, `LabelId`, and guards 402–404 were not edited. |
| Delivery session create/import and line mapping | PASS (source contract) | `DeliverySessionReadModelRepository.CreateSession`, `CreateSessionWithLines`, `ReplaceLines`; SQL session read-model chain from migration 137, profile guard 146 and lifecycle hardening 161 | Customer profile and order-source data need a DB fixture. |
| Delivery scan, allocation and rejection audit | PASS (source contract) | `ScanAndAllocate` calls `MES.usp_FVN_Delivery_ScanAndAllocate`; rejected scan logging calls `usp_FVN_Delivery_LogRejectedScan`; scan failure remains visible if rejection logging also fails | Requires a test DB to prove lock/race and exact HU/LOT allocation behavior. |
| Delivery preflight, confirm, cancel and trace | PASS (source contract) | `Preflight`, `Confirm`, `Cancel`, `LoadTimeline`; SQL `usp_FVN_Delivery_Preflight`, `usp_FVN_Delivery_Confirm`, `usp_FVN_Delivery_CancelSession`, `usp_FVN_DeliverySession_Timeline`; migration 322 timeline is read-only | Confirm is SQL-idempotent per session/allocation and repository retries deadlock; actual stock and outbox rows need DB UAT. |

## E2E contract trace

### FG receiving

1. Production output/package generation persists LOT, distribution and HU/carton rows. The receipt screen delegates lookup, receiving-slot lookup and posting to `PCTP/Modules/MesPlanning/ProductionOutputReceivingService.cs`.
2. Before writes, the service establishes `ActiveSiteStore` scope and demands `WAREHOUSE.RECEIPT` `CONFIRM`. SQL re-resolves the package under transaction; the C# lookup result is not trusted as the posting payload.
3. Each pending carton is claimed with a carton-specific idempotency key. Package mode selects the carton-only or pallet-backed claim procedure. A zero-remaining carton is counted as already received and does not post again.
4. The claimed quantity posts through the canonical inventory balance repository as a WIP-to-FG-slot movement. `ReceiptComplete` and the claim use the same UnitOfWork transaction. Any error rolls back the transaction and is rethrown.
5. The compatibility columns/parameter names `@PalletQr` and `PalletQr` are kept for SQL 393/394. The payload can still be a carton HU QR; v3 length is passed through the existing codec limit.

### Delivery

1. `DeliverySessionReadModelRepository` creates a session and replaces lines through the session SQL contract. The SQL create guard requires an active profile for the exact Site/customer/mode/source combination (migration 146).
2. Scan/allocation is session-line scoped. A failed scan is logged where possible and the original SQL error is rethrown; logging failure does not turn a rejected scan into success.
3. Preflight exposes confirmability and partial-delivery state. Confirm is idempotent per session/allocation in SQL; the repository only retries deadlock errors. Cancel and stale-session release use their dedicated session operations.
4. Read model and timeline return session-scoped history. Migration 322 documents timeline as read-only and includes scan/allocation/posting events.

### Tables and guards in the reviewed path

FG: `FVN_ProductionOutput*`, `FVN_FgLot*`, `FVN_HandlingUnit*`, `FVN_InventoryBalance`, `FVN_InventoryTransaction`, `FVN_Slot`, receipt/claim and IFS outbox rows. Delivery: `FVN_DeliverySession`, `FVN_DeliverySessionLine`, `FVN_DeliveryScan`, `FVN_DeliveryAllocation`, delivery posting/audit/outbox rows and configured customer profile. Authoritative schema details are versioned across the migrations cited above; use the verifier below against the target DB to report the deployed object/parameter surface.

## Decision Log

| Problem / options | Decision | Reason | Remaining risk / DBA confirmation |
|---|---|---|---|
| Whether to add a forward migration for FG/delivery | No migration added; keep current contracts and first verify deployed metadata with the read-only script and a test DB | No concrete schema or caller mismatch was found in the source. A speculative migration would raise deployment and data risk without evidence. | DBA should run the verifier on the intended test DB, compare migration ledger and inspect procedure definitions before UAT. |
| FG receipt idempotency and duplicate stock | Preserve carton-level claim + canonical movement + completion in one UnitOfWork | Existing design serializes claims and keeps the business receipt coupled to one stock movement; changing it risks duplicate stock or half-completed receipts. | Verify retry-after-commit, concurrent scan and multi-carton rollback with isolated DB fixtures. |
| Legacy `@PalletQr` name while QR may resolve carton HU | Preserve adapter contract | Migrations 393–394 explicitly support carton-only and pallet-backed packages while retaining the old parameter/result names. Renaming risks breaking historical callers and is prohibited by the hands-off QR scope. | Verify installed 393/394 definitions and v3 representative QR against test DB. |
| Delivery rejected-scan audit can itself fail | Keep original scan error authoritative and rethrow it | Prevents audit-write failure from masking the real rejection or appearing as a successful allocation. | Add an isolated SQL fault-injection case for reject-log unavailable. |
| No test DB credentials/fixture available in this execution | Do not call write procedures or claim DB E2E coverage | Respects the no-real-DB-write constraint and avoids unsafe guesses about the target environment. | QA/DBA must execute the UAT sequence in the isolated test DB below. |

## Read-only deployed SQL contract verifier

Run `SQL/FVN_PCTP/05_MES/Migrations/Diagnostics/FG_Delivery_E2E_Contract_READONLY.sql` on the isolated target DB. It reads `sys` metadata only; it does not execute business procedures or change data/schema. Missing objects/parameters are reported as `FAIL` for review, not repaired automatically.

## UAT sequence (isolated DB only)

1. Seed a dedicated site, product, production order, LOT, output distribution, pack spec and v3 carton HU. Snapshot balances and HU receipt state.
2. Receive one carton through the FG receipt UI, then retry the same QR/idempotency action. Confirm one claim, one MOVE, one completion, unchanged result on retry and correct Site/slot/LOT/quantity.
3. Prepare a delivery session from a dedicated customer order/profile. Scan the v3 QR, check exact Site/Part/LOT allocation and preflight; reject an invalid QR and verify rejection audit.
4. Confirm delivery and retry confirmation. Check one issue per allocation, correct delivered quantity, HU lifecycle, workflow/audit/outbox events and read-only timeline. Cancel a separate unconfirmed session and verify reservation release.
5. Compare before/after balances by `SiteCode + PartNo + LotNo + SlotId`: FG receipt must move quantity from WIP to FG once; confirmed delivery must reduce the allocated FG quantity once. Clean only the dedicated fixture using the approved test reset procedure.

## Validation

- Application isolated Release build: see final turn result.
- Test project compiled to the isolated output with 0 compiler errors. Focused xUnit invocation reached testhost launch but the isolated output lacks `Microsoft.TestPlatform.CoreUtilities.dll`; VSTest then waits for a host handshake and never reports results. A normal project output attempt is blocked by access denied while copying into the existing `PCTP.QC.Tests/bin/Release/net10.0` directory. No test pass is claimed; QA should run with a clean writable output directory or repair that directory's permissions, then rerun the focused filter.
- No DB procedure was executed.
