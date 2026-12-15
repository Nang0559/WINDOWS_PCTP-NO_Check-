# Component PO (8 tabs) – go-live review notes

Reviewed at commit d70090f4 by code/migration reading only (no WinForms build, no SQL Server run).

## HU lifecycle (component HU, not FG HU)
AWAITING_RECEIPT (PO release) → IN_STOCK (receipt) → RESERVED/issued to WIP → CONSUMED.
Side branches: RETIRED (split/merge source), VOID (PO cancelled/closed before receipt), HOLD (defect).
FG HU is a separate carton created in production and ends at SHIPPED (delivery scan). Link = genealogy.

## Open item A – partial issue (Phase 1)
Trigger `MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle` (migration 300) rejects partial issue (60060) and
partial consumption (60061). Migrations 310/313 do not redefine this trigger. UI now tells the warehouse to split first.

## Open item B – CORQ issue to FG warehouse does not touch HU (decision needed)
`MES.usp_FVN_CustomerOrderPartRequest_Issue` (264/266/268) moves stock by MaterialLotId and has no HU reference.
Run `SQL/FVN_PCTP/05_MES/Diagnostics/CorqComponentHuLifecycleDrift_READONLY.sql` on a copy of production data.
- 0 rows in result sets 2 and 3: no drift today; document the limitation and monitor.
- Rows present: business must choose (1) require HU scan on CORQ issue and transition HU, or
  (2) add a new lifecycle state/event for "moved to FG warehouse". No transition was added in this patch because it
  changes production stored procedures and cannot be validated without SQL Server.
