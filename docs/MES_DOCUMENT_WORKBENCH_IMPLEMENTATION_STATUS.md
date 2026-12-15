# MES Document Workbench - Implementation Status

Branch: `fix/customer-label-scan-routing`
Status date: 2026-12-15
Functional contract: `docs/mes-document-workbench-spec.md`
Source audit: `docs/MES_DOCUMENT_WORKBENCH_IMPLEMENTATION_AUDIT.md`

## Implemented in source

### Menu and authorization

- Retained the existing Shell and module entry points; no Shell rewrite.
- Removed the standalone HU packing menu and its handler. HU identity/label creation is reached only from receipt/output workflows.
- Moved HU label history into the shared traceability/report area and mapped it to `REPORT.TRACEABILITY`.
- HU label history now requires the selected Site scope and validates that the scanned HU QR belongs to that Site before reading print history.
- Moved packing specification and CORQ rule configuration into the master-data/configuration area.
- Mapped CORQ rule, queue, issue and receipt entries to their corresponding function codes.
- Moved document designer, data-source designer and menu designer together under system administration; removed duplicate menu entries.
- Updated the IFS map flow to point to Sales Part mapping rather than the old comparison route.

### PO linh kiện

- The existing PO detail workbench retains PO lines, received LOT/box list and workflow history.
- The selected PO opens the receiving screen directly.
- Receipt quantity is divided into HU boxes using the configured Site + supplier + PartNo pack quantity; the last box may be partial.
- Each receipt batch has its own receipt reference and deterministic per-box idempotency keys. Retry does not create a second receipt for a box already committed.
- Original HU label requests are created as part of the confirmed receipt transaction; the client prints the resulting request after the receipt is committed.
- The old PO-level carton/pallet label builders are blocked by the new guard migration.
- Reprint uses the existing HU QR/identity.

Important remaining data-model issue: the existing component PO release process generates an internal `ComponentLot.LotNo` before receipt. Migration 032 also backfilled `MaterialLot.SupplierLotNo` from that internal `LotNo`. The current receipt UI does not capture a supplier-provided LOT separately. Therefore the current field must not be interpreted as a verified supplier LOT.

### Production order

- The existing production execution form remains the entry point; the output distribution/hand-over screen is embedded in the selected order/LOT workflow.
- Package build is guarded at the database boundary and cannot run before a confirmed FG handover.
- The order action now opens a picker listing every eligible final-output execution with positive OK quantity, distribution status and hand-over timestamp/user. The user can reopen a prior output event rather than only the latest one.
- Each output execution retains its own distribution and box identities.
- FG warehouse receiving remains a separate warehouse-owned queue, preserving department authorization boundaries.

### Phiếu giao hàng

- The Delivery Session execution form now shows session information with the item list and includes a read-only `Lịch sử / truy vết` tab.
- The timeline covers session creation, item lines, QR scans, FIFO allocations, inventory issue posting and session confirmation/cancellation.
- The form refreshes the timeline after scan/allocation and after final confirmation/cancellation. After a successful post, the form stays open so the operator can inspect the final timeline before closing.
- The timeline read model is session-scoped in the service and Site/customer-scoped before it is loaded.

## Migration numbering - do not use the superseded names

The repository already had migration 318 for NO_TRACK policy visibility. The component pre-receipt HU guard was renumbered to avoid a duplicate migration ledger version.

Current files:

1. `319_MES_ProductionHandoverBeforePackageBuild.sql` — requires 251 and 254.
2. `320_MES_ComponentLabelsOnlyAfterReceipt.sql` — requires 063, 295 and 303.
3. `321_MES_ComponentReceiptOriginalLabelAfterReceipt.sql` — requires 303 and 320.
4. `322_MES_DeliverySessionTimelineReadOnly.sql` — requires 143.
5. `323_MES_ComponentDemandReviewExcludeNoTrack.sql` — requires 187, 191, 198 and 318.

Existing `318_MES_NoTrackPolicyVisibilityAndVietnameseBlock.sql` remains unchanged and retains `Rollback/318_ROLLBACK.sql`.

Numbering was made contiguous before anything beyond 319 was applied: the former 322/323/324/325 are now 320/321/322/323 (component labels only after receipt, original HU label after receipt, delivery session timeline, review excludes NO_TRACK). The superseded component-guard file numbered 318 and the earlier 320/321 files were removed. Use the matching 320/321/322 diagnostics and rollback notes. Migration 320, 321 and 322 are forward-only safety/read-model changes; their rollback notes intentionally do not restore unsafe pre-receipt label behavior or drop a procedure that may be in use.

No migration has been applied to the user's live database by this work.

## Validation observed

