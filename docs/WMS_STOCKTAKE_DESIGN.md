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

## 10. Controls added by migration 206

**Warehouse freeze (replaces "snapshot is not a freeze" for sites that use it).** `usp_FVN_Stocktake_Freeze` records an active freeze for the stocktake's Area/Warehouse. A trigger on `MES.FVN_InventoryTransaction` then refuses any ledger row whose From/To Location is covered by an active freeze (error 58500) until `usp_FVN_Stocktake_Unfreeze`. Only the stocktake's own `STOCKTAKE` adjustments pass, and only while its header is `APPROVED` inside `ApproveAndPost`. `ApproveAndPost` locks the freeze row before the drift check, so the check-then-post race is closed. The freeze stays after POSTED until someone reopens the warehouse. Not covered: legacy tables outside the MES ledger, and transactions that were already open when the freeze started (the drift check catches those; Rebase, then recount). Policy `RequireFreeze=0` switches the requirement off.

**SQL-side permission.** Every stocktake procedure resolves `@ActorCode` to `SEC.UserAccount` and re-checks function/action and Area/Warehouse scope (port of `UserSession.HasDataScope`; keep the two in step). Actions are unchanged: create=CREATE, count/submit/cancel/reopen/rebase/add-line=EDIT, reject/approve/reasons=APPROVE. New functions: `WAREHOUSE.STOCKTAKE_FREEZE` (CONFIRM = close, CANCEL = reopen), `WAREHOUSE.STOCKTAKE_UPLOAD` (CREATE = import counts, CONFIRM = confirm match), `WAREHOUSE.STOCKTAKE_POLICY` (ADMIN). Data scope for the new functions is taken from `WAREHOUSE.STOCK_ADJUST`. Limit: `@ActorCode` is still sent by the client over one SQL login, so this stops a direct caller who names an account without the right, not one who names an account that has it. Real enforcement needs per-user SQL identity.

**Variance policy (`MES.FVN_StocktakePolicy`, per Site and Area or `*`).** Defaults: recount when |variance| exceeds 2% of expected (found stock with expected 0 always counts as exceeding), optional absolute-quantity threshold, recount by a different person, reason required for every non-zero variance. The first count over the threshold is flagged `RecountRequired`; Submit and Approve refuse while any flag stands; the second count is final. The default percentages are a starting assumption, change them with `usp_FVN_Stocktake_SetPolicy`.

**Blind count compatibility.** The counter only sees that a line needs recounting, never the quantities or the percentage. The reason is entered by the reviewer at the approval step (`usp_FVN_Stocktake_SetVarianceReason`, status SUBMITTED), where the variance is visible; `ApproveAndPost` refuses lines that need a reason and have none (58520). A reason is dropped if the counted quantity changes.

**Operations.** Count sheet print and Excel template (no expected quantity); Excel import through a table-valued parameter with per-row result and all-or-nothing option (`usp_FVN_Stocktake_ImportCounts`, audited in `FVN_StocktakeImportBatch`); bulk "confirm match" for uncounted, non-drifted lines (reviewer permission, because it shows the expected quantity; the confirmer counts as a counter for four-eyes). Imported and confirmed counts go through the same two-pass rule as manual counts.

## 11. Follow-ups (migration 207, screens)

**Added lines and recount.** A line added outside the snapshot has expected 0, so it is 100% off and the default policy forces a recount by another person. Policy flag `ExemptAddedLines` (migration 207, default 0 = strict) exempts `IsUnexpected` lines from the recount only; the reason at approval and four-eyes stay mandatory.

**Rollout order.** Migrations 204 → 205 → 206 (→ 207) before the application build that reads them. The stocktake screen checks migration 206 on open. The three new functions (`STOCKTAKE_FREEZE/UPLOAD/POLICY`) are read at login, so users sign in again after the grants.

**Freeze first, then count.** Counters hold EDIT only and cannot close the warehouse (`STOCKTAKE_FREEZE.CONFIRM`). The approver closes it first; with `RequireFreeze=1` SQL refuses count, add-line, import, confirm-match, submit and approve until then (error 58504). The screen shows what to do and who can do it.

**SQL-side permission limit.** The check proves that the named `@ActorCode` holds the right, not that the caller is that account (one SQL login for the whole application). This is a known, accepted limit, not fixed in code. Closing it needs a per-user SQL identity (or signed, server-issued actor tokens) and is out of scope here; audit rows keep the claimed actor, so treat them as claims, not proof.

**Monitoring screens (read-only).** "MES Control Tower - Dòng chảy kiểm kê kho" (5 stages: 01 close warehouse, 02 counting, 03 review, 04 posted but still frozen, 05 done) and "Quản lý luồng dữ liệu kiểm kê" (6-lane map, same mould as the FG / component consoles). One grid row = one stocktake document from `MES.vw_FVN_StocktakeSummary` plus drift / added-line counts. Permission `WAREHOUSE.STOCK_VIEW` with AREA (and WAREHOUSE) scope, like the stocktake screen. Variance, drift and missing-reason counts are hidden unless the user has `WAREHOUSE.STOCK_ADJUST.APPROVE` in the Area (blind count). Open documents and documents whose warehouse is still frozen always show; closed ones only inside the date range. No write path: actions stay in the stocktake screen.

## 12. Review follow-ups (migration 208)

1. **Freeze lifetime.** The freeze belongs to the stocktake, not to a person's memory: posting and cancelling release it in the same transaction (event `UNFROZEN`, "Tự mở kho ..."). "Mở kho" remains for releasing an OPEN stocktake. Stage 04 of the Control Tower ("Ghi sổ & mở kho") now only shows legacy or abnormal rows.
2. **ActorCode normalisation.** Every procedure that compares the actor with CreatedBy / CountedBy / SubmittedBy trims it first.
3. **Cancel vs Reject.** A SUBMITTED stocktake is a document awaiting a decision: cancelling it needs `APPROVE`.
4. **Authentication.** SQL checks authorise the named account; they do not authenticate the caller (one SQL login, client-sent ActorCode). Four-eyes, freeze and permissions are business controls, not security boundaries against anyone holding the connection string. Accepted; closing it needs per-user SQL identity or server-issued tokens.
5. **Blind count.** Enforced when reading: `usp_FVN_Stocktake_ListLines` returns system quantities only to an actor with `STOCK_ADJUST.APPROVE` who asked for them. The checkbox is now only the reviewer's choice to ask. Same ActorCode limit applies.
6. **Policy defaults** are strict (every variance needs a reason, added lines are recounted). Choose thresholds per Site / Area before go-live with `Diagnostics/StocktakePolicyReview.sql` and `usp_FVN_Stocktake_SetPolicy`.
7. **Thresholds** are "exceeds" (`>`) for both percentage and quantity.
8. **Ledger fence cost.** The trigger evaluates `vw_FVN_StocktakeFrozenLocation` for each ledger insert while any freeze is active: measure with `Diagnostics/StocktakeFreezeTriggerCost.sql` on a copy.
9. **Install checks.** Migration headers verify all nine `SEC.*` tables before altering the inline permission functions.
10. **RequiredMigration** is bumped when the application starts reading an object created or changed by a migration (now 208); optional migrations (207) are not required.
