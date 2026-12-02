# Delivery workflow simplification — canonical design

Date: 2026-12-01
Branch: feature/mes-product-genealogy-timeline
Status: Architecture decision; implementation remains staged.

## Problem statement

The delivery module currently mixes business rules with client deployment details:
- customer-specific TMP/DOCQR table names and separate MAIN/SP/DB table families;
- host-name-derived view tables;
- a QR-reader machine registration/lock/heartbeat subsystem;
- per-customer configuration flags controlling variants, Gear FIFO, and delivery modes;
- QR/session state spread across UI, in-memory FIFO, legacy tables and MES command procedures.

This creates unnecessary operational steps and allows opening a view client to become coupled to storage initialization. A client must never create or alter business tables when a form opens.

## Decision: one delivery domain model

Use one canonical delivery data model for all customers and all stations. Customer-specific behavior is data/rules, not physical table names or code branches.

### Core records

- DeliveryOrder / DeliveryOrderLine: imported order, customer part number, due date, required quantity, site.
- DeliverySession: explicit work session bound to Site + Customer + order/date + delivery type; server-generated SessionId.
- DeliveryScan: raw QR payload, parsed lot/part/quantity, scanner station/user/time, validation result.
- DeliveryAllocation: delivery line + factory PartNo + MaterialLotId + source LocationNo + quantity.
- DeliveryCommand: idempotent command key, command type, status, actor, timestamps and result.
- DeliveryShipment: confirmed shipment document and shipment lines; links to posted inventory transaction IDs.

Existing canonical QR/command tables can be migrated into this model incrementally. Do not create a second parallel live model.

## Client roles

- **Scanner station**: receives scanner input and submits a scan command. It has no stock authority and does not create tables.
- **View station**: reads the same session/order/scan/allocation state. It cannot mutate unless the user has the relevant permission.
- **Supervisor**: may open/release a session, resolve exceptions, approve preflight and confirm shipment according to RBAC.

Station identity is configuration/authorization metadata, not a separate delivery workflow. A single server-side writer lease may prevent two scanners from accepting the same active scan stream, but must be acquired/released by the server and must not be keyed to customer-specific physical tables. View clients must never acquire a write lease.

## One workflow

1. Load/import order (IFS or approved uploaded order source).
2. Resolve customer part to factory Inventory Part through one cross-reference boundary.
3. Create/open a DeliverySession explicitly on the server.
4. Scan QR: parse -> resolve exact Part/Lot -> validate customer part, site, available canonical stock and duplicate/quantity rules -> append scan result.
5. Allocate stock by FIFO LOT and canonical source locations; no client-side RAM FIFO is authoritative.
6. Preflight: order quantity, scanned quantity, part/lot match, FIFO and stock revalidation.
7. Confirm shipment in one transaction: claim idempotency key -> revalidate allocations -> post canonical ISSUE movements -> persist transaction IDs -> mark shipment confirmed.
8. Archive/read-only after confirmation; correction uses a controlled reversal/return command, never direct edits to stock or confirmed scan rows.

## Simplify customer configuration

Keep only business data:
- CustomerNo and customer name;
- customer part number;
- sales/catalog part where applicable;
- factory PartNo (IFS Inventory Part);
- optional explicit rules only when the customer truly differs (e.g. customer label parsing, Gear grouping).

Remove from customer profiles as the refactor proceeds:
- TMP/DOCQR table names;
- host-name-based table names;
- table prefixes and view names;
- customer-specific physical QR storage;
- duplicate MAIN/SP/DB table selection where a DeliveryKind/stream discriminator suffices.

Use normalized `DeliveryMode` (`MP` or `SP`), `OrderSource`, and `LabelProfile` instead of ambiguous combinations. `MP` is the normal/main order mode; `SP` is the special order mode. `DB` is an order source (`GIAODB`), not a delivery mode. `CustomerNo` identifies the customer; never use `CUSTOMER` as a mode. A new customer should be onboarded by master data and cross-reference, not by creating SQL tables or editing application code.

## Database lifecycle

- All schema is deployed by ordered SQL migrations.
- Opening a form only executes read queries/commands against already-migrated schema.
- No CREATE TABLE/ALTER TABLE/trigger/procedure creation in UI startup, scanner startup, or view-client startup.
- Runtime table names are not configurable. Prefer static SQL procedures over dynamic customer table names.
- No data is stored in per-host view tables. View clients query canonical session data with filtering/paging; optional cache is non-authoritative and disposable.

## Inventory integration

