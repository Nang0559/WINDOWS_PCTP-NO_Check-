# Unified Handling Unit Lifecycle — Phase 1 Design

**Status:** Phase 1 schema foundation committed; first label-print workflow procedures and C# service facade added as Phase 1 follow-on. Existing print screens are not yet wired to the audit API.
**Target:** SQL Server 2016 RTM-GDR, compatibility level 130.
**Scope:** Finished goods and components use one Handling Unit identity/lifecycle model. This phase does not change stock balances, existing QR payloads, receiving, issuing, delivery, or printing code.

## 1. Decisions

1. A physical carton has one stable `HandlingUnitId` and one canonical QR identity.
2. A QR label is a replaceable physical representation of that identity. Reprinting a torn, faded, unreadable, or lost label reuses the same `QrPayload`; it must not create a new HU, change stock, or change LOT lineage.
3. Every print request is auditable: original/reprint purpose, reason, user, UTC time, printer/workstation, template/version, copy count, result, and the HU QR snapshot.
4. Business lifecycle is separate from the existing physical carton state `OPEN/SEALED/SHIPPED/VOID`. `SEALED` means physically packed; it does not mean received into stock.
5. One HU may contain multiple LOT lines, but only one Site and one PartNo. Each content line identifies one `MaterialLotId` and quantity.
6. `MES.FVN_InventoryBalance` remains the sole current stock-quantity authority. HU content/operation lines provide carton allocation and genealogy; they are not a second inventory balance.
7. Every split/merge is a persisted operation with source and output HU/LOT/quantity lines. The sum of source quantities must equal the sum of output quantities, adjusted only by an explicitly documented disposition. Posting logic will enforce this in the later transformation phase.
8. FIFO is selected and enforced against eligible canonical stock in SQL. UI selection cannot override FIFO.
9. Legacy QR formats are aliases that resolve to the same HU. A migration must not force all existing component labels to be reprinted as `FVN-HU:` labels.

## 2. Current repository findings

### 2.1 Shared HU base (migration 155)

- `MES.FVN_HandlingUnit` already provides `HandlingUnitId`, `HandlingUnitUid`, site, container code, QR payload, physical type/status and timestamps.
- `MES.FVN_HandlingUnitContent` currently has `UQ_FVN_HandlingUnitContent_OneLot UNIQUE(HandlingUnitId)`. This enforces one content row/one LOT per HU.
- `usp_FVN_HandlingUnit_AddLot` rejects a second MaterialLot in the same HU.
- The current label view joins this one-row content model.

**Consequence:** the current content table cannot represent a combined carton containing LOT1=50 and LOT2=30. Do not drop the unique constraint in isolation: multiple existing views, procedures and C# readers assume one content row.

### 2.2 Finished goods (migrations 250–252, 290–292)

- Production output distribution and destination routing already exist.
- Migration 251 creates a parent production-output voucher, pallet rows, carton rows and one HU per carton. It creates/seals HU at package build time.
- Migration 252 supports receipt claims and partial receipt quantities per carton, posting WIP-to-FG through the canonical stock movement path.
- The current receipt path uses both voucher/pallet QR and carton QR. It records receipt rows and inventory transaction references.
- Migration 290/291 implement an earlier FG combine/print workflow; the combine plan is based on delivery allocation and does not create a multi-LOT output HU. That does not meet the agreed pre-delivery physical carton combine flow.
- Production label report code exists, but repository review did not find a durable per-HU original/reprint print history contract.

**Consequence:** retain voucher/pallet/carton as source documents and packaging structure. The HU remains the unique carton identity. Phase 2 must add an explicit production-created / awaiting-receipt lifecycle and a receipt worklist; receipt must update the parent voucher and each affected HU consistently.

### 2.3 Components (migrations 224, 226, 233, 234)

- Migration 224 creates/finds a HU from the existing component tem QR during receipt. This preserves the existing `FVN1|...` payload and maps it to the shared HU table.
- Migration 226 adds split/merge lineage events, but limits a merge to the same Site + Part + MaterialLot and does not create a mixed-LOT HU.
- Migrations 233/234 add manual combine, tem numbering and status controls, but the current workflow is not the same as a physical output HU containing multiple LOT lines.
- Component HU QR and FG `FVN-HU:` QR therefore differ in format, even though both can resolve to one HU.

**Consequence:** preserve existing component QR payloads as aliases/identities. Move component split/merge to the shared operation model only after the common content-line and lifecycle contract is adopted.

