# MES canonical inventory migration — progress register

Branch: `feature/mes-product-genealogy-timeline`  
Last reviewed source commit before this status update: `6fe4bb46bf2f9da2c04be847c7768e1f5dfbd31c`

> **Status terminology:** this is a staged parallel implementation, not a production cutover. The canonical SQL and session path are being added beside the legacy runtime. Until the runtime gates below pass, the legacy path remains the active application path. “Implemented/added” means source is present only; it does not imply SQL was applied, C# compiled, or UI callers switched.

## Target decision (confirmed)

There is no live inventory data to preserve at this stage. Build the canonical inventory schema and all business writers/readers first; synchronize/import inventory only after the cutover is verified.

- `MES.FVN_MaterialLot`: LOT identity and attributes; no stock quantity.
- `MES.FVN_InventoryBalance`: sole current quantity authority, keyed by Site + Part + MaterialLot + location + stock state.
- `MES.FVN_InventoryTransaction`: immutable movement ledger.
- A LOT may have balance rows in multiple locations. LOT total is the sum of its canonical location/state balances.
- FIFO chooses LOT by canonical receipt/production receipt/return timestamp; pick allocation distributes the requested quantity across locations.
- No compatibility stock projection, dual-write, or continued dependency on `FVN_STOCKTP` / `FVN_SlotLot` after final cutover.

## Canonical foundation present in repository (not yet runtime cutover)

| Item | Status | Evidence / commit |
|---|---|---|
| Canonical MES LOT identity by `MaterialLotId` and composite (SiteCode, PartNo, LotNo) | Implemented in prior migrations | 129 |
| MES stock movement posting adapter | Implemented in prior migrations; callers still need cutover | 025 |
| Delivery QR take is session-scoped | Implemented | 134 |
| Canonical location and LOT balance views + FIFO timestamp | Added; SQL not executed in this environment | 135, commit `f82db118` |
| Delivery shortage/FIFO preview reads canonical LOT balance instead of `vFVN_STOCKTP` | Updated; delivery posting still has legacy dependencies | commit `b93c1d927f5e68944b617923c157639bc792cf2f` |
| Migration README documents canonical inventory first step | Updated | commit `9a51cf523d1f0b776a2718aa5b9732ac50833cab` |

## Incomplete / blockers — do not call clean cutover yet

| Area | Current state found | Required change |
|---|---|---|
| Receiving / StockTP repository | Still inserts/updates `dbo.FVN_STOCKTP`; reads legacy view | Replace with canonical LOT ensure + one MES receipt movement; no stock quantity write to StockTP |
| Slot/warehouse adapter | `LegacyStockSlotRepositoryAdapter` and `StockSlotRepositoryAdapter` still use `FVN_SlotLot` | Replace quantity operations with location balance queries and canonical movement posting; retain slot only as physical-location master/mapping |
| Central stock movement service | Move/pick paths still call legacy slot repository and SlotLotId | Refactor to MaterialLotId + source/target LocationNo; one transaction with ledger and business document |
| Delivery take/confirm | QR staging has canonical work, but actual take/confirm still tied to legacy slot/StockTP paths in parts | Allocate FIFO LOT and multiple locations from canonical balances; atomically post ISSUE and update delivery detail |
| Stock export / internal transfer | `StockExportRepository` still selects `vFVN_STOCKTP`, updates `FVN_STOCKTP`, and joins `FVN_SlotLot` | Convert export, adjustment, transfer choices and posting to canonical balances/ledger |
| Production/component issue and receipt | MES procedures exist, but all PCTP receiving/production/issue adapters need caller-by-caller audit | Ensure each operation posts canonical movement exactly once and records transaction id |
| NG / quarantine / release / return | Legacy workflow paths may still change SlotLot/StockTP quantities | Route to QUARANTINE/RELEASE/RETURN/SCRAP movements; verify stock states and audit |
| Reports / stock selectors | Some reports still call legacy current-stock procedures/views | Repoint to canonical location/LOT views; total by LOT must aggregate locations |
| Old schema/code removal | `FVN_STOCKTP`, `FVN_SlotLot`, old adapters/interfaces/procs/views remain | Remove only after every runtime caller and SQL dependency is migrated; then drop old objects and remove obsolete code |
| Tests/build | Not run here; remote repository editing only | Build solution, run focused tests and SQL integration against clean FVN_PCTP |

## Runtime migration / cutover gates (not yet passed)

1. All receiving, production, component issue, transfer, delivery, NG, adjustment, return and report paths use canonical MES inventory only.
2. FIFO allocation returns one LOT candidate with one or more location allocations; sum(location picks) equals requested quantity.
3. Concurrency test: two simultaneous picks cannot overdraw; duplicate idempotency key cannot post twice.
4. Reconciliation: balance projection equals ledger; no negative available balance; every posted movement has a business reference and actor.
5. Static search in C# and SQL has no operational references to `FVN_STOCKTP`, `vFVN_STOCKTP`, `FVN_SlotLot`, `SlotLotId` quantity APIs (except explicit one-time cleanup/diagnostics).
6. Clean database: apply migrations in order, run SQL integration tests, then start inventory sync/import.

## Validation note

GitHub source edits and schema review are not a substitute for executing SQL Server migrations or compiling the WinForms solution. Migration 135 is currently a foundation/read model step, not a destructive cleanup migration. Do not run stock synchronization until the cutover gates above are satisfied.

## Follow-up source audit (2026-12-01)

A deeper read of the current C# implementations confirms these concrete cutover blockers:

