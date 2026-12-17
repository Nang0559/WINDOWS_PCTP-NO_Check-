# B7R2 -> FVN_PCTP data synchronization

This folder contains the controlled migration workbench for finished-goods (FG) inventory and delivery history from the legacy `B7R2` database into `FVN_PCTP`.

## Scope

Included legacy evidence:
- `dbo.STOCKTP`: FG LOT receipt/production attributes and legacy summary quantities.
- `dbo.SlotLot`: physical carton/slot LOT snapshots.
- `dbo.StockHistory`: legacy stock movement history.
- `dbo.LUUPHIEUGIAOHANG`: delivery documents and LOT tokens.
- `dbo.LUUDOCQRCODE`: delivery QR reconciliation evidence.
- `dbo.Purchase_Order_YMVN`, `dbo.Purchase_Order_HTN`: order context only.
- `dbo.B20Item`: legacy item-code evidence for mapping review; its identity is not copied into the target.

Not migrated: BOM, raw materials, WIP/component stock, MES production orders, production execution, and Bravo master-data identities as target primary keys.

## Database topology

Both databases are on the same SQL Server instance. Run scripts while connected to `FVN_PCTP`; source reads use three-part names such as `[B7R2].[dbo].[STOCKTP]`. No Linked Server is required.

## Target architecture

1. **Run control** — each extraction has a `SyncData.RunId`, mode, status and timestamps.
2. **Immutable staging** — one source row per `SyncData.SourceRow`, preserving JSON payload, source table/key, row hash and extraction time. The source database is read-only from this workflow.
3. **Mapping & validation** — part, LOT, warehouse, slot and delivery references are resolved explicitly. Ambiguous or missing mappings are reported, never guessed.
4. **Canonical target posting** — after mapping approval, FG LOTs are created through `MES.usp_FVN_MaterialLot_Ensure`; receipt and delivery movements must be posted through the canonical MES ledger APIs and existing delivery workflow. Do not write `MES.FVN_InventoryBalance`, `MES.FVN_InventoryTransaction`, `dbo.FVN_STOCKTP` or slot projections directly.
5. **Reconciliation** — compare source closing FG quantity to target opening/migrated quantity by part + LOT + warehouse/location; report source delivery rows against target delivery headers and LOT links.

## Important target contracts already present in this branch

- Canonical LOT: `MES.FVN_MaterialLot`, identity is SiteCode + PartNo + LotNo; use `LotType='FG'`.
- FG LOT register attributes: `MES.FVN_FgLotReceiptRegister`.
- Canonical inventory ledger/balance: `MES.FVN_InventoryTransaction` and `MES.FVN_InventoryBalance`.
- Delivery header: `dbo.FVN_LUUPHIEUGIAOHANG`; LOT detail: `dbo.FVN_LUUPHIEUGIAOHANG_Lot`.
- Delivery LOT resolver: `MES.usp_FVN_DeliveryLot_Resolve`.
- Legacy ItemId5 mapping: `MES.FVN_ProductionLotItemCodeMap`; never assume Bravo `B20Item.Id` is the new ItemId.
- Physical rack/slot are independent of IFS LocationNo. Use the active warehouse/rack/slot/location mapping; do not hard-code SlotId=1.

## Run order

1. Apply `001_SyncData_Staging.sql` once in `FVN_PCTP`.
2. Run `010_SyncData_Extract_B7R2.sql` with `@DryRun=1` to validate source objects and preview counts. Set `@DryRun=0` to persist a staging snapshot only (no target business data is changed).
3. Run `020_SyncData_StageReport.sql` to inspect staged counts, hashes and duplicate keys.
4. Run `030_SyncData_BuildMappingCandidates.sql` to build exact-code part candidates and `FVNFG|<legacy LOT>` candidates. Candidates are deliberately unapproved; review `SyncData.PartMap` and approve only after checking the actual IFS part identity.
5. Review candidates. Use `035_SyncData_ApprovePartMap.sql` to approve one exact legacy-part mapping at a time, then `036_SyncData_ApproveLotMap.sql` to approve one exact LOT mapping at a time. Both scripts default to preview (`@Confirm=0`); change to `1` only after verifying the displayed row.
6. Run `040_SyncData_CutoverPreflight.sql` for quantity diagnostics, open rejects, mapping readiness, and the actual active Warehouse/Rack A0/Slot 1/FG location mapping. A missing or multiple slot mapping is a stop condition.
7. Run `050_SyncData_DeliveryEvidenceAudit.sql` to review legacy delivery and QR evidence, malformed quantities/dates, missing LOT/part codes and PO references. This is audit-only; it does not create delivery rows or deduct stock.
8. Do not apply inventory or delivery data yet. Choose and document a single cutover timestamp and opening-balance vs full-event-replay strategy, then implement and test a separate controlled APPLY script.

## Safety gates

- Extraction never updates/deletes rows in `B7R2`.
- Staging is append-only per RunId; re-running creates a new RunId, not an overwrite. Extraction inserts are transactional; a failed extraction rolls back staged rows and marks its Run as FAILED.
- No stock movement is posted by the extraction, candidate-mapping, or preflight scripts.
- Exact `PART`/`B20Item.Code` equality only creates a review candidate; `Approved` remains 0 until the operator approves the exact row through 035. No automatic fuzzy mapping is performed.
- LOT mappings are individually approved through 036 only after their corresponding part mapping is approved.
- Canonical LOT candidates are `FVNFG|<legacy LOT>` and must fit the target 120-character LOT limit; overlength values are rejected, never truncated.
- `STOCKTP.SLCONLAI` is a historical snapshot, not automatically a valid opening balance. Reconcile it against receipts, issues and `SlotLot` before using it.
- `vNhapTP` is a production receiving worklist/statistical view; do not import every row as received FG.
- Legacy `StockHistory` rows are evidence. Do not replay them as new stock movements if the selected opening-balance cutover already includes their effects.
- The requested defaults `SiteCode=VN2W`, `Warehouse=40-FG`, `Rack=A0` are validation expectations, not permission to fabricate missing target master/location records.
- Prefix `FVNFG|` is reserved for the migrated canonical LOT key. Keep the original LOT in the staging evidence and mapping record.

## Why there is no one-click APPLY script yet

The checked-in target branch contains multiple generations of inventory posting, slot allocation, delivery, and unified-carton lifecycle procedures. A safe cutover must choose one explicit cutover timestamp and one of two strategies:
- opening-balance snapshot at cutover (then preserve earlier history as audit-only), or
- full chronological replay of all receipts/issues (only if every legacy event is complete and deterministic).

Those strategies must not be mixed. The staging and profiling layer is intentionally implemented first; a posting script must be bound to the exact deployed migration chain and validated on a restored database copy before production use.