### 2.4 Inventory and genealogy

- `MES.FVN_MaterialLot` remains the stable LOT identity.
- `MES.FVN_InventoryBalance` is the current quantity authority.
- `MES.FVN_InventoryTransaction` is the immutable inventory movement ledger.
- Existing HU material events are useful for component WIP events but are not a complete cross-domain lifecycle/label-print ledger.

## 3. Target logical model

| Object | Responsibility |
|---|---|
| `MES.FVN_HandlingUnit` | Stable physical carton identity and canonical QR |
| `MES.FVN_HandlingUnitContent` (legacy) | Existing single-LOT compatibility surface; do not break during Phase 1 |
| `MES.FVN_HandlingUnitOperation` | Business operation header: create, receive, split, merge, issue, ship, void, reconcile |
| `MES.FVN_HandlingUnitOperationLine` | Source/output HU + MaterialLot + Part + quantity lineage |
| `MES.FVN_HandlingUnitLifecycle` | Current business lifecycle state, separate from physical HU status |
| `MES.FVN_HandlingUnitLifecycleEvent` | Append-only lifecycle transitions and audit evidence |
| `MES.FVN_HandlingUnitLabelPrint` | Original/reprint request and print-result history for a HU label |

### Content model transition

The final target is a multi-row-per-HU content model keyed by HU + MaterialLot (and PartNo validation), allowing multiple LOTs in one physical carton. Phase 1 intentionally does not replace or dual-write the legacy content table. Before cutover, Phase 2/3 must:
- inventory every SQL object and C# caller that reads/writes `FVN_HandlingUnitContent`;
- add and backfill the normalized content lines with a reconciliation report;
- update views/procedures/repositories to aggregate or return content lines;
- verify one PartNo per HU, one row per HU+MaterialLot, positive quantities and exact reconciliation to source rows;
- only then retire the one-LOT unique constraint in a separate reviewed migration.

## 4. Lifecycle contract

Business states:

| State | Meaning |
|---|---|
| `LEGACY_UNCLASSIFIED` | Existing HU imported into the new audit foundation; operational state not inferred |
| `CREATED` | HU identity created, not yet released for warehouse receipt |
| `AWAITING_RECEIPT` | Production has released the carton/voucher to the warehouse |
| `IN_STOCK` | Warehouse receipt posted and HU is eligible subject to stock/FIFO checks |
| `RESERVED` | Temporarily reserved by a posted/active business workflow |
| `CONSUMED` | All quantity consumed by production or another internal process |
| `SHIPPED` | Finished goods carton shipment posted |
| `HOLD` | Explicitly blocked pending review |
| `VOID` | Invalidated through a controlled, audited action |

Typical transitions:
- FG: CREATED → AWAITING_RECEIPT → IN_STOCK → SHIPPED.
- Component: existing tem receipt creates/resolves HU → IN_STOCK → RESERVED → CONSUMED (or returned/released through a documented event).
- Split/merge: source HU becomes retired/consumed for the transferred quantity; every residual and output physical carton receives a new HU identity and QR. A partially used source QR must never continue to represent a different quantity.
- A partial warehouse receipt is represented at voucher/carton receipt-line level; it must not falsely mark an unreceived quantity as received.

The lifecycle current-state row is a projection. The event table is the audit history. Quantity movements remain reconciled to inventory ledger and HU content operations; lifecycle events do not replace inventory transactions.

## 5. Label identity and reprint contract

- First print: `PrintPurpose=ORIGINAL`.
- Reprint reasons: `DAMAGED`, `FADED`, `UNREADABLE`, `LOST`, `PRINT_ERROR`, `OTHER`.
- Reprint must snapshot the current HU QR exactly. The reprint QR must equal the HU's existing QR; no new HU/QR is generated.
- Each request records template code/version, copy count, actor, UTC request time, printer, workstation, result and optional failure reason.
- A reprint references the prior print record when known. Existing labels printed before this feature may have no original print record; the first reprint can still be recorded with a reason and no predecessor.
- The reprint record must state what happened to the previous physical label: `REMOVED`, `DESTROYED`, `LOST`, or `NOT_PRESENT`. The SQL constraint does not allow a reprint to omit this disposition.
- A database trigger verifies that the QR snapshot equals the HU's existing QR and that any referenced prior print belongs to the same HU and QR.
- Reprinting does not alter lifecycle state, HU physical state, inventory balance, material content, LOT lineage or delivery allocation.
- The operator must remove/destroy the damaged label before applying the replacement. Multiple physical copies of one QR must not be left on different cartons.
- A QR identity compromise/rotation is a separate controlled migration with an alias/revocation design; it is not ordinary reprinting.