- `StockTPRepository.cs`: `InsertStockTp` still inserts into `FVN_STOCKTP`; `UpdateStockTp` still updates it. Read methods use `vFVN_STOCKTP`. The repository has many interface methods, so replace it as a coherent MES-backed repository rather than patching only one method.
- `StockExportRepository.cs`: `DecreaseStockTp`, `AdjustSlConLai`, and `TryDecreaseSlConLai` directly mutate `FVN_STOCKTP`. Lot/item and internal-transfer selectors query `vFVN_STOCKTP` and `FVN_SlotLot`. These are direct legacy writes and must be removed before table cleanup.
- `StockMovementService.cs`: `Move` validates and decreases a `SlotLotId`, posts a MES `MOVE`, then adds the destination SlotLot. `Correct` similarly changes SlotLot and posts MES ledger. This is dual-write, not a canonical-only implementation; both operations need to be redesigned to resolve physical Slot→LocationNo and post one MES movement, with QR/label data handled as non-quantity metadata.
- `MesStockBalanceRepository.cs`: already provides canonical LOT resolution and MES ledger posting, including Slot→MES location mapping. It is a useful foundation, but the existing movement service still mixes it with legacy quantity mutation.
- `MES.FVN_InventoryBalance` primary key already includes SiteCode, PartNo, MaterialLotId, LocationNo and StockState. Do not add another quantity table or a separate LOT-level balance.

### Immediate implementation order

1. Replace the legacy stock movement service's quantity mutations with canonical ledger posting; keep authorization checks on source and target warehouse/area.
2. Introduce location-level FIFO allocation contract (LOT candidate + list of source locations/quantities) and use it for delivery/export.
3. Convert receiving/stock selectors to canonical MES views and receipt posting.
4. Convert internal transfer, correction, return and NG flows.
5. Run source-wide search for legacy quantity writers; remove them, then prepare destructive cleanup migration.

This audit is source inspection only; it has not been compiled or executed against SQL Server.


## Follow-up implementation (2026-12-01)

| Item | Status | Commit |
|---|---|---|
| FIFO allocation preview across canonical LOTs and locations | Added migration 136, SQL not executed | `33c389b2` |
| Migration README for 136 and corrected 135 prerequisite (025 + 129) | Updated | `d3c09dc9` |

Migration 136 adds `MES.usp_FVN_Inventory_FifoAllocate`. It computes allocation across FIFO LOTs and across locations within each LOT, with full allocation by default and optional partial allocation for shortage display. It is read-only and is not a reservation/posting API.

### Remaining implementation blockers are unchanged

The application runtime has not yet been cut over. The following still need code changes and verification before clean-up migration:
- replace `StockMovementService` dual writes (legacy SlotLot quantity + MES ledger) with MES-only movement posting;
- convert receiving `StockTPRepository` from legacy stock table insert/update to canonical receipt posting;
- convert `StockExportRepository` and delivery TakeLot/ConfirmStock to canonical allocation + atomic movement posting;
- convert NG, return, adjustment and reporting paths;
- remove old repository/adapter/interface code and all SQL dependencies;
- create destructive legacy cleanup migration only after static dependency search and clean-database integration tests pass.

No destructive drop migration has been created. No SQL Server execution or WinForms build has been performed in this environment.


### C# FIFO allocation access layer

- Added `MesFifoAllocation` DTO.
- Added `MesStockBalanceRepository.AllocateFifo(partNo, requestedQty, stockState, allowPartial)` to call migration 136 and map location-level allocation rows.
- This is an access layer for the canonical allocator; existing delivery/export runtime paths have not yet been switched to it. It is preview-only and must be followed by transactional revalidation/posting.

Commits: `49c70631` (repository method), `f270bcbe` (DTO).


## Adapter contract verification (2026-12-01)

Reviewed migration 025 and the current `MesStockBalanceRepository` implementation:

- `dbo.usp_FVN_PCTP_PostStockMovement` already accepts a Site + Part + MaterialLotId movement, resolves the IFS UOM, validates LOT ownership, maps source/destination Slot to the active primary MES LocationNo, and delegates to `MES.usp_PostInventoryMovement`.
- Therefore a separate location posting adapter is not required for the first cutover of legacy Slot-based screens, provided each Slot has exactly one active primary MES location mapping. The existing adapter is the intended canonical posting boundary.
- `MesStockBalanceRepository.Post` requires the caller's UnitOfWork transaction. The business document, idempotency claim, and ledger movement must share that transaction; do not catch a posting exception and continue committing the document.
- The current `StockMovementService.Move` posts the canonical movement but then mutates `FVN_SlotLot` quantities on both source and destination. This is the clearest dual-write defect; deleting only those two calls is not sufficient until source validation, partial-label behavior, QR pick/restore, and UI selectors no longer depend on SlotLot quantity as an authority.
- Migration 136 and `AllocateFifo` are intentionally preview-only. They do not lock balances or reserve quantity. A delivery/export caller must perform allocation and posting inside a transaction with server-side balance revalidation; otherwise concurrent picks can overdraw.

### Required transaction shape for the next runtime conversion

1. Begin the existing UnitOfWork.
2. Claim the business/QR idempotency key.
3. Resolve (SiteCode, PartNo, LotNo) to MaterialLotId.
4. Revalidate canonical AVAILABLE balance at the source location under the posting procedure's locks.
5. Post one canonical movement (or a set of FIFO location allocations) through migration 025.
6. Persist the returned InventoryTransactionId on the business document/detail.
7. Commit once; on any exception, rollback the entire UnitOfWork.

Do not retain a second quantity mutation in SlotLot/StockTP, and do not remove old tables until all consumers follow this transaction shape.

This is a source-contract review only. It does not establish SQL execution, concurrency correctness, or a successful application build.


## Delivery workflow simplification decision (2026-12-01)

Added `DELIVERY_WORKFLOW_SIMPLIFICATION_ADR.md` (commit `f8e50c7b`). It establishes one canonical delivery session/data model across customers and stations; scanner/view are client roles, not separate table families. New customer setup should be master data/cross-reference, not new TMP/DOCQR table names or host-specific tables. Runtime UI startup must never execute DDL.

