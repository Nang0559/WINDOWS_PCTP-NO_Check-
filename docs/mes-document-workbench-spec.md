# MES Document Workbench Specification

Status: approved functional direction; implementation contract for PO linh kiện, lệnh sản xuất, and phiếu giao hàng.
Target branch: `fix/customer-label-scan-routing`
Database compatibility: SQL Server 2016. No `CREATE OR ALTER`. No schema mutation when opening a form.

## 1. Navigation and interaction contract

Keep the existing Shell and its menu handlers as the starting point. Preserve unrelated menu groups, authorization checks, document designers, QC, inventory count, defect handling, reports, and administration. Do not replace the Shell or create parallel legacy entry points.

The user journey is:

1. Select a module from the existing left menu.
2. Open that module's document list/work queue.
3. Open one document into a document workbench.
4. Perform actions from tabs inside that document. Do not create separate top-level menu entries for actions that belong to a document (FIFO pick, partial split, same-LOT merge, label print/reprint).

Menu wording for shopfloor users:
- Handling Unit / HU => Thùng hàng; HandlingUnitId => Mã thùng.
- HU Content => Hàng trong thùng.
- HU Lifecycle => Quá trình sử dụng thùng.
- Split / Merge => Tách thùng / Ghép thùng.
- Label Print / Reprint => In tem thùng / In lại tem.
- FIFO => Xuất theo thứ tự nhập trước.
- LOT => Mã lô.
- QR Scan => Quét mã thùng.

No standalone menu named "In tem linh kiện", "In tem thành phẩm", or generic "Quản lý HU".

## 2. PO linh kiện workbench

Open from the existing PO upload/manage entry point. Uploading or importing a PO must never create a physical box, HU, QR, label, receipt, or inventory quantity.

### Tabs

1. **Thông tin PO**
   - PO number, supplier, Site, order/expected dates, source (IFS/import), currency/UOM where relevant, document status.
   - PO lines: supplier part, customer/supplier reference, internal PartNo, description, ordered/received/remaining quantity.
   - Show mapping result and source reference. Missing or ambiguous PartNo mapping blocks receipt posting.

2. **Kế hoạch nhận hàng**
   - Expected date and planned quantity by receiving event.
   - Multiple receiving events per PO line; show completed, remaining, late, shortage/excess.
   - Planning is informational and does not post inventory.

3. **Xác nhận nhận hàng**
   - Create a receipt event against a selected PO line.
   - Capture actual PartNo, actual LOT, actual quantity, UOM, receipt timestamp, receiver, supplier delivery reference and discrepancy reason.
   - Validate Site, PO line, mapping, LOT, positive quantity, and duplicate source reference.
   - Only a successfully confirmed receipt is eligible for packing. Do not silently convert excess, wrong part, or NG into accepted stock.

4. **Chia thùng và phát hành mã thùng**
   - Select a confirmed receipt line and its PartNo + LOT.
   - Apply the configured packing rule; allow a final partial box.
   - Preview box count and quantities before confirmation.
   - Create one unique box identity per physical box, each containing exactly one PartNo + one LOT.
   - Print labels only after box creation. Label reprint reuses the same box identity and QR.
   - No box can be created from PO ordered quantity alone.

5. **Danh sách thùng của PO**
   - Box code/QR, PartNo, LOT, quantity, receipt event, warehouse/location, status, created/printed timestamps and actor.
   - Scan/open box details; show content and lifecycle.
   - Reprint preserves the same QR and identity.

6. **Tách / Ghép thùng**
   - Split a source box by quantity into a new child box; source and child remain traceable.
   - Merge is allowed only when Site, PartNo and LOT match and both boxes are eligible.
   - Reject mixed PartNo or mixed LOT; never silently normalize LOT.
   - New box identities are generated for split/merge outputs; source history remains immutable.

7. **Đối soát nhập kho** (receipt reconciliation; stock posting itself is done at tab 3)
   - Select confirmed boxes and verify actual quantity.
   - Assign warehouse, area, location/slot; validate that the location is valid for the Site and PART area.
   - Post stock-in through the canonical inventory posting path.
   - Inventory quantity is sourced only from InventoryBalance; transaction history is immutable.
   - Prevent double posting and prevent receipt/packing totals from exceeding accepted receipt quantity.

8. **Lịch sử PO**
   - Import/IFS sync, mapping decisions, receipt events, discrepancies, box creation, print/reprint, split/merge, stock-in, changes, user and timestamps.
   - Link to box/LOT traceability.

### 2.1. Supplier LOT and multiple receipts per PO line (confirmed decision)