- Desktop runner build: passed on the latest completed QC run.
- Targeted contracts for PO receipt packing/label timing, production handover/history selection, delivery timeline, Site-scoped HU label history, menu contracts and SQL Server 2016 IFS view syntax: passed.
- Full unit regression suite: 1,915 passed; 179 failed elsewhere in the existing suite. The targeted tests above were not in the failure list.
- SQL engine integration in the PCTP QC workflow did not complete cleanly: its disposable fixture is missing `FVN_PhieuXuLyBatThuongCT`.
- The separate schema 5-run workflow also stops because `SQL/FVN_PCTP/03_Warehouse/LegacyCandidates/PCTP_InternalTransfer.sql` is missing from checkout. Neither workflow is evidence that the new migrations have run on a live database.
- HU legacy split/combine guard: passed.
- Canonical stock legacy-reference guard: still reports +93 `FVN_SlotLot` references in the branch-wide comparison. Comparing the new work from commit `0f7225a0a9955526d96ad993bfe0aae89dc341c8` to the current branch head shows zero added or removed `FVN_SlotLot` references in this implementation batch.

## Confirmed supplier LOT rule

The business decision is confirmed: one PO line belongs to exactly one supplier, but it may be received in multiple receipt events and each event may have a different supplier-provided LOT. The supplier LOT is receipt-event data and must remain distinct from the generated internal MES LOT.

The current schema is not yet compliant: one generated ComponentLot/MaterialLot is currently associated with a PO line, and migration 032 backfilled SupplierLotNo from the internal LotNo. That historical value is not verified supplier data. A coordinated SQL + C# redesign is required before enabling supplier LOT capture; do not add a UI-only field or treat the generated value as supplier LOT. The full data contract is in section 2.1 of `docs/mes-document-workbench-spec.md`.



### Standard shell menu implementation (2026-12-15)

The default Shell navigation has been regrouped for a first user review while preserving existing menu item names, click handlers, function-code checks, Site scope checks and form entry points:

1. **Linh kiện PART**
2. **Sản xuất MES**
3. **Kho thành phẩm**
4. **Giao hàng** (customer order upload/manage/history is now a subgroup here)
5. **Kiểm kê kho** (shared stock/QC/box history reports are nested here)
6. **Nhập kho & QC / Xử lý hàng lỗi**
7. **Thiết lập Master (IFS & Map)**
8. **Cấu hình hệ thống**

FG Control Tower and FG flow console are now under Kho thành phẩm. The previous standalone top-level Đơn hàng khách hàng and Tra cứu & Báo cáo groups are removed from the default root menu. No standalone generic HU-management or box-label creation menu was added. The existing "Màn hình UI" dynamic group remains available when configured, and saved user menu profiles can still rearrange registered items.

Source-level contract tests were updated for the new group order and ownership. GitHub Actions was triggered by the push; final test/build results must be checked before treating the menu as build-verified. This is a Shell navigation change only: it does not claim that the PO/order/delivery document workbenches or the supplier-LOT redesign are complete.

### Receipt supplier-LOT source audit (2026-12-15)

The current source has now been checked against the approved supplier-LOT rule:

- `032_MES_ComponentLotCanonicalReceiptPosting.sql` creates one canonical MaterialLot link per released ComponentLot/PO line. Its backfill and release procedure populate `SupplierLotNo` from the generated internal `LotNo`; this is legacy/unverified data, not supplier evidence.
- The same migration's `usp_FVN_ComponentReceipt_Post` selects `MaterialLotId` from `MES.FVN_ComponentLot` using the scanned PO-release QR. It does not accept a supplier LOT value and posts the receipt against that single MaterialLot.
- `303_MES_HandlingUnitReceiptForwardRepair.sql` and `321_MES_ComponentReceiptOriginalLabelAfterReceipt.sql` derive the HU content MaterialLot from `FVN_ComponentLot`. Therefore a procedure-only change would cause receipt inventory and received-box identity to diverge.
- `ComponentReceiptRequest` currently has no supplier-LOT property. `ComponentReceivingRepository` sends no supplier LOT parameter, and `ComponentReceivingQuery.LotSql` presents ComponentLot rows with receipt aggregates rather than a receipt-event supplier-LOT view.
- Consequently, the supplier-LOT workflow is not safe to activate until the authorization QR is separated from physical received-box identity and the receipt line becomes the source of truth for MaterialLot/HU/label/inventory posting.

The approved implementation boundary and acceptance tests are recorded in section 2.1.1 of `docs/mes-document-workbench-spec.md`. This commit is documentation/audit only: no C# behavior, SQL procedure, migration ledger, or live database was changed.


## Remaining before calling the workflow complete

1. Implement the coordinated multi-supplier-LOT-per-PO-line data model and receipt posting path described above. Preserve legacy rows as unverified; do not fabricate receipt events or supplier LOT values.
2. Add the shopfloor manual split/merge workflow inside the component PO and production output documents. `HandlingUnitOperationService` exists, but a complete role-scoped UI, source-document context, and label-print flow are not yet wired into both workbenches.
3. Finish the order-centric presentation of all production detail/history tabs. Existing production forms are reused rather than replaced with a complete order workbench.
4. Apply migrations only after read-only prechecks pass on the target SQL Server 2016 database, then run supplied diagnostics and end-to-end receipt/output/delivery tests.