Source review confirms current complexity is real: `GiaoHangKhachCustomerOptions` contains customer-specific TMP/IFS/DOCQR table names and separate SP/GiaoDB table variants; `DocQRTableResolver` selects physical tables; `QrReaderMachineService` manages registration by IP and `MachinePermissionService` adds cached role, heartbeat and writer lock; `DocQRService` maintains a RAM FIFO state. Some of these may protect existing workflows, so they must be replaced behind a verified session/permission model, not deleted blindly.

### Delivery implementation status

- Architecture simplified and documented; no runtime behavior changed in this commit.
- Still required: identify and remove host-derived view-table creation; consolidate customer part resolution; make scanner and view clients use the same canonical DeliverySessionId; migrate MAIN/SP/DB table families to a discriminator; make SQL-persisted validation/allocation authoritative; convert shipment confirm to atomic canonical MES ISSUE posting.
- Do not claim delivery simplification is implemented until source and SQL migrations are changed and clean-start, two-client, duplicate-scan, concurrency and shipment tests pass.


## HVN-PGH delivery compatibility update (2026-12-01)

| Decision / work item | Status |
|---|---|
| Preserve existing customer configuration required by shared HVN-PGH delivery UI | Confirmed; do not drop or bypass during migration |
| Separate business Customer Delivery Profile from physical table configuration | Design recorded in DELIVERY_WORKFLOW_SIMPLIFICATION_ADR.md |
| Introduce HVN-PGH adapter as the only legacy order/configuration boundary | Required; not yet implemented |
| View client reads canonical DeliverySessionId and performs no startup DDL | Required; source implementation and runtime verification pending |
| Scanner submits idempotent scan commands; persisted server state is authoritative | Required; source implementation and runtime verification pending |
| Retire host-specific tables and machine lock complexity | Deferred until adapter, session lease, RBAC and multi-client acceptance tests pass |

Important: the configuration table is retained for compatibility. The simplification is not “remove customer configuration”; it is “stop storing physical SQL table names and station-specific storage choices in customer business configuration.”


## Delivery View-table source trace (2026-12-01)

| Source | Verified behavior | Refactor requirement |
|---|---|---|
| GiaoHangKhachConfiguration.cs | Customer options contain TMP/IFS/DOCQR table names for default, SP and GiaoDB; ViewTablePrefix; GetTmpViewTable(hostName) | Preserve the configuration object/table for HVN-PGH compatibility, but move physical table selection behind a fixed adapter |
| GiaoHangKhachFactory.cs | Factory calls MachinePermissionService.IsRegisteredForAnyMode(); chooses the configured TMP for registered scanner or host-derived TMP view name for view; invokes EnsureViewTable during form construction | Remove startup DDL after the screen/repository is changed to canonical session read model; View must not initialize a private table |
| PhieuTmpRepository.EnsureViewTable | Creates dbo host-specific table with SELECT TOP 0 * INTO from configured template; requires CREATE TABLE permission | Replace with read-only session query; schema changes must be migration-managed, not application-startup DDL |
| PhieuTmpRepository | TMP is directly read/written through table-name parameters; many methods expect per-host physical table | Refactor repository contract from string table names to DeliverySessionId / typed session context; keep legacy overloads only inside adapter during transition |
| DocQRTableResolver | Resolves configured physical QR table names from CustomerConfig | Retain as temporary legacy adapter; core services should consume a session/stream discriminator instead |

### Confirmed root cause

The host-specific View table is not merely a display cache: the current code passes its table name through order loading, lot selection, FIFO checks, QR workflow and delivery operations. Therefore deleting EnsureViewTable or changing the name to a shared table alone would break current behavior. The safe conversion boundary is the repository/service API: first replace table-name contracts with a persisted DeliverySession read/write contract, then remove host-table creation and legacy table routing.

### Next source refactor sequence

1. Introduce typed DeliverySession identity/context at the existing service boundary; include SiteCode, CustomerNo, DeliveryKind/stream and SessionId.
2. Create a compatibility adapter that maps the existing HVN-PGH TMP/DOCQR rows into session records and maps existing customer config to typed profile options.
3. Migrate View read paths first (no write lock, no DDL), then scanner command writes, then allocation and shipment confirm.
4. Only after all consumers stop passing TMP/DOCQR table names, remove GetTmpViewTable(hostName), EnsureViewTable, and customer physical-table selection.
5. Keep machine registration as transitional security until server-side session lease + RBAC is implemented and tested.

No runtime source has been changed in this source-trace update. The above behavior is confirmed by repository source inspection; build and SQL execution remain pending in the local Windows/SQL environment.


## Delivery source change (2026-12-01)

| Change | Status |
|---|---|
| GiaoHangKhachFactory no longer calls EnsureViewTable when the delivery form is constructed | Committed in aa959ee74e3f85daf49b0c1d7f596417c5bbb6b3 |
| Legacy view snapshot creation when an order is actually loaded | Retained for compatibility in PhieuLoadService; not yet removed |
| Replace TMP table-name repository contract with canonical DeliverySessionId contract | Pending |

This is a safe first cut: it removes startup-time DDL from form construction without deleting the legacy snapshot that current load/scan code still depends on. It does **not** yet remove hostname-derived table names or all runtime DDL. Local Windows build and multi-machine/SQL validation are required before deploying.


## Delivery compatibility-boundary implementation (2026-12-01)

| Item | Status | Commit |
|---|---|---|
| Added `LegacyHvnPghDeliverySnapshotAdapter` as an explicit compatibility boundary for legacy snapshot table operations | Source committed; not compiled | `f0d09f25` |
| Routed IFS View snapshot creation/load and IFS baseline snapshot through the adapter in `PhieuLoadService` | Source committed; not compiled | `07983b1a` |