A PO header and every PO line belong to exactly one supplier. A PO line may be received in multiple receipt events, and each event may carry a different supplier-provided LOT. The supplier LOT belongs to the receipt event/receipt line; it must not be inferred from or copied from the generated internal component LOT.

Required data model and posting behavior:

- Keep the PO line's supplier identity immutable after release; receipt posting validates that the supplier matches the PO header.
- Capture the supplier LOT explicitly for every accepted receipt line. Store the original value verbatim after trimming/normalizing only whitespace; do not overwrite it with an internal LOT number.
- Create/resolve a distinct canonical MaterialLot identity for each distinct Site + PartNo + Supplier + SupplierLotNo receipt lot. Different supplier LOTs on one PO line must never share a MaterialLotId.
- Keep the internal MES LOT/code separate from SupplierLotNo. The box QR identifies the physical box; each box contains exactly one PartNo and one canonical MaterialLot.
- Repeated receipts of the same supplier LOT may resolve to the same MaterialLot only when the identity tuple matches and the lot is still eligible. A different supplier LOT always resolves to a different MaterialLot.
- Receipt quantity, box creation, label issuance and stock-in are linked to the specific receipt event and canonical MaterialLot. Partial receipts remain independently auditable and idempotent.
- Duplicate supplier LOT text is not by itself a duplicate receipt. Duplicate source delivery reference/idempotency key is; quantity and receipt event validation remain mandatory.
- Existing historical rows whose SupplierLotNo was backfilled from generated ComponentLot.LotNo are unverified legacy values. Do not silently relabel them as supplier-provided LOTs. Preserve them as legacy/unverified until reconciled from supplier documents.

This requires a database migration and coordinated changes to the receipt request, repository, posting procedure, MaterialLot/HU creation and PO read model. Do not enable the new supplier LOT field in the UI until that complete path is deployed; a UI-only field would create false traceability.


### 2.1.1. Technical boundary required before implementation

The current implementation has a structural conflict with the confirmed rule and must not be extended by merely adding `SupplierLotNo` to the existing receipt form:

- `MES.FVN_ComponentLot` is currently generated at PO release and has one `MaterialLotId`. Its QR is also used as the source identity for the receipt/HU workflow.
- `MES.FVN_ComponentReceiptLine` copies that same `MaterialLotId` from `FVN_ComponentLot`; the current stock posting therefore posts every receipt event for that component LOT against one MaterialLot.
- The receipt-to-HU helper in migrations 303/321 also reads `MaterialLotId` from `FVN_ComponentLot` and uses it for the received HU content. Changing only the posting procedure would make the inventory transaction and physical box content disagree.
- Migration 032 historically populated `FVN_MaterialLot.SupplierLotNo` with the generated internal `ComponentLot.LotNo`. Those values are not evidence of the supplier's printed LOT.

Required redesign boundary:

1. Treat the PO-release `ComponentLot` QR as a PO-line/receipt authorization reference, not as the identity of received inventory or a physical stock box.
2. Every confirmed receipt line must carry the PO line, supplier, original supplier LOT, receipt event and a resolved canonical `MaterialLotId`. The MaterialLot identity must be resolved/created under a transaction-safe uniqueness rule for Site + PartNo + Supplier + normalized SupplierLotNo.
3. Generate the internal MES LOT independently for that supplier-lot identity. Do not use the supplier LOT as the internal LOT, and do not overwrite legacy internal LOTs.
4. Generate received physical boxes from the confirmed receipt line. Each box's HU content, QR/label request, receipt allocation and inventory transaction must all reference the same receipt-line MaterialLotId. The source PO authorization QR must not be repurposed as a mixed-lot physical HU.
5. A receipt event may contain multiple boxes, but all boxes generated from that receipt line must carry its single PartNo + MaterialLotId. A later receipt event with a different supplier LOT creates/resolves a different MaterialLot and a different set of boxes.
6. The procedure must validate supplier against the PO header, PartNo against the PO line, receipt quantity against the remaining PO-line quantity (with an explicit discrepancy/over-receipt policy), and idempotency before any stock/HU/label writes.
7. Use serializable/key-range protection or an equivalent unique-key retry pattern when resolving MaterialLot so concurrent receipt events cannot create duplicate identities. A unique index must reflect the actual normalized identity tuple; do not assume a case-sensitive database collation.
8. Preserve legacy receipt rows and existing HU/label/transaction lineage. Mark historical SupplierLotNo values sourced from internal LOTs as unverified; do not rewrite historical InventoryTransaction or HU content to pretend supplier data was captured.
9. Update the PO read model to show receipt events and their supplier LOTs, rather than presenting one ComponentLot row as if it were the supplier's actual delivery LOT.
10. Keep the entire operation atomic: receipt line, MaterialLot resolution, HU/box creation, label request and canonical InventoryTransaction must commit or roll back together. SQL Server 2016 syntax only; no `CREATE OR ALTER`.

