# MES Document Workbench - Existing Code Audit

Audit date: 2026-12-15
Branch: `fix/customer-label-scan-routing`
Related functional contract: `docs/mes-document-workbench-spec.md`

## Findings verified in source

### 1. Shared document framework is not yet the required workbench

- `PCTP/Framework/Documents/UI/DocumentListForm.cs` opens a row into `DocumentEditorForm`.
- `DocumentEditorForm` renders a read-only header and one read-only detail grid. It has a command strip, but commands are disabled unless an `IDocumentCommandInputProvider` is supplied.
- `DocumentDetailControl` is a read-only grid; it does not host business actions.
- Therefore the current framework can support document browsing, but it does not implement the required tabbed PO/order/delivery workbench or its operational command inputs. Do not represent a metadata-only detail view as the finished workflow.

### 2. PO linh kiện - critical workflow mismatch

Verified in:
- `PCTP/Modules/KhoLinhKien/ComponentPoWorkflowActions.cs`
- `PCTP/Modules/KhoLinhKien/ComponentPoStatus.cs`
- `SQL/FVN_PCTP/08_Security/043 MES ComponentPoWorkflowAndLotTransfer.sql`

Current behavior:
- Excel upload imports PO rows as DRAFT.
- VALIDATE checks lines, IFS PartNo and supplier identity.
- RELEASE calls `MES.usp_FVN_ComponentPO_Release`.
- The release procedure is documented and invoked as issuing LOT/QR labels before receipt; workflow transition returns `LotsIssued`.
- Component label print reads component LOT rows, while receipt is a later workflow event.

This conflicts with the agreed rule that PO upload/release is not a physical receipt and must not create physical box identities/labels. Do not merely rename the RELEASE button or hide the print button: the SQL release procedure and receipt model must be redesigned together. Keep the existing workflow blocked from being presented as the approved new receiving/box-creation flow until the migration path is reconciled.

Required backend redesign:
1. PO upload/validate/release records purchasing intent only.
2. Create a receipt event with actual PartNo + actual LOT + accepted quantity.
3. Create physical box/handling-unit identities from confirmed receipt quantities and the configured pack rule.
4. Print/reprint labels for those physical boxes; reprint retains the same QR.
5. Stock-in is a separate confirmed posting into canonical InventoryBalance / InventoryTransaction.
6. Keep existing PO data/history; migration must not fabricate receipt events or box identities for old unreceived LOT rows.

### 3. Production already has separate workflow building blocks

Verified paths:
- `PCTP/Modules/MesPlanning/UI/FormProductionPlanWorkflow.cs`
- `PCTP/Modules/MesPlanning/UI/FormProductionOutputDistribution.cs`
- `PCTP/Modules/MesPlanning/UI/FormProductionOutputWarehouseReceiving.cs`
- `PCTP/Modules/MesPlanning/UI/FormProductionWorkflowTimeline.cs`

Current implementation is spread across plan workflow, execution/output distribution, and FG warehouse receiving. It is not yet a single order-centric tabbed workbench. The new workbench should compose these services/screens/read models rather than duplicate production posting logic. Production OK, output distribution/handover, box creation, and FG warehouse receipt must remain distinct events.

### 4. Delivery already has a session-owned execution flow

Verified paths:
- `PCTP/Modules/GiaoHangKhach/HVN/Controls/DeliverySessionExecutionForm.cs`
- `PCTP/Modules/GiaoHangKhach/HVN/Controls/DeliverySessionPickerForm.cs`
- `PCTP/Modules/GiaoHangKhach/Services/DeliverySessionLoadCoordinator.cs`
- `PCTP/Modules/GiaoHangKhach/Services/DeliveryStockCommandHandler.cs`

The session execution screen already has scan pairing, line selection, FIFO/allocation read model, preflight, confirm/post and cancel-session actions. This is the strongest existing foundation for the delivery workbench. The new tabs should be added around the session identity and existing command boundary, not by reviving the legacy temporary snapshot route or duplicating FIFO/stock posting.

## Implementation decisions from the audit

1. Do not replace `Main_APP` or rebuild its menu from scratch. Existing Shell already has module groups and permission mapping.
2. Do not implement all tabs as empty placeholders. Each tab must have a named read model, service/repository, permission and tested action boundary.
3. Start with a shared tabbed workbench host that accepts module-specific tab pages, but keep PO, production and delivery command services module-owned.
4. Delivery can be composed first around the current `DeliverySessionContext` and session execution services.
5. Production can be composed next around existing production order/plan, output distribution and FG receiving services.
6. PO receipt/box issuance must be redesigned before wiring the old release/LOT print flow into a new tab. This is the first backend blocker.
7. Keep SQL Server 2016 compatibility and database-level idempotency/guards. No DDL on form open.

## Not claimed by this audit

This audit does not assert that every existing migration is applied to the live database, that any screen has been runtime-tested, or that the Phase 1 HU gate is active. Source presence is not proof of deployed schema or live behavior.