The adapter validates required table-name inputs and rejects using the shared TMP table as the View snapshot. It deliberately preserves the existing HVN-PGH repository behavior for compatibility; it does **not** claim to eliminate host-specific tables or runtime DDL. The next migration must replace `EnsureViewTable` and string table-name repository APIs with a persisted `DeliverySessionId` read model, then remove the adapter and legacy snapshot tables after caller/test verification.

Validation: source changes were committed through GitHub. WinForms compilation, SQL Server execution, multi-client behavior, and delivery integration tests have not been run here.


## Delivery View runtime DDL removal — source implementation (2026-12-01)

| Item | Status | Commit |
|---|---|---|
| Added read-only `ValidateViewTable` repository contract and implementation | Committed | `9d90786d`, `1f294564` |
| Routed the legacy adapter through validation rather than `EnsureViewTable` | Committed | `a9203d96` |
| Renamed adapter entry point to `ValidateViewSnapshot` and clarified behavior | Committed | `00c18b53`, `10991b51` |
| Delegated validation through aggregate `PhieuRepository` | Committed | `54963603` |
| Added adapter to explicit legacy project compile list | Committed | `6806f087` |

The IFS View order-load path now checks that its configured host-specific snapshot table and template table already exist; it no longer invokes table creation during order loading. Missing snapshot tables produce an actionable provisioning error instead of runtime DDL. The old `EnsureViewTable` API remains for explicit legacy provisioning/other callers and is not deleted yet.

Important rollout requirement: provision any currently used View snapshot tables before deploying this change. Otherwise View order loading will intentionally fail with the missing-table message. This source change does not yet replace the snapshot data model with `DeliverySessionId`, and does not remove the legacy table-name APIs.

Validation remains pending: no Windows MSBuild compile, SQL Server runtime test, or two-machine VIEW/QR acceptance test was run in this environment.

## Delivery session parallel-path progression (2026-12-01)

| Item | Status | Commit |
|---|---|---|
| Correct duplicate migration number: 135 inventory views, 136 FIFO preview, 137 delivery session read model | Source committed | `5828764b`, `5dc26b85`, `5a79985b`, `082a9bbb` |
| Persist session QR scan + LOT/location allocation schema with session-scoped QR hash uniqueness | Source committed; SQL not run | `24f6a606`, `318cd07f`, `fd3614ea`, `dbc0b403` |
| Register QR and reserve canonical FIFO stock across active IFS locations, serialized per session and row-locked | Source committed; SQL not run | `3c3e7b12`, `a5664ac0`, `6dd0f8c0`, `13b0e1c5` |
| Add location-native posting adapter and read-only Preflight | Source committed; SQL not run | `208167c8`, `4bb1c7d2`, `7e432c30` |
| Confirm by session: release reservation, post canonical ISSUE, persist transaction ID, close session atomically | Source committed; SQL not run | `ac54194c`, `f022c323` |
| Typed C# repository API for scan/reserve, preflight, confirm, and multi-result read | Source committed; not compiled | `4f964d50`, `9d9d34a8` |
| Expose the typed delivery-session repository through `GiaoHangKhachModuleFactory.Module` | Source committed; not compiled; existing UI does not yet call it | `aa70e6d1` |
| Validate QR/user/station input lengths before SQL binding | Source committed; not compiled | `5ad55338` |
| Create session + session lines atomically in one SQL transaction | Source committed; not SQL-tested | `5bf43c6f`, `d441eafc` |
| Convert source order DataTable to canonical session lines via explicit part-code resolver | Source committed; not compiled; resolver must be supplied by caller | `81cc4750`, `cb1262f5` |
| Include adapter in project and expose it from module factory | Source committed; not compiled; legacy loader still not switched | `e126bf66`, `911d7e34` |

This adds a parallel SQL-side session path from QR scan through FIFO reservation and confirmation without requiring `SlotId` in the new confirmation procedure. It is not yet the active delivery runtime. The order-to-session adapter and atomic session+line creation are now present, but they do not yet redirect the existing HVN-PGH order loader, View/scanner UI, or legacy 119 caller. The adapter requires the approved customer/catalog/factory part resolver at invocation. Migration 139 requires the caller to supply a session line and quantity; QR format parsing and customer-code-to-factory-part resolution remain in the adapter/UI work. No SQL Server execution, clean-database migration, WinForms build, or integration test has been performed.



## State separation — source vs runtime

| Layer | State |
|---|---|
| Canonical inventory SQL migrations 129, 135–141 | Written in repository; **not executed on SQL Server** |
| C# session repository and order adapter | Source written; **not compiled** |
| HVN-PGH order load, View/scanner UI, session wiring | Legacy runtime remains active; adapter not called by current loader |
| Delivery confirm | Still uses legacy migration 119 caller; migration 141 session confirm is not wired into UI |
| Receiving, issue, transfer, NG, adjustment, reports | Not converted as a complete canonical-only runtime |
| SQL integration tests / WinForms build | Not run in this environment |

## Migration numbering note

Migration versions 130 and 131 are intentionally unassigned/reserved in this branch. The sequence resumes at 132 because earlier work was numbered and deployed in parallel. Do not renumber existing migrations or infer a missing script; migration ledger and prerequisite checks determine what is applied.


## Typed delivery profile and CI guard

- Added migration 142 `MES.FVN_DeliveryCustomerProfile`, keyed by Site + Customer + DeliveryKind. It carries typed business settings and preserves legacy `MES.FVN_CustomerMap.ConfigKey`.
- No profile values are auto-seeded from ConfigKey; the mapping must be explicitly reviewed. Migration 142 is not applied, and the current UI/adapter does not consume it yet.

## CI guard against legacy-reference growth