- Canonical stock is MES.FVN_InventoryBalance + MES.FVN_InventoryTransaction.
- QR scan and FIFO allocation are reservations/intent only; they do not decrement stock.
- Final confirm posts canonical ISSUE movements and shipment record atomically, with an idempotency key and transaction ID per allocation.
- Preview allocator 136 is not a reservation. Confirm must lock/revalidate available balance in SQL before posting.
- Never update FVN_STOCKTP or FVN_SlotLot quantities from delivery.

## Implementation sequence

1. Freeze schema creation at runtime; remove host-specific TMP/view table creation.
2. Consolidate customer part resolution to CustomerPartNo -> Sales/CatalogNo (if needed) -> Factory PartNo in one service.
3. Consolidate scanner and view client around one DeliverySessionId and canonical read model.
4. Replace per-customer MAIN/SP/DB table selection with DeliveryKind/OrderSource discriminators.
5. Replace RAM FIFO as authority with persisted allocation/validation; retain RAM only as UI responsiveness cache.
6. Rewrite TakeLot/ConfirmStock to canonical FIFO location allocation and one atomic inventory posting boundary.
7. Migrate old customer config and tables; drop old objects only after dependency search, tests and rollout.
8. Remove obsolete machine registration/lock complexity only after server-side writer lease + RBAC is proven and accepted.

## Acceptance tests

- Opening scanner/view on a clean database with migrations applied performs zero DDL.
- Opening view while scanner is active does not acquire/release writer lease or alter scan state.
- Scanner A and Scanner B cannot submit duplicate accepted scans for the same session/QR idempotency key.
- View clients see accepted scan/allocation changes from the server, not a host-specific table.
- Two simultaneous shipment confirmations cannot overdraw canonical inventory; duplicate command is idempotent.
- New customer can be configured without adding a table or code branch.
- All order/customer part references resolve to one factory PartNo; no guessing when cross-reference is ambiguous.



## Typed customer delivery profile — migration 142

Migration `142_MES_TypedDeliveryCustomerProfile.sql` adds `MES.FVN_DeliveryCustomerProfile` keyed by Site + Customer + DeliveryKind, with typed OrderSource, PartMappingPolicy, LabelProfile, RequirePoRelease, RequirePick, Gear grouping and active/audit fields. It retains `MES.FVN_CustomerMap.ConfigKey` for compatibility and exposes a typed view/save procedure. It deliberately does not seed from legacy `ConfigKey`; each current customer profile must be mapped and reviewed explicitly before the adapter consumes it. The migration is source-only until applied and validated on SQL Server.

## HVN-PGH compatibility decision — retain profile, remove storage coupling

Date: 2026-12-01
Status: Approved direction for implementation; runtime migration is not yet complete.

The current delivery UI is shared with the existing HVN-PGH architecture and depends on customer configuration. Therefore, do **not** delete or bypass the customer configuration table as a first step. Preserve the existing profile and its values during migration, but progressively change its responsibility from physical-storage configuration to business delivery profile.

### Three-layer boundary

1. **Customer Delivery Profile (master data)** — customer identity, enabled delivery kinds, order source, customer-part mapping policy, required PO/release/pick checks, label profile and only genuinely customer-specific business policies.
2. **HVN-PGH Delivery Adapter (compatibility boundary)** — reads existing HVN-PGH order/configuration data and maps it into canonical delivery DTOs. It is the only layer allowed to know legacy column/table layout during the transition. Do not let UI or MES core resolve customer-specific table names.
3. **MES Delivery Core** — session, scan, allocation, preflight, shipment confirmation and inventory posting. It uses canonical tables/procedures and Site + Customer + DeliveryKind + SessionId.

### Keep for compatibility; migrate out of profile

Keep the customer configuration record and current HVN-PGH settings operational while adapter coverage is incomplete. Map legacy values to typed fields such as CustomerNo, DeliveryKind, OrderSource, CustomerPartMappingPolicy, LabelProfile, RequirePoRelease, RequirePick and enabled workflow policies.

The following are transitional adapter concerns and must not remain business-profile fields after migration: TMP/DOCQR physical table names, host-derived view-table prefixes/names, physical table variants for MP/SP/GiaoDB, SQL object names, and client hostname. Store these in a fixed adapter implementation or a centrally deployed compatibility mapping if absolutely required; never accept arbitrary runtime table names from a customer row. Any unavoidable dynamic SQL must use a server-owned allowlist of object names and validated identifiers, not user/customer input.

### Stations and view clients

