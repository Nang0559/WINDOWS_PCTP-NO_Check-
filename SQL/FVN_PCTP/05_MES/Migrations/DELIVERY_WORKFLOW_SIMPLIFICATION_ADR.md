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

Use normalized DeliveryKind/OrderSource/LabelProfile fields instead of boolean combinations. A new customer should be onboarded by master data and cross-reference, not by creating SQL tables or editing application code.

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