Added `.github/workflows/canonical-stock-legacy-growth.yml` and `.github/scripts/check-canonical-stock-legacy-growth.ps1`. The check compares added and removed occurrences of `FVN_STOCKTP`, `vFVN_STOCKTP`, `FVN_SlotLot` and `SlotLotId` in C#/SQL/project changes against reviewed baseline `a79732651450696762b9899b21f5906bba3f89c9`; it fails when the branch increases the total occurrence count for any token. The fixed baseline avoids flagging legacy references already present in the long-running feature branch. This is a growth guard, not proof that every existing reference is safe or that runtime has migrated. The guard completed successfully on commit `11291c5766c4f28f257e33ee577cefa41a1dd889` (all four token budgets passed). The run for the newer commit `69608a30457d2101ad264062ea72da4b7a8799ad` was still in progress at review time. This validates the guard script on at least one run, not the stock migration or build.


## Delivery profile revision and first View-client seam (source only)

- Migration 142 now uses `DeliveryMode='MP'|'SP'` (no `NORMAL`/`CUSTOMER` mode), includes `RequireShipment`, append-only before/after JSON audit (UPDATE/DELETE blocked by trigger), a required-profile lookup that throws when missing/inactive, and `MES.vFVN_DeliveryCustomerProfile_Active`.
- `142_ProfileMapping_Worksheet.sql` requires explicit Site + CustomerNo + MP/SP rows; it does not infer mappings from ConfigKey. HVN/HTN/YMVN/GiaoDB aliases are worksheet guidance only until their actual CustomerNo and mode are confirmed.
- Session migration 137 and the C# session context/repository/adapter now use the same `DeliveryMode` MP/SP discriminator.
- Added read-only `DeliverySessionViewClient` and exposed it from `GiaoHangKhachModuleFactory.Module`; it calls the existing session read procedure using DeliverySessionId and has no hostname table/DDL/write API. This is the first View-side integration seam, but the legacy `PhieuLoadService` and View form have not yet been switched to acquire/pass a DeliverySessionContext. Therefore hostname snapshot runtime is not removed.
- PO/delivery schedule rules (calendar, requested vs approved window, capacity) remain unimplemented and are recorded in the ADR.
- Migration runner review: the checked DB57 workflows seed/assert legacy delivery fixture data and the self-hosted workflow builds PCTP; none of the reviewed workflow files applies migrations 129–142. The migration README still instructs one-file-at-a-time SSMS deployment. A clean-database run and SQL concurrency tests remain outstanding.


## Profile key refinement

The profile identity now includes `SiteCode + CustomerNo + DeliveryMode (MP/SP) + OrderSource`, because a customer can use more than one source in the same MP/SP mode (for example, a separate GiaoDB order-source path). GiaoDB is an `OrderSource`, not a customer. Legacy customer IDs confirmed in `CustomerTableConfig` / migration 089 are HVN=100001, YMVN=100002 and Honda Trading/HTN=100003; site/mode/source flags still require explicit review. The mapping worksheet reports actual site-scoped CustomerMap rows and rejects blank/placeholder mappings.


## View client migration progress (source, not screen cutover)

- `IPhieuService.LoadDeliverySessionView(DeliverySessionContext)` is now a read-only API guarded by current Site and configured Customer. It loads by the persisted `DeliverySessionId` through `DeliverySessionViewClient`.
- `PhieuService` no longer calls `EnsureMachineViewTable`; legacy host snapshots are validated only. `PhieuTmpRepository.EnsureViewTable` is retained as a compatibility method but now only validates and cannot create a table. The `SELECT TOP 0 * INTO` provisioning statement was removed from that method.
- The existing legacy `LoadPhieu` event/grid pipeline still does not acquire a session or call `LoadDeliverySessionView`. Thus this is a service-level runtime entry point and DDL safety change, not yet a complete View screen cutover. Legacy TMP creation and other generic `PhieuSqlExecutor` table-creation code remain for the old workflow and require separate caller migration.


## Session View grid wiring (manual session ID, source change only)

- Added action-bar command `Mở MES Session` on the delivery View/grid toolbar. It prompts for a persisted `DeliverySessionId` GUID; it does not accept the in-memory QR identity as a substitute.
- The presenter creates a typed context from the current Site, customer, MP/SP selection and calls the service through the existing load-request arbitration. The grid binds the `MES.usp_FVN_DeliverySession_ReadModel` result and clears the legacy shortage grid.
- The View mode is sticky: subsequent reloads route back to the active persisted session rather than silently falling through to TMP/hostname snapshots. The same toolbar command exits session mode and reloads legacy order source. Date and MP/SP drift are rejected with an explicit error; the returned server session date is also checked.
- The client validates the returned session ID, SiteCode, CustomerNo and DeliveryMode before binding.
- This is an explicit **session View screen path**, not automatic session discovery or session creation. User must supply a session ID already created on MES. Existing default order loading remains legacy until the order adapter/profile mapping is implemented and session creation is integrated. No SQL migration was run; no Windows build has yet confirmed the UI changes.


## Session View grid contract corrections (source changes, SQL not yet applied)

- Added `SessionViewGridMapper`: maps the session read model to legacy grid fields (`STT/GIOGIAO/MAHANG/TENHANG/DVT/SOLUONG/LOT/STATUS/STATUSDOC`) and exposes QR count/qty, allocated/shipped qty, shortage, LOT/location, FactoryPartNo/CatalogNo and source line key.
- The presenter now maps the read model before binding; it no longer passes the MES schema directly to the legacy grid or calls `CheckCoLotChuaCNK` on the canonical schema.
- Session View disables legacy write/scan/confirm buttons, sets the grid itself read-only (including edit/add/delete), replaces the action bar with an exit-session-only command, and skips QR header restore from TMP/snapshot.
- `CheckCoLotChuaCNK` and `CheckCanCapNhapKho` are defensive when `LOT`/`STATUS` columns are missing.
- Client rejects header-only/empty session rows; migration 143 changes the read model to `INNER JOIN` real lines and adds line-linked QR scans, allocated LOT/location and shortage.
- Migration 138 adds nullable `DeliverySessionLineId` to scan rows; 139 writes it from the procedure's explicit line parameter; 143 backfills from unique allocation links and adds the FK/index.
- Added unit/contract tests for mapper fields, empty/header-only rows, required columns, client Site/MP-SP identity, presenter mapping/read-only wiring, exit-only toolbar, legacy column guards, migration 143 shape, and profile 142/144 key/view/audit shape. These are source tests; they have not been executed here.
- Migration 144 makes the canonical customer profile view active-only and denies public ALTER on the immutable audit table (TRUNCATE requires ALTER). Profile lookup already takes `OrderSource` explicitly; the PK is not ambiguous when the caller supplies that key.

