# Manual Part & BOM — phase 1 (migration 336)

## Purpose

Add a PCTP-owned Part master and manual multi-level BOM that do not require an IFS item or BOM record. This is additive: IFS synchronization and the existing IFS BOM viewer/demand path are unchanged.

## Database objects

- `MES.FVN_ManualPart`: Site-scoped internal item master. Part kinds: FG/SFG/RAW/OTHER; supply: MAKE/BUY; tracking: TRACKED/NO_TRACK.
- `MES.FVN_ManualBomRevision`: versioned MANUAL BOM with DRAFT/APPROVED/RETIRED status and effective dates.
- `MES.FVN_ManualBomComponent`: typed component lines with quantity, UOM, operation and scrap factor (scrap is treated as a fractional allowance in preview quantity). The BOM line UOM must match the component Part's base UOM because this phase does not define conversion ratios.
- `MES.usp_FVN_ManualPart_Save`: controlled create/update of an internal part.
- `MES.usp_FVN_ManualBom_SaveDraft`: atomically saves/replaces lines only while the revision is DRAFT.
- `MES.usp_FVN_ManualBom_Approve`: approves only non-empty revisions and prevents overlapping effective dates for the same parent/alternative.
- `MES.usp_FVN_ManualBom_ExplodePreview`: read-only multi-level preview. MAKE parts are expanded through one effective approved Alternative `*` BOM; BUY parts remain leaf rows. A MAKE subassembly without an effective approved BOM is rejected. The preview rejects ambiguous revisions, cycles and excessive depth.

## Example internal dataset

Site `VN2W`:

| PartNo | Description | PartKind | SupplyMode | TrackingMode | UOM |
|---|---|---|---|---|---|
| A | Test finished good A | FG | MAKE | TRACKED | PCS |
| B | Test subassembly B | SFG | MAKE | TRACKED | PCS |
| B-PRIME | Test purchased component B′ | RAW | BUY | TRACKED | PCS |
| C | Test purchased component C | RAW | BUY | TRACKED | PCS |

Approved BOMs:
- A / Rev `T01` / Alt `*`: B = 1 PCS; C = 1 PCS.
- B / Rev `T01` / Alt `*`: B-PRIME = 1 PCS.

For previewing 100 A, the explosion shows B=100 (MAKE) and C=100 (BUY) at level 1, then expands B to B-PRIME=100 (BUY) at level 2. For a separate 100 B plan, it returns B-PRIME=100 (BUY). This is a structure preview, not the current demand generator's MAKE-stop behavior.

## Save payload example

`usp_FVN_ManualBom_SaveDraft` accepts `@LinesJson`:

```json
[
  {"lineNo":1,"componentPartNo":"B","qtyPer":1,"uomCode":"PCS"},
  {"lineNo":2,"componentPartNo":"C","qtyPer":1,"uomCode":"PCS"}
]
```

B's BOM:
```json
[
  {"lineNo":1,"componentPartNo":"B-PRIME","qtyPer":1,"uomCode":"PCS"}
]
```

## WinForms screen

The DevExpress screen is `PCTP/Modules/MesBom/FormManualBomManagement.cs`, registered in the production module as **Sản xuất MES → Quản lý Part / BOM nội bộ (MANUAL)**. It provides Part entry, BOM Draft/revision editing, approval and read-only explosion preview. The existing IFS Product Structure screen remains separate and read-only.

## RBAC

Apply `SQL/FVN_PCTP/08_Security/090_MES_ManualBomPermission.sql` after the base security schema is deployed. It registers `MES.MANUAL_BOM` and grants the function plus active-Site scopes to `SYSTEM_ADMIN` only. Operational roles/users must be assigned VIEW, CREATE, EDIT, APPROVE and matching SITE scopes explicitly in the permission matrix.

## Apply