- A view client queries canonical session state by DeliverySessionId and is read-only by default; it does not create or initialize a host-specific table.
- A scanner station sends a Scan command to the active session. It does not choose a customer table or hold authoritative FIFO state.
- Writer exclusivity, if needed during rollout, is a server-side lease scoped to Site + DeliverySessionId + scan stream and enforced with RBAC. It is not a customer-profile flag and is not a view-client lock.
- Keep existing machine registration/heartbeat temporarily if required for safe rollout. Remove only after the replacement lease and permission checks pass multi-client tests.

### Compatibility-first migration sequence

1. Apply and validate migration 142; explicitly map existing Site/customer/ConfigKey rows to typed profile values (do not infer physical table names as business rules).
2. Add the HVN-PGH adapter interface without removing the current configuration schema.
2. Implement IHvnPghDeliveryAdapter (or equivalent) to load legacy order/configuration data and return canonical order/line records.
3. Add/verify canonical DeliverySessionId on commands and read model; migrate existing session-scoped procedures incrementally.
4. Change view screen to read canonical session state. Remove view-host table creation only after all callers are moved.
5. Change scanner screen to submit idempotent scan commands against the same session.
6. Move scan validation and allocation authority from RAM to persisted server state; RAM may cache display state only.
7. Replace customer table selection with DeliveryKind/OrderSource discriminators in repositories/procedures.
8. Convert confirm to one transaction: idempotency claim, allocation revalidation, canonical MES ISSUE posting, shipment record and transaction references.
9. Run dependency search and tests; then retire legacy profile columns, machine locks and physical tables in separate cleanup migrations.

### Migration safety rules

- Do not drop or rename the current customer configuration table while HVN-PGH UI still reads it.
- Do not create or alter tables from form/scanner/view startup.
- Do not perform a second quantity write to StockTP/SlotLot after MES movement posting.
- Do not use an in-memory FIFO cache as stock authority.
- Do not mark a shipment complete unless canonical inventory posting and shipment state commit atomically.
- A new customer should be onboarded through profile + part cross-reference + order adapter configuration, not new physical tables or customer-specific UI branches.

### Acceptance criteria for HVN-PGH

- Existing HVN-PGH configuration still loads and its order source remains readable through the adapter.
- Opening View on a clean migrated database executes no DDL and does not acquire a scan writer lease.
- Scanner and View display the same DeliverySessionId and persisted scan/allocation state across machines.
- Duplicate scan and duplicate confirm are idempotent.
- Concurrent shipment confirmation cannot overdraw canonical available balance.
- A new customer can be configured without adding a host-specific table or changing MES core code.



## Durable session read-model foundation (migration 137)

Added:
- `MES.FVN_DeliverySession` with server-generated `DeliverySessionId`, site/customer/kind/source/date/hour, lifecycle status, actor and rowversion.
- `MES.FVN_DeliverySessionLine` with stable source-line key, customer/catalog/factory part identifiers and required/allocated/shipped quantities.
- TVP `MES.FVN_DeliverySessionLineInput` and procedures to create a session, replace its unallocated order lines, and read the session/line projection.
- C# `DeliverySessionContext` and `DeliverySessionReadModelRepository`, including a typed session-context API and TVP payload factory.

Migration 137 is non-destructive and requires 134. Migration 135 is reserved for canonical inventory balance views and migration 136 for canonical FIFO allocation. It does not copy live TMP rows automatically; the source mapping differs across IFS, TableOrder, GiaoDB and customer-specific legacy tables, and an unreviewed conversion could silently alter delivery quantities or customer-part mapping.

## Cutover status — explicitly incomplete

| Requested outcome | Current state |
|---|---|
| 1. Move order data to a `DeliverySessionId` read model | Persistent schema and repository foundation added; existing order-load flows are not yet switched and legacy rows are not backfilled |
| 2. Replace TMP/DOCQR table-name APIs with session context | New typed API exists for new code; old interfaces and callers remain active |
| 3. Audit every `EnsureViewTable` caller | Factory-time DDL removed; known IFS View load path now validates pre-provisioned table only. Full repository-wide caller audit still required |
| 4. Remove host snapshots and legacy APIs | Not safe yet. View order loading and legacy QR/lot workflow still read/write these tables; removal now would break delivery |

Migration 137 and the new C# files are source commits only. Before production cutover, wire every order source to session creation + line replacement, switch View/QR/lot/confirmation reads and writes to the session/read model, migrate active session data with reconciliation, and add tests for concurrent View/QR stations. Only then remove legacy table provisioning and repository APIs in a separate breaking migration.

No Windows build or SQL Server execution was performed during this source-only change.

## Persisted scan and allocation schema (migration 138)