Acceptance tests before enabling the workflow:

- One PO line, same supplier, two receipt events with different supplier LOTs => two different MaterialLotIds and separate HU/box identities.
- One PO line, repeated receipt of the same supplier LOT => same MaterialLotId only when Site + PartNo + Supplier + normalized SupplierLotNo match.
- Same supplier LOT text for another supplier, PartNo or Site => must not collide.
- Two concurrent receipts for the same supplier LOT => one canonical MaterialLot identity, no duplicate stock posting.
- Partial receipt and final receipt => correct remaining PO quantity, independent receipt lineage, correct box contents and label subject.
- Retry with the same idempotency key => no duplicate receipt, HU, label or InventoryTransaction.
- Legacy rows backfilled from internal LOT => explicitly unverified and unchanged.
- Deliberately mismatched supplier/PartNo/Site or over-receipt => rejected before any side effect.

## 3. Lệnh sản xuất workbench

Open from the existing production order list/execution flow. An order may have multiple shifts, output events and warehouse handovers.

### Tabs

1. **Thông tin lệnh**
   - Order number, Site, PartNo, description, planned quantity, due/start/end dates, line, work center, shift, status.
   - ProductionLotCode and configured internal LotNo layout; show the parsed LOT segments without fixed character offsets.
   - Packing rule and applicable routing.

2. **Nguyên vật liệu / BOM**
   - BOM components, required quantity, issued quantity, remaining quantity, UOM and shortage.
   - Show component PartNo and consumed component LOT/box references.
   - BOM is a requirement view; it is not itself an inventory posting.

3. **Cấp phát linh kiện**
   - Request/allocate components to this order.
   - Scan component box QR and validate Site, PartNo, LOT, stock state, available quantity and eligibility.
   - FIFO allocation chooses eligible LOTs and positions in the configured scope.
   - Partial issue creates the required child box/quantity when the physical handling workflow requires it; never change the source identity in place.
   - Record the actual component boxes/LOTs issued to the order.

4. **Tiến độ công đoạn**
   - Routing steps, sequence, input/output quantities, line/work center, machine, shift, responsible user, start/end and state.
   - Show bottlenecks, holds, overdue steps and handoff readiness.

5. **Ghi nhận sản lượng**
   - Record OK and NG quantities by production event/shift/machine/line.
   - Require NG reason and relevant disposition.
   - Show cumulative output and reconciliation against planned quantity.
   - OK output alone does not create FG inventory and does not create a box.

6. **Xác nhận bàn giao thành phẩm**
   - Select eligible OK quantity and create a distinct handover event.
   - Record actual quantity, sender, receiver, timestamp, destination and discrepancy.
   - Multiple handovers are supported; each has its own identity and audit trail.
   - Only confirmed handover quantity is eligible for FG packing; warehouse receipt remains a separate confirmation.

7. **Chia thùng thành phẩm và in tem**
   - Select one confirmed handover event.
   - Apply packing rule and create boxes from the confirmed quantity only.
   - Each box has exactly one PartNo + one production LOT + quantity.
   - Preview totals; prevent over-packing the handover.
   - Reprint retains the same box identity/QR.

8. **Tách / Ghép thùng**
   - Split by quantity into new box identities.
   - Merge only same Site + PartNo + LOT, and only eligible boxes.
   - Reject cross-LOT or cross-PartNo merge; preserve parent/source relationships and lifecycle.

9. **Nhập kho thành phẩm**
   - Show boxes awaiting FG receipt.
   - Confirm physical boxes and quantities, warehouse/area/location/slot, receiver and timestamp.
   - Post via canonical inventory posting path; prevent double receipt.
   - OK quantity or handover alone must not inflate FG InventoryBalance.

10. **Truy xuất và lịch sử**
    - Link order → BOM → issued component boxes/LOTs → operations → OK/NG events → handovers → FG boxes → FG stock-in.
    - Show actor, timestamp, source document, split/merge ancestry, scans and print history.

## 4. Phiếu giao hàng workbench

One delivery note can contain multiple customer items and multiple LOTs. A single box must never contain different LOTs.

### Tabs

1. **Thông tin phiếu**
   - Delivery note number, Site, customer, ship-to, customer order reference, requested date, creator/owner, status and shipment mode.

