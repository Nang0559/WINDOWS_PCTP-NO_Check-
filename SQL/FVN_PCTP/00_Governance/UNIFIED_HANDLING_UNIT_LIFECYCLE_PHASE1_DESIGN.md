# Unified Handling Unit Lifecycle — Phase 1 Design

**Status:** Phase 1 code and migrations 293–300 are under static closure review. The operational phase is **not accepted yet**: target SQL Server deployment, PRECHECK/APPLY/POSTCHECK evidence, DB57 reconciliation, and operator approval are still pending. The repository currently contains migrations 293–300; migration 301 is not present and must not be assumed.
**Target:** SQL Server 2016 RTM-GDR, compatibility level 130.
**Scope:** Finished goods and components use one HU identity/lifecycle model for cartons. Non-HU physical label identities (pallets, production-order labels and LOT-combine labels) use the same print journal through typed subject identities; they are not fabricated as HUs. Existing QR payloads and stock balances are preserved.

## 1. Decisions

1. A physical carton has one stable `HandlingUnitId` and one canonical QR identity.
2. A QR label is a replaceable physical representation of that identity. Reprinting a torn, faded, unreadable, or lost label reuses the same `QrPayload`; it must not create a new HU, change stock, or change LOT lineage.
3. Every print request is auditable: original/reprint purpose, reason, user, UTC time, printer/workstation, template/version, copy count, result, and the HU QR snapshot.
4. Business lifecycle is separate from the existing physical carton state `OPEN/SEALED/SHIPPED/VOID`. `SEALED` means physically packed; it does not mean received into stock.
5. Phase 1 invariant: one HU contains exactly one Site + one PartNo + one MaterialLotId. One LOT may be split across multiple HUs; one HU must never combine multiple LOTs.
6. `MES.FVN_InventoryBalance` remains the sole current stock-quantity authority. HU content/operation lines provide carton allocation and genealogy; they are not a second inventory balance.
7. Every permitted split/merge is a persisted operation with source and output HU/LOT/quantity lines. Phase 1 split/merge is same-Site, same-PartNo, same-MaterialLotId only. The sum of source quantities must equal the sum of output quantities, adjusted only by an explicitly documented disposition.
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
| `MES.FVN_HandlingUnitLabelPrint` | Shared original/reprint journal for typed label identities (HU, pallet, production-order label and LOT-combine) |

### Content model transition

The Phase 1 and currently approved operating model keeps one content row per HU, backed by `UQ_FVN_HandlingUnitContent_OneLot` and trigger protection. A multi-row/multi-LOT HU model is deferred and is not an automatic Phase 3 deliverable. Any future proposal requires a new business decision, schema design, complete reader/writer audit, and separate approval. Phase 1 must not dual-write or relax the one-LOT constraint. Before any future content-model change, the team must:
- inventory every SQL object and C# caller that reads/writes `FVN_HandlingUnitContent`;
- design any proposed change without weakening the currently approved one-LOT-per-HU rule;
- update and test every reader/writer before considering a separate migration;
- verify exact reconciliation to canonical inventory and source documents;
- obtain explicit approval before changing the invariant.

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

Migration 293 requires migration 292 to be present in the target schema ledger. A prior DB57 precheck supplied on 2026-12-13 reported `296_APPLIED=OK`; that is not a substitute for a fresh ledger/precheck on the disposable DB57 copy. Reconcile migrations 281–296 and their dependencies before proceeding with 297–300. The current repository has no migration 301.

Rollback must never infer or reconstruct prior procedure definitions or business data. Rollback entry points for 294, 295, 296, 299 and 300 now deliberately stop without DDL/DML because the migrations overwrite existing procedures and/or import history without storing complete trusted pre-migration snapshots. Use a verified database backup or a reviewed forward-fix.

## 8. Phase gates

### Phase 1 — schema foundation

