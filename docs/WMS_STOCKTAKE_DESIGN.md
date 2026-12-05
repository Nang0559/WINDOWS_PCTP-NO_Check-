# MES Stocktake — design and implementation contract

## 1. Purpose

Provide one controlled stocktaking workflow for physical warehouse areas:
- `PART`: component warehouse;
- `WIP`: production/WIP warehouse;
- `FG`: finished-goods warehouse.

Stocktake is a business document and audit workflow. It is not a second inventory ledger and it must not update stock quantity columns directly.

## 2. Canonical inventory constraints

- LOT identity is `MES.FVN_MaterialLot` keyed by `MaterialLotId` and (SiteCode, PartNo, LotNo).
- Current quantity authority is `MES.FVN_InventoryBalance`, at Site + Part + MaterialLot + LocationNo + StockState.
- Quantity movements are immutable rows in `MES.FVN_InventoryTransaction`.
- All approved variances are posted through `dbo.usp_FVN_PCTP_PostStockMovement` as `ADJUST_IN` or `ADJUST_OUT`, and the returned InventoryTransactionId is saved on the stocktake line.
- Never write `FVN_STOCKTP`, `FVN_SlotLot`, or InventoryBalance directly from the stocktake UI/repository.

## 3. Document lifecycle

`DRAFT → COUNTING → SUBMITTED → APPROVED → POSTED`

Alternative terminal state: `CANCELLED`.

- Create: capture the expected on-hand quantity for every canonical LOT/location/state in the selected Area and optional Warehouse. The snapshot is immutable evidence of what the system showed when counting began.
- Count: operators enter physical counted quantity by LOT/location/state. A line can be recounted; the latest count is retained with actor/time.
- Submit: requires every snapshot line to have a count. After submit, count values are locked.
- Approve: a different user reviews variances and approves/rejects. A rejected document returns to COUNTING with an audit reason.
- Post: each non-zero variance creates one idempotent ADJUST_IN/ADJUST_OUT ledger movement. The header becomes POSTED only after all movements and line transaction IDs commit in one SQL transaction.
- Cancel: only before posting; never delete evidence.

## 4. Scope and location model

- Site is mandatory and comes from the active application Site context.
- Area is mandatory and restricted to PART/WIP/FG according to the user's effective data scope.
- Warehouse is optional; when supplied it must belong to the selected Site and Area.
- Scope is resolved through Site → Area → Warehouse → Rack → Slot and the active primary Slot → MES Location mapping. PART/WIP use the active Slot Area assignment; FG is selected by the FG AreaCode on its Warehouse because the legacy Slot Area table was originally constrained to PART/WIP.
- A0 virtual slots are not physical count locations and have no IFS/MES Location mapping. They are excluded from physical stocktake; the create result must report this explicitly rather than inventing a location.
- Since canonical quantity is held by MES LocationNo (not physical SlotId), the count line is per LocationNo + LOT + StockState. SlotId is retained only as the mapped posting route. Duplicate slots mapping to the same LocationNo must not duplicate expected quantity.

## 5. Count and posting safeguards

- Expected quantity is captured from `MES.FVN_InventoryBalance.OnHandQty`; reserved quantity is retained as context and is not subtracted from physical on-hand. Summary screens must not sum quantities across unlike IFS UOMs; variance review is line/PartNo/UOM based.
- A negative variance cannot consume reserved quantity. If the physical count is below reserved quantity, the variance must be resolved through the reservation owner before posting; the system must fail closed.
- Count values are non-negative decimal quantities (IFS UOM); no implicit integer rounding.
- Zero variance is recorded but does not create a movement.
- Repeated posting is prevented by a stable idempotency key per stocktake line.
- Approval is four-eyes: approver must differ from the last counter.
- A posting failure rolls back all adjustments for the document; no partial POSTED document.
- Snapshot is not a movement freeze. Before deployment, operations must schedule a controlled count window or reconcile movements that occurred after snapshot. The first implementation records SnapshotAtUtc and the operator must verify movement activity before approval. A future hard-freeze requires a shared guard in the central inventory posting procedure and is intentionally not simulated by UI-only locking.

## 6. Authorization

Application authorization must check both function permission and effective data scope:
- view/create/count/submit/approve/post/cancel are separate actions;
- scope must include Site and selected Area; optional Warehouse scope is also enforced;
- fail closed when no matching scope exists.
The initial UI must not infer permissions from the status-bar bitmask. Use the existing AuthorizationGuard / UserSession data-scope services.

## 7. UI workflow

1. Stocktake register: Site, Area, Warehouse, status, count number, created time, owner, variance totals.
2. Create stocktake: choose Area and optionally Warehouse; preview location/LOT line count before creating.
3. Count workspace: scan/search Part + LOT/QR, show expected quantity (blind-count mode may hide it), enter physical count, save/recount, show progress.
4. Review: variance-only filter, expected/counted/delta, reserved quantity, last counter, reason.
5. Approve and post: explicit confirmation, four-eyes check, posting result and InventoryTransactionId drill-through.
6. Audit: immutable count history and ledger transaction links.

## 8. Rollout order

1. Review this document and confirm scope with warehouse supervisors.
2. Apply migration 204 after the existing migration 203 and verify `MES.FVN_SchemaMigration`.
3. Build repository/service and the DevExpress register/count/review screens.
4. Add permission/data-scope grants for PART/WIP/FG and test each role/site.
5. Test duplicate click, concurrent count edits, reserved stock, repeated approval/post, partial failure rollback, multi-location LOT, A0 exclusion, and movement-after-snapshot handling.
6. Only after clean SQL integration and local WinForms build, enable the menu item.

## 9. Compatibility

Target database: SQL Server 2016 RTM (13.0.1742.0), compatibility level 130.
- No `CREATE OR ALTER`.
- No `STRING_AGG`, `DROP IF EXISTS`, or newer syntax.
- Use guarded create-stub + ALTER for programmable objects.
- Run scripts with a batch-aware executor that stops on the first SQL error.