2. **Mã hàng cần giao**
   - Customer Sales Part, resolved internal PartNo, description/UOM, requested, allocated, shipped and remaining quantities.
   - Resolve by configured customer/Site mapping (Cross Reference → SalesPart → InventoryPart and approved PCTP variant rules).
   - Stop on missing or ambiguous mapping; do not fall back to a guessed or legacy part mapping.

3. **Chọn tồn kho và thùng**
   - Available stock by internal PartNo, LOT, warehouse/location and box.
   - Allocate eligible stock by FIFO in the configured scope; display the LOT and location chosen.
   - Scan QR to add/validate a box. Reject wrong Site, wrong PartNo, held, shipped, inactive or otherwise ineligible boxes.

4. **Tách / Ghép thùng**
   - Partial pick splits the required quantity into a new box identity while retaining source ancestry.
   - Combine picked quantities only for the same PartNo + same LOT and compatible stock/location rules.
   - Reject cross-LOT/cross-PartNo merge.
   - These are actions inside the delivery note, not separate top-level modules.

5. **Danh sách thùng giao**
   - Box code, PartNo, LOT, quantity, source location, selection status, split/merge ancestry and scan state.
   - Reconcile box total by PartNo and LOT against the requested quantity.

6. **Kiểm tra trước khi giao**
   - Validate requested vs allocated quantities, duplicate QR, mapping, Site, stock balance, box lifecycle, holds, label/QR identity and any required customer rules.
   - Critical validation errors block confirmation; warnings are explicit and auditable.

7. **Xác nhận xuất kho / giao hàng**
   - Confirm exact boxes and quantities, issuer, carrier/receiver, shipment time and full/partial delivery.
   - Post inventory issue and shipment state atomically through the canonical posting path.
   - Prevent double confirmation and over-shipment; preserve remaining quantity for partial shipment.

8. **Chứng từ và in ấn**
   - Print delivery note, box manifest and PartNo/LOT/quantity manifest.
   - Reprint an existing box label without changing its QR/identity.
   - A newly created box from split/merge gets its own new label.

9. **Truy xuất và lịch sử**
   - Source stock, production order/production LOT, component source LOT where available, box ancestry, scans, pick decisions, shipment confirmation, user and timestamps.

## 5. Shared business invariants

- A box contains exactly one Site + one PartNo + one LOT. Quantity must be positive and use the item's UOM.
- MaterialLot is identity only; InventoryBalance is the sole quantity source; InventoryTransaction is immutable.
- No dual-write to legacy stock tables and no legacy fallback for delivery part mapping.
- A label is a representation of an existing box identity, not a stock transaction.
- Reprint does not create a new box or QR. Split/merge creates new box identities and immutable lineage.
- Receipt, production OK, handover, packing, warehouse receipt and shipment are separate business events. Never infer one event from another.
- All posting operations are idempotent and protected against duplicate QR/document/event posting at the database boundary, not only in UI memory.
- Every write records Site, document/event reference, actor and timestamp. Failed validation must not partially post.
- Opening a screen must not execute DDL or mutate master/transaction data.
- Buttons are enabled by document state and authorization. Hidden menu items remain governed by existing RBAC and Site/Area data scope.
- SQL scripts must remain SQL Server 2016 compatible.

## 6. Document state and action gating

| Document/event | Allowed actions | Blocked conditions |
|---|---|---|
| PO imported/draft | review, map, plan receipts | create boxes, stock-in |
| PO line receipt pending | confirm receipt, record discrepancy | pack before accepted receipt |
| Receipt confirmed | pack, print, inspect | pack beyond accepted quantity |
| Production order released | issue components, record operations/output | FG stock-in from OK quantity alone |
| Production OK recorded | create handover | treat OK as FG stock |
| Handover confirmed | pack FG boxes | pack beyond handover quantity |
| FG box packed | print/reprint, receive to FG | double receipt |
| Delivery draft/picking | map, allocate FIFO, scan, split/merge, validate | ship with critical errors |
| Delivery confirmed | view/trace/print documents | edit picks or confirm twice |

## 7. Implementation sequence

1. Audit existing forms, document repositories, command handlers, RBAC function codes and database posting procedures. Reuse working entry points; do not duplicate business services.
2. Build the document workbench shell and tab navigation around the existing PO/order/delivery forms.
3. Bind each tab to existing read models and commands; add missing read-only views first.
4. Implement missing commands only where the existing backend is absent, with SQL Server 2016-safe migrations and database-level guards.
5. Add automated tests for state gating, single-LOT box invariant, split/merge lineage, duplicate posting, FIFO and customer mapping.
6. Verify menu visibility under role + Site/Area scope and confirm unrelated menu actions remain intact.

This specification defines the intended workflow. A tab must not be shown as operational until its real repository/service/handler and permission check are wired and tested.
