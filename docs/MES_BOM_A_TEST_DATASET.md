# MES test dataset — A / B / B′ / C (VN2W)

**Status:** prepared test fixture; not yet imported into IFS or PCTP.  
**Target branch:** `work/fg-receiving-warehouse-scope`  
**Scenario:** `MES-BOM-A-001`

For the PCTP-owned Manual Part/BOM route (no IFS Inventory Part records for A/B/B′/C), use [MES-MANUAL-BOM-A-001 runbook](MES_MANUAL_BOM_A_TEST_RUNBOOK.md). This older workbook below remains the IFS-import preparation route.

## 1. Test structure

```text
                 A (finished good)
                 /               \
          B (make / WIP)        C (buy)
                |
             B′ (buy)
```

| Parent | Component | Qty per parent | Intended supply |
|---|---|---:|---|
| A | B | 1 PCS | MAKE / tracked WIP |
| A | C | 1 PCS | PURCHASE |
| B | B′ | 1 PCS | PURCHASE |

For a plan of 100 A and 100 B, the expected gross component demand is:
- B: 100 PCS (for A)
- C: 100 PCS (for A)
- B′: 100 PCS (for B)

This is a test expectation, not an instruction to create or alter live IFS records.

## 2. Customer and sales-part context

- Site: `VN2W`
- HVN customer number: `100001` (existing configured customer identity; verify current IFS sync/map before use).
- TN / Thiên Nhẫn: customer number is **not supplied**; do not invent one.
- A′ (sales part), A″ (customer part), and the actual IFS inventory part numbers for A/B/B′/C are **not supplied**. The values in the workbook are explicit placeholders, not valid master data.
- Sales-part/customer-part relationships must come from the IFS Sales Part and Cross Reference sync and the approved mapping workflow. Do not insert directly into IFS mirror tables.

## 3. Workbook

`MES-BOM-A-001-Import-Preparation.xlsx` contains:
- `PLAN`: the production-plan upload contract (two example plan rows).
- `PO`: the component-PO upload contract (B′ and C purchase lines).

The workbook deliberately marks unresolved master-data values with `<...>`. Replace every placeholder with the exact code returned by IFS for Site VN2W before uploading. Do not upload it unchanged.

### PLAN upload

The reader requires `PlanNo, PlanDate, ShiftCode, ProductPartNo, PlannedQty, UomCode`. Site and production line are selected in the upload UI, not read from the workbook. Each product must be valid for the selected production line in IFS.

Prepared rows:
- `KH-TEST-A-001`: 100 PCS of A on 2026-12-17.
- `KH-TEST-B-001`: 100 PCS of B on 2026-12-17.

Replace `<IFS_SHIFT_CODE>`, `<IFS_PART_NO_A>`, and `<IFS_PART_NO_B>` with verified IFS values. Select Site VN2W and a production line that is valid for both products (or split into separate uploads if no common line exists). Preview, upload, then use the plan workflow to validate and firm the plans.

### PO upload

The reader requires `SiteCode, PurchaseOrderNo, SupplierCode, OrderDate, LineNo, PartNo, OrderQty`. PartNo must already exist in IFS master data for the site. The PO upload creates a Draft PO; it does not receive stock by itself.

Prepared lines:
- 100 PCS of B′
- 100 PCS of C

Replace `<IFS_SUPPLIER_CODE>`, `<IFS_PART_NO_B_PRIME>`, and `<IFS_PART_NO_C>`. SupplierCode must be a real supplier code available to the authorized VN2W user. No supplier code was provided, so none has been fabricated.

## 4. Required preparation and execution order

1. Confirm Site VN2W, the real IFS part numbers for A/B/B′/C, their inventory-part status and UOM.
2. Confirm the BOM in IFS: A → B (1), A → C (1), B → B′ (1), with effective dates and the correct engineering change level / BOM type / alternative. The PCTP BOM mirror is read-only and is populated by IFS synchronization.
3. Confirm B is configured as a make / tracked WIP part, and B′/C are purchasable components. Do not infer MAKE/BUY from a description alone.
4. Confirm the real shift code and production line. Check the IFS Production Line by Part relationship for A and B.
5. Confirm HVN customer mapping for 100001 and obtain the TN customer number. Confirm A′/A″ cross-reference records in IFS.
6. Replace placeholders in the workbook. Upload PO first, preview, create Draft, then follow the PO check/release workflow.
7. Upload the production plans, preview, then validate and firm them. Generate production orders through the MES planning workflow only after BOM/routing/material readiness checks pass.
8. Generate component LOT/HU/QR labels through the PO release/label workflow and record receipt through the receiving workflow. Do not seed label/LOT tables by importing a spreadsheet.
9. Execute production, record actual component issue/LOT scans, complete output and print FG carton/pallet labels. Verify forward and backward genealogy.

## 5. Import boundaries

- IFS Master Data, BOM, Supplier, Customer, Sales Part, Cross Reference, Site, Shift and Production Line are not arbitrary CSV imports. They must be maintained in IFS and synchronized through the authorized IFS sync workflow.
- IFS sync is a source-read / PCTP-stage-and-apply process. It does not write to IFS.
- The two prepared upload sheets are Excel contracts, not CSV. The production-plan and component-PO readers use `.xlsx`.
- Label/LOT records are generated by business workflows; never fabricate them by spreadsheet import.
- Do not write directly to `IFS.FVN_*`, `MES.FVN_*`, or production transaction tables to make this scenario pass.

## 6. Blocking inputs before a fully executable upload

- Actual IFS inventory PartNo for A, B, B′, C at VN2W.
- Actual IFS ShiftCode and ProductionLineCode (plus proof A and B are allowed on the selected line).
- Actual SupplierCode for the B′/C PO.
- TN CustomerNo.
- Confirmed A′ Sales Part / A″ Customer Part mapping.
- Confirmation that the target environment is a dedicated test database and that the selected IFS data are approved test records.

Until these values are confirmed, this fixture is a safe preparation workbook and runbook, not an import-ready production dataset.