- [x] Inspect existing FG/component HU schemas, QR formats, label histories and current constraints.
- [x] Define common HU identity, lifecycle, original/reprint, reason/disposition and print-result contracts.
- [x] Add additive SQL Server 2016 migrations 293–296 and read-only prechecks; keep source history tables and existing QR payloads.
- [x] Add guarded rollback for the initial 293 schema foundation. Migration 296 is forward-only after legacy audit import; do not delete copied or new print history.
- [x] Add HU request/complete/history procedures and generic typed-subject request/history procedures over the same print journal.
- [x] Add one shared C# `PCTP.Shared.Labels.HandlingUnitLabelService` gateway; FG facade methods delegate to it.
- [x] Add the shared service and history screen to the legacy non-SDK `PCTP.csproj` Compile list.
- [x] Register pre-printed component HU identity shells before the first print; do not create HU content or inventory until receipt.
- [x] Make component receipt sync accept a pre-registered HU shell and add/accumulate content only when receipt posts.
- [x] Wire component PO carton, component pallet, component split/residual carton and component LOT-combine labels to the shared journal.
- [x] Wire FG production-output carton, FG output pallet voucher, FG HU packing, FG split/residual carton, FG LOT-combine and ProductionOrderLabel carton/pallet print paths to the shared journal.
- [x] Preserve the existing FG LOT-combine printed QR as an immutable alias; do not replace it with the separate FVNF document QR.
- [x] Backfill legacy component/pallet/ProductionOrderLabel print history and legacy FG output package print status into the shared journal, marking unknown template versions and approximate timestamps explicitly.
- [x] Add a shared QR-search history screen across subject types; keep reprint action in the owning workflow so the exact original data/template is used.
- [x] Add contract tests for the shared SQL journal, subject identity validation, QR preservation and C# print entry points.
- [x] Retire the non-session TMPLOTGHEP print fallback; FG LOT-combine printing now requires a DeliverySession identity and shared audit.
- [ ] Reconcile the live migration ledger and dependencies before applying the currently present migration chain 293–300.
- [ ] Run PRECHECK → APPLY → POSTCHECK for each migration on a disposable DB57 copy; do not apply the package to production before all blockers are resolved.
- [ ] Review `LEGACY_UNCLASSIFIED` HU evidence and obtain named owner approval for each manual classification.
- [ ] Run end-to-end tests on the target SQL Server and verify physical printer selection/completion behavior.

### Phase 2 — production release and receipt
- Add lifecycle creation when production packaging creates each HU.
- Set AWAITING_RECEIPT on production release.
- Build warehouse worklist from outstanding voucher/carton quantities.
- On receipt, atomically post stock movement, receipt line and HU lifecycle transition.
- Support partial receipt without marking unreceived cartons/quantities as received.

### Phase 3 — controlled same-LOT split/merge
- Keep the one-LOT-per-HU invariant. Do not add normalized multi-LOT content in Phase 3 by default.
- Replace legacy split/merge paths with common operation posting while preserving same-Site/PartNo/MaterialLotId validation.
- Create new HU/QR for every output and residual physical carton.
- Enforce FIFO and conservation in SQL.

### Phase 4 — use, shipment and label printing
- Component issue/production consumption, FG delivery, lifecycle enforcement and shared label history are implemented in migrations 299–300; verify them on SQL Server before acceptance.
- Preserve original/reprint identity; reprint uses the same HU QR and records REPRINT history.
- Add/execute duplicate, concurrency, audit and traceability tests on the disposable database.

## 9. Explicit non-goals in Phase 1

No change to existing QR payloads; no direct write to inventory balances from label printing; no dropping unique constraints; no automatic DDL on form open; no archive/partition work; no assumption that the target database has applied migrations 281–292.


## 10. Phase 1 implementation notes (2026-12-13)

### Shared label identity and print journal

Migration 296 extends the existing `MES.FVN_HandlingUnitLabelPrint` table rather than creating independent component/FG histories. It adds `LabelSubjectType` + `LabelSubjectId` and supports:
- `HU`: component `FVN1|...` and FG `FVN-HU:...` carton QR identities.
- `COMPONENT_PALLET`: existing `FVN2|...` pallet identity.
- `PRODUCTION_ORDER_LABEL`: existing `LabelNo:PartNo:Date:Qty` carton/pallet identity.
- `FG_OUTPUT_PALLET`: existing output pallet QR.
- `COMPONENT_LOT_COMBINE`: existing `FVNG|...` operation label.
- `FG_LOT_COMBINE`: existing printed GHEPLOT QR, stored as immutable `PrintQrPayload` alias on the combine record. A persisted SHA-256 key prevents the same print QR from being assigned to two combine documents. The separate `FVNF|...` document QR is not substituted for the printed label QR.