## Runtime creation boundary remains

- The UI still asks for a persisted session GUID to open an existing session. Session creation is not yet automatically called from order loading.
- The order adapter deliberately requires a trusted `CustomerPartNo → CatalogNo → FactoryPartNo` resolver. The current legacy order-loading path does not expose an approved resolver/profile binding that can be used without guessing that `MAHANG` equals one of those codes. I did not create sessions from an unverified code equivalence.
- Scanner and confirm UI are still on legacy pathways; migration 143 only makes the read model ready to display scan/allocation details.
- Migrations 143/144 have not been run on SQL Server; no Windows build or QC test execution has been confirmed.


## Runtime session load/picker/execution wiring (source implementation)

- `PhieuLoadService.Load` now calls `DeliverySessionLoadCoordinator` after a fresh order load. The coordinator uses the existing approved `DeliveryStockPartResolver` (IFS Cross Reference → CatalogNo → InventoryPart); it accepts only `resolution.IsUsable` and never treats `MAHANG` as a factory code. If any row is ambiguous, direct-inventory-only, missing, or requires unit conversion, session creation is skipped atomically and the legacy order result remains visible with a warning.
- `DeliverySessionOrderAdapter.CreateSessionFromOrders` creates session+lines through the repository's transactional method. View terminals replace the displayed order table with the session read model and pin that DeliverySessionId before the async bind; QR terminals retain the legacy grid for compatibility while retaining the new session context.
- Replaced GUID input with a scoped picker backed by migration 145 (`Site + Customer + Date + MP/SP`, OPEN/PREPARING). The picker returns session metadata, not just a GUID.
- Added `DeliverySessionExecutionForm` for session-line selection, QR payload + scan quantity, `ScanAndAllocate`, preflight and confirm. Confirm is gated by preflight `CanConfirm` and calls session atomic confirm/post. Service methods enforce Site/Customer scope and EDIT/VIEW/CONFIRM authorization.
- Legacy DOCQR input is blocked when a MES execution session is active; legacy `Hoàn Thành` and `Cập Nhập Kho` are also blocked for that active session, preventing parallel writes. Operators use the MES session action and execution form.
- Added QC source-contract tests for coordinator mapping, automatic loader wiring, picker and scan/preflight/confirm entry points.

## Remaining runtime/verification boundaries

- Source changes are present, but no Windows build or QC test run has been observed for this commit.
- Migrations 143–145 have not been executed on SQL Server. The picker will not work until 145 is applied; session creation/read/scan also require 137–144 and relevant IFS sync/mapping objects.
- Scan quantity is entered in the session execution form. A production QR parser that extracts quantity from the exact customer/FCC label format still needs to be connected and validated; do not assume one QR equals one unit.
- The old legacy QR screen remains visible for compatibility, but its submit path is blocked when an active MES execution session exists. Full removal of legacy DOCQR/TMP and all old confirm paths remains a later cleanup after validation.


### Current delivery runtime status — supersedes older session-runtime notes above

- The IFS View load path no longer calls `ValidateViewSnapshot` / `LoadViewSnapshot`; it feeds source rows into the session coordinator and binds the persisted read model when creation succeeds. This removes hostname snapshot dependency from the ordinary IFS View load path.
- Automatic session creation requires an exact active profile (`Site + Customer + MP/SP + OrderSource`) and the approved IFS resolver. Profile/mapping failures are surfaced as a load warning; no partial session is created and no code is guessed.
- Explicitly exiting a View session suppresses session auto-creation for that one source reload, so the View does not immediately re-enter the session it just exited. View fallback grids remain read-only.
- The coordinator now calls the exact active profile procedure before creating session+lines; until the profile worksheet is applied for Site/Customer/MP-SP/OrderSource, auto creation intentionally returns a visible warning and does not use defaults.
- The QR terminal's MES execution-mode latch remains active after confirmation. A confirmed session is cleared from the active ID and the next MES action lists only OPEN/PREPARING sessions; legacy DOCQR/Hoàn Thành/Cập Nhập Kho remain blocked. The QR action bar now exposes MES Session Scan/Confirm directly, and the normal legacy action bar is replaced by a session-only bar while execution mode is active.
- Migration 146 now repeats the exact active-profile check inside `MES.usp_FVN_DeliverySession_Create`; the application pre-check is not the only guard.
- QR station fresh source loads can create and retain an execution session. The existing `Mở MES Session` action opens the session picker/execution form. Legacy DOCQR input, legacy `Hoàn Thành`, and legacy `Cập Nhập Kho` are blocked once the QR station enters MES execution mode; the session form calls ScanAndAllocate, Preflight and Confirm/Post.
- Session execution mode remains latched after successful confirm so a confirmed session cannot fall back to legacy writers; the next session action opens the OPEN/PREPARING picker.
- The separate direct GiaoDB load button and other legacy workflows are not yet fully redirected to this session coordinator; that remains a distinct source adapter/cutover task.
- QR scan quantity is currently entered in the MES execution form. The label-specific QR quantity parser has not been validated/connected, so production use must not assume a scanned label means quantity 1.

Source only: migration 145 and UI/service code are committed, but no SQL 143–145 execution, Windows build, or QC test result has been confirmed.


## Current source verification summary