Added a persistence layer after migrations 136/137:
- `MES.FVN_DeliveryScan` records session-scoped QR hash, parsed LOT/part/quantity, validation state and scanner audit. Unique `(DeliverySessionId, QrHash)` provides the database idempotency boundary.
- `MES.FVN_DeliveryAllocation` records the delivery line and scan against canonical `MaterialLotId + LocationNo + StockState + AllocatedQty`; the posted `InventoryTransactionId` is retained and unique when present.

Migration 138 is schema-only. It does not yet implement the Scan, FIFO allocation, Preflight or Confirm procedures, and does not reserve or decrement stock. Those operations remain the next runtime cutover step and must revalidate/post through the canonical inventory ledger in one transaction. No SQL Server execution was performed for migrations 137/138.

## Session scan and FIFO reservation runtime (migration 139)

Added `MES.usp_FVN_Delivery_ScanAndAllocate`:
- accepts `DeliverySessionId` and `DeliverySessionLineId` rather than table names;
- hashes QR payload in SQL and enforces one scan per `(session, hash)`;
- rejects retries that reuse a QR with a changed line or quantity;
- validates the line's resolved `FactoryPartNo` and outstanding quantity;
- reserves canonical available stock FIFO by LOT/location with `UPDLOCK, HOLDLOCK`, increasing `InventoryBalance.ReservedQty` and recording allocation rows in the same transaction;
- updates the line's allocated quantity and moves the session to PREPARING.

This is the first delivery runtime operation wired to the durable session/allocation model. It is not the complete delivery cutover: the caller must still resolve legacy/customer QR formats into the session line; the legacy order loader and View/scanner UI remain; Preflight and Confirm are not yet session-native. Confirm must release reservation and post ISSUE through 025 atomically, retaining the transaction ID on the allocation. No SQL execution/build validation was performed.

## Session-native preflight and confirmation (migrations 140-141)

Migration 140 adds a location-native PCTP posting adapter that accepts `LocationNo` directly, validates it against active IFS location master data and delegates to the canonical `MES.usp_PostInventoryMovement`. This is a SlotId-free sibling of the original migration 025 adapter, which remains for legacy callers. The same migration adds read-only `MES.usp_FVN_Delivery_Preflight` and exposes a decision output for atomic confirmation.

Migration 141 adds `MES.usp_FVN_Delivery_Confirm`. In one transaction it locks the session, runs preflight, releases each reserved quantity, posts canonical ISSUE with a stable allocation idempotency key, records `InventoryTransactionId`, marks allocations/scans/lines and closes the session. A repeated confirm on a CONFIRMED session returns the posted rows without re-posting.

This completes a **SQL-side session Scan → FIFO reserve → Preflight → Confirm path**, but not the application cutover. The typed repository now exposes `ScanAndAllocate`, `Preflight` and `Confirm`, yet no existing View/scanner/order loader has been wired to those methods in this step. `DeliverySessionReadModelRepository` now exposes typed `ScanAndAllocate`, `Preflight` and `Confirm` methods and returns all SQL resultsets through `DataSet`. The old 119 flow, TMP/DOCQR order sources, host snapshot and machine-lock mechanism remain until the adapter and UI are migrated. The SQL has not been executed against SQL Server and the WinForms project has not been built; treat these as committed source, not runtime-validated production code.

## Atomic customer order → session adapter

Added `DeliverySessionOrderAdapter` and `DeliverySessionReadModelRepository.CreateSessionWithLines`. The adapter converts a loaded source `DataTable` into canonical session lines and creates the session plus lines in a single SQL transaction; a line-validation failure rolls back the session creation. It accepts a code-resolution callback returning `CustomerPartNo`, `CatalogNo` and `FactoryPartNo`, preserving the one-point code translation rule rather than treating customer part numbers as factory inventory part numbers.

The adapter is compiled into the WinForms project and exposed through the delivery module factory. It is not yet called by `PhieuLoadService`; the current UI still loads through TMP/DOCQR. This is a ready integration boundary, not the completed order-source cutover. The resolver must be implemented against the approved mapping/master data before replacing the legacy loader.



## Remaining delivery policy rules

Policy flags have no database defaults; every save must provide explicit values. The typed profile currently records PO release and shipment requirements, but does not yet model delivery calendar/schedule validation (customer delivery windows, requested-vs-approved date/time, or shipment slot capacity). These rules remain an explicit ADR follow-up and must be implemented before profiles are used to authorize shipment. `RequireShipment` is a profile policy flag, not proof that an actual shipment document has been created.