## 6. FIFO, quantity and duplicate safeguards

At posting time (not only preview):
- lock eligible HU and canonical inventory rows using SQL transaction locks;
- derive FIFO from the approved LOT receipt/production ordering rule;
- reject out-of-order/manual override;
- reject HU already shipped, consumed, void, on hold, reserved elsewhere or already claimed by another operation;
- use unique idempotency keys for operation and print requests;
- validate source quantity availability and one-Part-per-HU;
- enforce source/output quantity conservation;
- prevent the same active physical carton from being posted to two operations concurrently.

The exact FIFO sort key must be centralized and reused by automatic and manual combine. Phase 1 does not invent a new FIFO ordering; it records the requirement to reuse the established canonical MES FIFO rule.

## 7. Migration 293 scope and deployment safety

Migration 293 is additive. It creates:
- generic HU operation header/line tables;
- HU lifecycle current-state and append-only event tables;
- HU label print audit table.

It seeds existing HUs as `LEGACY_UNCLASSIFIED` and records a baseline event. It does **not** guess whether an existing HU is in stock, awaiting receipt, shipped, or consumed. It does not alter `FVN_HandlingUnit`, `FVN_HandlingUnitContent`, inventory balances, component receipt, production receipt, or existing QR payloads.

The migration requires migration 292 to be present in the target schema ledger. The target DB audit snapshot dated 2026-12-12 showed only migration 280 as latest at that time; therefore reconcile the live ledger and migrations 281–292 before applying 293. Do not run 293 until that check is complete.

Rollback is permitted only while all four new tables are empty of operational rows beyond the baseline state/event rows; the rollback script deliberately refuses to remove any populated operation, event, lifecycle, or print history. For a production deployment after application adoption, use a forward repair migration, not destructive rollback.

## 8. Phase gates

### Phase 1 — schema foundation

- [x] Inspect existing FG/component HU schemas and current constraints.
- [x] Define common operation, lifecycle, multi-LOT lineage and label reprint contracts.
- [x] Add additive SQL Server 2016 schema foundation and baseline legacy HUs as unclassified.
- [x] Add guarded rollback script.
- [x] Add migration 294 procedures for original/reprint request, print-result completion and HU QR print history.
- [x] Add a shared C# `PCTP.Shared.Labels.HandlingUnitLabelService` gateway for migration 294; retain FG facade methods as delegates only.
- [x] Add the shared service to the legacy non-SDK `PCTP.csproj` Compile list.
- [x] Add read-only precheck for migration 294.
- [x] Wire component PO LOT/carton labels and component split/residual HU carton labels to shared request → report print → completion; retain migration 215 claim only as an initial-print concurrency guard.
- [x] Register a component HU identity shell before its first label print; do not create HU content or inventory until receipt.
- [x] Make component receipt sync accept the pre-registered HU shell and add content only when receipt posts.
- [x] Wire FG production-output carton labels, FG HU packing labels and FG split-carton labels to the shared request → report print → completion API.
- [x] Capture template code/version, printer/workstation, original/reprint reason, previous-label disposition and terminal print result.
- [ ] Complete integration for the legacy ProductionOrderLabel QR format; its QR is not currently an HU QR and needs a reviewed LOT/HU mapping or retirement decision.
- [ ] Provide a dedicated shared label-history/reprint screen with QR search and human-readable reason/disposition selection (current entry points use validated code prompts).
- [ ] Apply migrations 293–295 against target SQL Server after ledger reconciliation and capture actual DDL/postcondition output.

### Phase 2 — production release and receipt
- Add lifecycle creation when production packaging creates each HU.
- Set AWAITING_RECEIPT on production release.
- Build warehouse worklist from outstanding voucher/carton quantities.
- On receipt, atomically post stock movement, receipt line and HU lifecycle transition.
- Support partial receipt without marking unreceived cartons/quantities as received.

### Phase 3 — shared content and split/merge
- Add normalized multi-LOT HU content and backfill/reconcile.
- Replace same-LOT-only component combine and old FG combine plan with common operation posting.
- Create new HU/QR for every output and residual physical carton.
- Enforce FIFO and conservation in SQL.