All subjects use the same request → report print → completion → history API. Requests are serialized by subject, idempotent, and block duplicate ORIGINAL prints or a second request while one is still REQUESTED. Reprints require a reason and previous-label disposition, require a link to the prior successful print, and reference the same source identity/QR. `LEGACY_UNKNOWN` is accepted only when the replaced print row has legacy provenance.

### Actual print paths now connected

- Component PO carton, component pallet, component split/residual carton and component LOT-combine labels.
- FG production-output carton and pallet voucher, FG HU packing, FG split/residual carton and FG LOT-combine labels.
- ProductionOrderLabel carton and pallet labels.
- FG output reports are registered in the shared layout catalog; their template versions are recorded.
- Shared history form searches by the exact QR across all subject types. It is read-only; the operator starts reprint from the owning business workflow to preserve the right source data and report template.
- The old non-session TMPLOTGHEP print fallback is disabled. A DeliverySession is required for the new FG LOT-combine operation so the label has a durable source identity.

### Legacy audit import

Migration 296 copies existing component LOT, component pallet and ProductionOrderLabel print history into the shared journal and retains the original tables unchanged. It also imports FG output pallet/carton print state where the old voucher says `PackageStatus='PRINTED'`. That old workflow did not store per-label printer events; those imported rows use `LEGACY-UNKNOWN` template versions and `LegacySourceType` to identify their provenance. For output packages, `CreatedAtUtc` is only an approximate historical timestamp, not a proven physical print time. It imports issued component LOT-combine identities and FG LOT-combine print counts when a prior confirmed print timestamp exists. A non-issued component combine with no retained print history requires operator attestation before the first shared-journal reprint; the system does not invent an old print event.

Component LOT print history that has no HU is handled conservatively. Migration 296 may register an identity-only HU shell for a valid-QR, non-cancelled lot with zero received quantity; it creates no HU content, MaterialLot link or inventory transaction. If a received/cancelled lot or malformed QR has no HU, migration 296 stops and requires separate data reconciliation. The precheck lists every such row before deployment.

### Deployment and validation gate

Database execution status must be read from the current target ledger and fresh prechecks; repository contents alone do not prove which migrations have run. The user previously supplied a 297 precheck showing `296_APPLIED=OK`; that is historical evidence only and must be reconfirmed on the disposable DB57 copy before continuing. Do not apply 297–300 until each predecessor and precheck is verified:
- 293, 294, 295, 296, 297, 298, 299 in sequence;
- 063, 065, 224, 222;
- 251, 233, 290 and 291.

Read-only scripts:
- `05_MES/Migrations/Diagnostics/293_PRECHECK_READONLY.sql`
- `05_MES/Migrations/Diagnostics/294_PRECHECK_READONLY.sql`
- `05_MES/Migrations/Diagnostics/295_PRECHECK_READONLY.sql`
- `05_MES/Migrations/Diagnostics/296_PRECHECK_READONLY.sql`
- `05_MES/Migrations/Diagnostics/296_POSTCHECK_READONLY.sql`

Rollback policy: repository rollback entry points for 294, 295, 296, 299 and 300 deliberately fail closed and perform no DDL/DML. These migrations overwrite pre-existing procedures and/or import history without preserving complete trusted pre-migration module/schema snapshots. Restore only from a verified pre-migration backup or apply a reviewed forward-fix. Do not run an incomplete destructive rollback.

### Print-result limitation

DevExpress `EndPrint` records that the application print job was sent; it is not hardware-level proof that a physical label emerged correctly. Workflows requiring it ask the operator to confirm that all labels printed and the QR is readable. The stored printer name is the workstation's configured default printer; if the operator selects a different printer in the preview dialog, the exact selected printer is not yet exposed by the current report wrapper. This is a known limitation, not a claim of confirmed printer hardware output.

### Automated validation

The latest observed CI run before the final follow-up commits showed the desktop-runner build succeeded. The isolated SQL engine integration failed in the existing FIFO scenario because the oldest remaining label had quantity 60 while the test requested 10; the procedure correctly refused to skip that oldest label. The canonical stock legacy-reference guard also failed because the branch diff added 91 references to `FVN_SlotLot` while removing only one; this is outside the label-print files and needs separate cleanup. Re-run the workflows on the final commit before treating Phase 1 as validated.
