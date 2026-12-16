# Manual BOM test runbook — A / B / B′ / C

**Scenario:** MES-MANUAL-BOM-A-001  
**Site:** VN2W  
**Execution boundary:** Manual Part/BOM authoring + production-plan FIRM + separate MANUAL demand ledger. This does not receive stock or create production orders.

## 1. Create internal Parts

Use **Sản xuất MES → Quản lý Part / BOM nội bộ (MANUAL)**. Do not create these test identities in IFS.

| Part | PartKind | SupplyMode | TrackingMode | UOM |
|---|---|---|---|---|
| A | FG | MAKE | TRACKED | PCS |
| B | SFG | MAKE | TRACKED | PCS |
| B′ | RAW | BUY | TRACKED | PCS |
| C | RAW | BUY | TRACKED | PCS |

Use a dedicated test database. If the target database contains real A/B/C codes, use a test-only prefix instead.

## 2. Create and approve BOMs

Create and approve **B first**, then A. The approval procedure validates the entire effective MAKE BOM graph, so a parent cannot be approved while a nested MAKE subassembly has no effective approved BOM.

| Parent | Revision | Alternative | Component | Qty per | UOM |
|---|---|---|---|---:|---|
| B | 001 | * | B′ | 1 | PCS |
| A | 001 | * | B | 1 | PCS |
| A | 001 | * | C | 1 | PCS |

Set EffectiveFrom on or before the test plan date. Leave EffectiveTo empty unless the test specifically needs an end date. Save each revision as DRAFT and approve it. The BOM editor enforces same-Site Parts, MAKE parent, active component and matching base UOM.

## 3. Upload two MANUAL production-plan rows

Download the current production-plan Excel template. Add these rows to sheet PLAN and set ProductPartSource to MANUAL:

| PlanNo | PlanDate | ShiftCode | ProductPartNo | PlannedQty | UomCode | ProductPartSource | PlanLineNo |
|---|---|---|---|---:|---|---|---:|
| KH-MAN-A-001 | 2026-12-17 | <VN2W_SHIFT> | A | 100 | PCS | MANUAL | 1 |
| KH-MAN-B-001 | 2026-12-17 | <VN2W_SHIFT> | B | 100 | PCS | MANUAL | 1 |

Select Site VN2W and a production line in the upload screen. The existing line picker still uses the IFS Site/Production Line sync plus PCTP LOT-line mapping; the internal Part IDs themselves do not need IFS Inventory Part records. Replace the shift placeholder with a real active VN2W shift. Use a test plan date on or after the BOM effective dates.

Upload, validate and FIRM both plans through the existing production-plan workflow. The Excel column ProductPartSource is optional; if it is blank or absent, the row remains IFS by default.

## 4. Expected MANUAL demand

The generator follows MES tracking semantics: a TRACKED MAKE subassembly is a separate WIP demand and is not exploded inside its parent's plan. Only VIRTUAL Parts are recursively exploded.

| Plan | Expected demand line | Required Qty | Reason |
|---|---|---:|---|
| KH-MAN-A-001 (100 A) | B (MAKE / TRACKED) | 100 PCS | B is a separately planned WIP subassembly |
| KH-MAN-A-001 (100 A) | C (BUY) | 100 PCS | Direct purchased component |
| KH-MAN-B-001 (100 B) | B′ (BUY) | 100 PCS | Component of B's own plan |

Open the **4. Nhu cầu kế hoạch MANUAL** tab in the Manual BOM form and filter by Site/PlanNo. The common demand anchor remains OPEN. This is expected; the Manual inventory/issue adapter is not yet part of this phase.

## 5. What this test does not do

- It does not create Manual PO receipts, stock balances, LOT/HU labels or QR labels.
- It does not issue components to WIP, record consumption or build genealogy.
- It does not create a ProductionOrder for MANUAL plan lines. The legacy IFS order procedure explicitly rejects them until internal inventory and execution are implemented.
- It does not write or synchronize any Manual Part/BOM into IFS.

The existing IFS plan, IFS BOM explosion, component demand and shipping paths remain on their existing contracts.