### Phase 4 — use, shipment and label printing
- Integrate component issue/production consumption and FG delivery with lifecycle.
- Wire every original/reprint print entry point to the migration 294 audit API; do not mark PRINTED until the print engine reports success.
- Provide reprint action by scanning/searching the existing HU; same QR only.
- Add duplicate, concurrency, audit and traceability tests.

## 9. Explicit non-goals in Phase 1

No change to existing QR payloads; no direct write to inventory balances from label printing; no dropping unique constraints; no automatic DDL on form open; no archive/partition work; no assumption that the target database has applied migrations 281–292.


## 10. Follow-on implementation notes (2026-12-13)

Migration 294 adds three stored procedures over the migration 293 print-audit table:
- `MES.usp_FVN_HandlingUnit_LabelPrintRequest`: resolves the existing HU by its current QR, validates ORIGINAL/REPRINT metadata, records an idempotent REQUESTED row, and returns the same HU QR snapshot. A referenced prior print must be a successful print for the same HU/QR.
- `MES.usp_FVN_HandlingUnit_LabelPrintComplete`: changes REQUESTED to PRINTED/FAILED/CANCELLED exactly once. PRINTED requires a printer name; FAILED requires a failure reason. A terminal result cannot be overwritten with a different result.
- `MES.usp_FVN_HandlingUnit_LabelPrintHistory`: reads print history for the supplied existing QR.

The shared C# gateway is `PCTP.Shared.Labels.HandlingUnitLabelService`. The existing `FgCartonService` methods are backward-compatible delegates to that shared implementation; they no longer own the database-call logic. The service is explicitly included in the old-style `PCTP.csproj` Compile list.

A source audit and follow-on implementation now show:
- FG production-output cartons use the CartonQrPayload / QrPayload HU identity. FormProductionOutputDistribution now requests and completes shared print records for each carton; the pallet voucher remains a separate document aggregate.
- FG packing-screen HU labels (FormHandlingUnitPacking) and FG split/residual carton labels (FormTachLotGiaoHang) now call the same shared request/complete/history service. The split-carton dataset exposes the QR in QRCODE, not QrPayload; the implementation uses the actual column.
- Component LOT/carton QR remains the existing FVN1|... payload. A critical timing issue was found: the old migration 224 created the HU only on receipt, although the supplier carton label is printed at PO release. Migration 295 adds MES.usp_FVN_HandlingUnit_EnsureLabelIdentity to register the HU header before first print, without HU content or inventory. The receipt helper now inserts content on first receipt or accumulates it for later partial receipts.
- Component PO carton print requests and component split/residual HU carton labels now use the shared API. Migration 295 updates label-data filtering and the original-print claim so a stale client cannot claim a carton after the shared audit records a successful original print. Migration 215 claim remains only as a concurrency guard; new component carton prints no longer write a second component-specific history row.
- Component combine QR FVNG|<id> is an operation/combined-label identity, not a carton HU. It remains outside the HU API until its aggregate is modeled explicitly; do not map it to a made-up HU.
- Component pallet QR FVN2|... is still a separate aggregate in MES.FVN_ComponentPallet. It is deliberately not passed to the HU API. A shared pallet-label lifecycle is still a separate follow-up decision.
- The older MES.FVN_ProductionOrderLabel carton QR format (LabelNo:PartNo:Date:Qty) is also not a HU QR and is not wired to the HU service yet. It needs a reviewed mapping to the canonical MaterialLot/HU or a retirement plan; do not silently create an unrelated HU for it.

The report print engine EndPrint event is used as the application-level signal that the print job was sent. It is not hardware-level proof that every physical label emerged correctly. The component PO flow additionally asks the operator to confirm that all labels were printed and readable. The recorded printer name is the workstation's configured default printer; a user-selected different printer in the preview may not be reflected until the DevExpress print API exposes that selection. Failed/cancelled outcomes are recorded; a dedicated human-friendly history/reprint screen remains to be built.

Migration 295 is additive and depends on 293, 294, 224, 222 and 063. Its read-only gate is 05_MES/Migrations/Diagnostics/295_PRECHECK_READONLY.sql. Migrations 293, 294 and 295 have not been executed against the live SQL Server. Do not apply 295 until the prechecks and ledger reconciliation are reviewed.

Migration 294 depends on migration 293. Neither 293 nor 294 has been executed against the live SQL Server. The read-only gate is `05_MES/Migrations/Diagnostics/294_PRECHECK_READONLY.sql`. Do not run migration 294 until the 293 precheck and deployment gate have been reviewed.