1. Back up / restore a dedicated test copy of `FVN_PCTP`.
2. Run migration 336 only after migration 335 is recorded.
3. Run migration 337 after 336 to enable MANUAL production-plan import and FIRM demand generation.
4. Create internal Parts with `MES.usp_FVN_ManualPart_Save`.
5. Save each BOM revision as DRAFT with `MES.usp_FVN_ManualBom_SaveDraft`.
6. Review the lines and effective dates, then approve with `MES.usp_FVN_ManualBom_Approve`.
7. Preview using `MES.usp_FVN_ManualBom_ExplodePreview` (choose the root Alternative; nested MAKE parts currently resolve through Alternative `*`). A MAKE subassembly without an effective approved `*` BOM is rejected so the preview cannot silently understate material demand.

Do not upload the example values into production. They are internal PCTP test identities.

## Remaining boundary after Phase 2

The MANUAL Part/BOM path now supports production-plan import and FIRM demand generation. It is not yet a complete IFS-independent execution path:

- Production line selection still uses the existing IFS Site/Production Line synchronization and PCTP LOT-line mapping.
- Manual component demand is stored in its own immutable ledger. It is not netted against stock and cannot yet be issued to WIP.
- Manual purchase orders, supplier receipt, internal LOT/HU labels, inventory balance, consumption, output LOTs and genealogy are not yet integrated.
- Production-order creation for MANUAL plan lines is explicitly blocked until those inventory and execution contracts are implemented. The existing ProductionOrder and ComponentDemandLine IFS dependencies remain intact.

This boundary is intentional: do not bypass IFS foreign keys by writing placeholder rows or mirroring MANUAL identities into IFS. The next phase must add PCTP-owned inventory and LOT identity, then connect receipt, issue, consumption and genealogy before enabling production-order creation.


## Phase 2 — Production-plan integration (migration 337)

- Excel plan upload supports optional `ProductPartSource`. Blank/omitted remains `IFS`; `MANUAL` explicitly selects a PCTP-owned Part.
- Manual plan rows still require a configured Site, shift and production line. The production-line list/mapping still comes from the existing IFS Site/Production Line sync plus the PCTP LOT-line map; only IFS rows are checked against IFS Production Line by Part. Manual Part itself is validated against the internal Part master and matching UOM.
- FIRM uses the existing plan workflow. MANUAL rows generate a separate immutable demand ledger in `MES.FVN_ManualComponentDemandHeader/Line` plus an expansion trace in `MES.FVN_ManualComponentDemandExpansion`, preserving the exact BOM revision and virtual-parent path used for each node. The generator follows MES tracking semantics: TRACKED MAKE remains a WIP demand leaf; only VIRTUAL Parts recursively explode.
- The old plan-line FK to IFS Part is replaced by a source-aware SQL guard: IFS rows still require both IFS Inventory Part and the MES IFS mirror; MANUAL rows require an active MAKE Manual Part with matching UOM. The common `MES.FVN_ComponentDemandHeader` is created as an OPEN workflow anchor. The legacy ProductionOrder path remains explicitly blocked for MANUAL plan rows (`usp_FVN_ProductionOrder_CreateFromPlan` guard and order trigger); stock balance, HU/LOT receipt, WIP issue, consumption and genealogy are not yet integrated. The IFS ComponentDemandLine FK to IFS InventoryPart is untouched.
- The Manual BOM form has a demand tab to inspect generated lines. Its preview remains read-only and does not create demand.
- Apply migration 337 after 336. No IFS master, BOM or snapshot is written.

For the A/B/B′/C example, use [the Manual BOM runbook](MES_MANUAL_BOM_A_TEST_RUNBOOK.md): approve B before A, then plan A=100 and B=100. This yields B=100, C=100 and B′=100 without double-exploding tracked WIP B.

Test example: add `ProductPartSource=MANUAL` to the PLAN sheet for a product already registered as an active MAKE Part with an effective approved Alternative `*` BOM. Upload, validate and FIRM the plan; the Manual demand tab shows all BOM levels. A standard row with the source column blank follows the unchanged IFS route.