- Canonical stock legacy-reference guard has succeeded on source commits through `82091577`; the run for later commits is pending/in progress.
- Windows self-hosted build remains queued on an earlier source commit and has not completed successfully. The latest code has not been compiled here.
- `pctp-schema-5-runs.yml` is marked failed on recent commits; GitHub's jobs endpoint returns zero jobs, so no SQL test diagnosis or successful migration execution can be claimed.
- Migrations 143–146 are source-only and must be applied in order after the existing prerequisites; profile worksheet rows must be explicitly configured before automatic session creation succeeds.

## STOCKTP retirement register (decision: dbo.FVN_STOCKTP is no longer a stock source)

Read from the code at commit `88fed73f` plus the patch in branch `fix/retire-stocktp`. Nothing here was built or executed against SQL Server.

### Done by this patch
| Item | Evidence |
|---|---|
| Quantity already comes from the ledger | `dbo.vFVN_STOCKTP.SLCONLAI` is `MES.FVN_InventoryBalance` (migration 015); `dbo.usp_FVN_Delivery_ConfirmStock` (119) posts ISSUE through `usp_FVN_PCTP_PostStockMovement` |
| No stored procedure writes `FVN_STOCKTP` | Search of all non-rollback scripts: the only hit is a comment in 025 |
| Direct quantity writers removed | `StockExportRepository.DecreaseStockTp / AdjustSlConLai / TryDecreaseSlConLai` had no production caller; removed with the interface members |
| Column fenced in the database | Migration 199 trigger `TR_FVN_STOCKTP_NoQuantityWrite` (error 59110); `SLCONLAITMP` and the register columns are untouched |
| Regression guard | `StockTpQuantityRetirementGuardTests` (C# and SQL scan) |

### Still depends on the table (NOT retired)
| Dependency | Where | What is needed before the table can be dropped |
|---|---|---|
| Receiving register (`SLNHAP`, `SLSX`, `SATUS`, `NGAYNHAP`, `CASX`, `NGAYSX`, `SP`, `LineCodes`, `DeptCode`) | `StockReceivingRepository.Insert/Update`, `StockTPRepository.UpdateStockTp`, `StockTpStatusRepository` (reopen LOT), worklist view 094, dashboards and reports reading `vFVN_STOCKTP` | A canonical home for LOT receipt history and manual close (candidates: `MES.FVN_ProductionLot`, `MES.FVN_MaterialLot.LotStatus = CLOSED`, `PROD_RECEIPT` rows of `InventoryTransaction`), then redefine `vFVN_STOCKTP` over them so its ~20 readers keep the same column shape |
| `SLCONLAITMP` (YMVN temporary issue) | `GIAOHANGYMN.CAPNHAPTMP` builds `update dbo.FVN_STOCKTP set slconlaitmp ...` by string concatenation (LOT comes from a scan) | Replace by a ledger reservation (`ReservedQty` / `ALLOCATED`) and parameterize or remove the statement; only then fence the column |
| Pick-required delivery flow (HTN 100003, `BatBuocPickChoGiao`) | stays on the legacy path per the migration 119 header | A reserve-issue mode on the ledger |
| `FVN_SlotLot` placement projection | `SlotRepository`, `PhieuTrackingRepository`, `usp_FVN_Slot_SaveLots` | Separate decision: migration 096 states per-Slot stock is not derivable from the balance |
| Rows with `MaterialLotId IS NULL` | `vFVN_STOCKTP` returns `SLCONLAI = NULL` for them | Backfill or reject at receipt |

## Receiving register: canonical home decision (migration 200) and what is still open

Read from the code at commit `4536fb84`. Nothing here was built or executed against SQL Server.

**Decision.** The receiving register is **not** stored in `FVN_SlotLot`. A SlotLot row is per physical location, disappears when stock is issued (`IStockTpImportGuardRepository` already needs `FVN_StockHistory` as a fallback for that reason), is split/merged by moves and adjustments, and is itself scheduled to become a location master only. Each fact goes where its nature says:

| Fact | Canonical home | Status |
|---|---|---|
| Quantity received, one entry per scanned total label | `MES.FVN_InventoryTransaction` (`PROD_RECEIPT`, `ReferenceType='NHAP_TP'`, `ReferenceNo = MaPhieu:SoPhieuTong`, `IdempotencyKey`) | Already written by `NhapTpReceivingService`; `SLNHAP` is now derived by `vFVN_STOCKTP` (migration 200) |
| Duplicate-label guard | same ledger key | **Not done**: `DaNhapTruocDo` still reads `SlotLot.QrData` + `FVN_StockHistory` |
| Receipt audit trail | `FVN_StockHistory` (`ActionType='IMPORT'`, unique `InventoryTransactionId`) | Keep as read model |
| Completion state (`SATUS`), manual close/reopen | `MES.FVN_ProductionLot` (a lot-level business state, not a stock fact) | **Not done**: needs a new column and a decision on `MoLaiLot` |
| `SLSX`, `NGAYSX`, `CASX`, `LineCodes`, `DeptCode` | `MES.FVN_ProductionLot` / `FVN_ProductionOrder` | **Not done**: `FVN_ProductionLot` has no shift/line/dept column; shift can be read from the LOT layout |
| `NGAYNHAP` | ledger `TransactionAtUtc` | **Not done**: ledger is UTC, the column is server local time; needs an explicit time-zone decision |
| `NGAYNHAP1-5`, `SLNHAP1-5`, `STATUSNHAP` | none | Dead: only the 015 DDL references them; drop with the table |

### Readers of `vFVN_STOCKTP` by the columns they use

| Group | Files | Consequence |
|---|---|---|
| A. Quantity only (`SLCONLAI`, `LOT`, `PART`, `NAME`; some `SLXUAT`, `SLCONLAITMP`) | `StockExportRepository`, `DeliveryStockPartResolver`, `PhieuCurrentQrFifoValidationRepository`, `PhieuLuuTruRepository`, `PhieuRepository`, `PhieuValidationRepository`, `PhieuLotRepository`, `Edit_DH`, `DocQRRepository`, `NhapKhoDashboardRepository` (stock query), `GIAOHANGYMN` | Already ledger-backed through the view; move to `MES.vw_FVN_InventoryLotBalance` at final cutover |
| B. Register / production columns | `StockTPRepository`, `StockTpStatusRepository`, `ProductionLotTraceRepository`, `NhapKhoDashboardRepository` (today's receipts) | `SLNHAP` fixed by 200; the rest waits for the `ProductionLot` decisions above |
| C. Lot identity only | `ComponentBomTraceRepository` | Moved to `MES.FVN_MaterialLot` + `FVN_ProductionLot` in this patch |

### New blockers found while preparing migration 199

1. **Two writers of `SLCONLAI` use the bare name `STOCKTP`** and were invisible to `StockTpQuantityRetirementGuardTests`: `BulkStockSlotRepository.AdjustLotToTarget` (screen `FormDieuChinhTonKhoLot`) and `PhieuKhoRepository.TruStockTpFifo` (CNK delivery confirmation). The repository defines no synonym or view named `dbo.STOCKTP`, so run `Diagnostics/199_VerifyStockTpQuantityFence.sql` (part 1) to see what the bare name resolves to. If it resolves to `FVN_STOCKTP`, applying 199 makes both paths fail with 59110. The guard test now lists them as known offenders and blocks any new one.
2. `PhieuKhoRepository` CNK confirmation checks and decrements the **table** column and does not post a ledger ISSUE. For lots written by `InsertStockTp` (`SLCONLAI = 0`) the "not enough stock" check can never pass. Fixing this means choosing the source location and allocation for the issue (migration 136 `AllocateFifo` + migration 025 posting), which is the delivery confirm cutover above, not a local edit.
3. `Diagnostics/199_VerifyStockTpQuantityFence.sql` must run on a copy **with rows**: on an empty table the trigger cannot fire.
4. `canonical-stock-legacy-growth.yml` compares against the fixed base `a7973265` and already failed at `d116d8b9` (`FVN_STOCKTP +42/-9`, `vFVN_STOCKTP +7/-6`). Migration 200 and its rollback/diagnostic add more tokens. The guard has not been relaxed; decide explicitly whether migrations that redefine the view are exempt, or move the base.

### Update: migration 202 — `Usp_Qrcode_Update_Stock2405` on the ledger (NOT EXECUTED)

- `dbo.Usp_Qrcode_Update_Stock2405` (and its wrapper `Usp_Qrcode_Update_Stock_SP`) no longer writes `STOCKTP.SLCONLAI/SLXUAT`. It validates against `MES.FVN_InventoryBalance` (`AVAILABLE`, `OnHandQty - ReservedQty`, `UPDLOCK, HOLDLOCK`) using the physical LOT of `dbo.FVN_STOCKTP` joined by `MaterialLotId`, and still writes `LUUPHIEUGIAOHANG`, `LUUDOCQRCODE`, TMP status and DOCQR cleanup. Apply 202 **before or together with** 199.
- The stock deduction (SlotLot + ledger ISSUE) stays in `PhieuKhoRepository.TruKhoAoTuKetQuaSP`; the procedure deliberately posts no ISSUE, otherwise stock is issued twice.
- Still open: (a) the `CapNhapKho` call of `TruKhoAoTheoLot` passes no `ledgerReferenceKey` (only the YMVN path does), so the ISSUE has no `CNK|...` idempotency key; (b) in the mandatory-pick profile `Pick` decreases SlotLot only and `XacNhanTheoChoGiao` posts no ISSUE, so the ledger is never reduced for those deliveries; (c) `vFVN_STOCKTP.SLXUAT/NGAYXUAT` still read table columns that no delivery path writes; (d) the procedure matches LOTs strictly (physical LOT), while the C# gate uses `LotCodeHelper` loose V1/V2 matching on `MES.FVN_MaterialLot.LotNo`.

### Update: delivery issues the ledger exactly once (source only, NOT built, NOT executed)

- **CNK (`CapNhapKho` / `CapNhapKhoSP`)**: `TruKhoAoTuKetQuaSP` now passes `ledgerReferenceKey = CNK|<NGAYGIAO yyyymmdd>|<GIOGIAO>|<nhà máy>|<STT>|<LOT>` to `TruKhoAoTheoLot`, so an ISSUE is posted at each Slot before SlotLot is decreased. Before this change the proc (202) validated only and this path decreased SlotLot only, so the ledger never went down. Rows with the same (STT, LOT) are summed first so the key cannot collide with itself. Open item (a) of the 202 note is closed.
- **Mandatory-pick profile (HTN 100003)**: `XacNhanTheoChoGiao` posts one `Export` ISSUE per closed `FVN_HangChoGiao` row at `SlotIdNguon` (`ReferenceType = CNK_PICK`, `ReferenceId = HCG|<Id>`). Pick still decreases SlotLot only; this is the single place the ledger is reduced for that flow. A row without `SlotIdNguon` now aborts the whole delivery instead of closing silently. Open item (b) is closed.
- **YMVN `CAPNHAPTMP`**: values are parameters (the scanned LOT was concatenated into SQL). The "still in stock" filter reads `vFVN_STOCKTP.SLCONLAI` (ledger) instead of the table column, which is no longer maintained. `SLCONLAITMP` itself still lives on `FVN_STOCKTP` until it is replaced by a ledger reservation.
- **Not changed on purpose**: `StockMovementService.Move/Correct/Receive` still write `FVN_SlotLot` next to the ledger. SlotLot is the physical-placement projection (migration 096); removing those calls would lose slot placement and needs the placement-master decision first.
- Guard: `StockLedgerSingleWriterGuardTests` (source contract). Open items (c) `SLXUAT/NGAYXUAT` and (d) strict vs loose LOT matching are unchanged.

