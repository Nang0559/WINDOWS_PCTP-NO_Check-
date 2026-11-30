# Delivery part-code standard (IFS / FCC / customer label)

Status: normative application and data contract for delivery validation, stock allocation, delivery persistence and LOT genealogy.
Applies to Site-scoped delivery flows after migrations 097–106.

## 1. The three identifiers are different

| Identifier | IFS source | Meaning | Use in PCTP |
|---|---|---|---|
| Customer Part No. | `SALES_PART_CROSS_REFERENCE.CUSTOMER_PART_NO` | Customer's part code printed on the customer label / customer order | Order line, delivery document and customer label. In legacy delivery row this is `MAHANG`; canonical persisted field is `CustomerPartNo`. |
| Catalog No. | `SALES_PART.CATALOG_NO` | IFS Sales Part identifier; defines the commercial part / sales-unit context | Persist as `CatalogNo` when the selected customer cross-reference identifies one Sales Part. It is **not** the factory inventory code and is not the code read from the FCC item label. |
| Factory Part No. | `SALES_PART.PART_NO` → `INVENTORY_PART.PART_NO` | Factory's inventory part code | Code printed/read from the FCC factory item label. Persist as `PartNo`; key stock, LOT, FIFO, Slot, movement and material-lot genealogy by `(SiteCode, PartNo)`. |

The resolver is Site- and CustomerNo-scoped. It must never search Cross References belonging to another customer. If CustomerNo is missing, stop and report a configuration error.
A direct Inventory Part code without a unique IFS Sales Part/CatalogNo is diagnostic only; it is not a usable delivery mapping. Add the customer Cross Reference and Sales Part in IFS before scanning or posting.

IFS mirror tables: `IFS.FVN_SalesPartCrossReference`, `IFS.FVN_SalesPart`, `IFS.FVN_InventoryPart`. Use the active Site and CustomerNo; never resolve across sites or customers. IFS remains the authoritative source for CustomerPartNo → CatalogNo → default Inventory Part. Additional approved factory variants are maintained only in `MES.FVN_SalesPartInventoryVariant` (SiteCode, CatalogNo, InventoryPartNo, IsActive); IFS synchronization does not write this MES-owned table.

## 2. Label scanning contract

- The customer label contributes `CustomerPartNo` (the customer code).
- The FCC factory label contributes `FactoryPartNo` (the factory Inventory Part code).
- Do not treat the FCC code as `CatalogNo`. CatalogNo is a separate IFS Sales Part key.
- The scan check is a membership test: the scanned FCC factory code must be in the allowed factory-part set produced by active IFS Cross Reference → Sales Part → default Inventory Part, plus active MES variants for the resolved CatalogNo.
- Comparison normalization is for matching only: trim, remove hyphens and spaces, then compare case-insensitively. Keep the original code for display and persistence; do not rewrite the printed/received label value to the normalized string.
- Never select a candidate with `TOP 1`, by minimum code, or by whichever candidate happens to appear first. If several allowed factory parts exist, the FCC factory label is the selection step.

## 3. Variant and shortage rules

One customer code may map to several factory Inventory Parts (different Sales Parts / product variants).

- One delivery line is fulfilled by one actual factory PartNo; variants are never mixed on one LOT/stock movement.
- During order loading and shortage preview, available stock may be summed across the full allowed candidate set to show aggregate supply availability. This is a planning indicator only; it does not assign or confirm the actual factory variant.
- The FCC factory code selects the actual variant before posting. The scan must both belong to the allowed candidate set and match the factory PartNo of the scanned LOT in `dbo.vFVN_STOCKTP`. After selection, validate availability and deduct stock only for that exact PartNo. If that variant is short, stop/report the exact shortage; do not silently switch to another variant.
- FIFO is evaluated within the selected factory PartNo and Site.
- A candidate with conversion `REQUIRED` or `UNKNOWN` is not usable for stock deduction until the conversion is confirmed. Validation returns `MATCH_CONVERSION` and fails closed.

## 3A. Shortage preview and mapping diagnostics

Order shortage previews count only candidates with a unique IFS Sales Part / CatalogNo and `QtyConversion = NONE`. Candidates that require or have unknown conversion are excluded from stock allocation, but their Inventory Part and conversion status are shown in the `NGUYENNHAN` warning column (including the YMVN shortage list). A missing / ambiguous Cross Reference is also shown as a reason, not silently presented as stock shortage alone.

Preview supply is simulated from lot-level StockTP balances using the canonical LOT search key in oldest-first order, with a shared pool so the same factory LOT is not counted twice across customer codes. This remains a planning estimate: the actual FCC label selects one factory PartNo, and actual delivery validation/FIFO checks that exact PartNo and LOT before posting. The preview never chooses or commits the factory variant.

## 4. Saved delivery row and LOT keys

For `dbo.FVN_LUUPHIEUGIAOHANG`:

| Field | Contract |
|---|---|
| `SiteCode` | Active PCTP Site |
| `MAHANG` / `CustomerPartNo` | Customer part code from the order/customer label |
| `CustomerCode` | IFS `CUSTOMER_NO` |
| `CatalogNo` | IFS Sales Part `CATALOG_NO`, only when uniquely resolved |
| `PartNo` | Factory Inventory Part `PART_NO`, not CustomerPartNo and not CatalogNo |
| `PartSource` | `CROSS_REF` or `DIRECT_INVENTORY` (the latter only if no active cross-reference exists and the customer code itself is an IFS Inventory Part) |

Migration 100 adds and backfills `CustomerPartNo`, `CatalogNo`, `PartSource` and updates the saved factory `PartNo` through IFS. Migration 104 enforces the same IFS-only label validation at scan time and archives the old ComparePart table. Migration 105 initially resolves these keys. Migration 106 supersedes its resolver/trigger: the actual `PartNo` is derived from the selected StockTP LOT(s), and each delivery row must contain exactly one factory PartNo. The FCC code is checked against both the allowed IFS/MES candidate set and the LOT's actual StockTP `PART`. The saved PartNo is retained only when it belongs to the current allowed set, and CatalogNo is stored only when the selected factory part maps unambiguously. A matching `MES.FVN_MaterialLot` is linked when available; legacy stock can still resolve PartNo without inventing a MES lot.

Delivery LOT detail `dbo.FVN_LUUPHIEUGIAOHANG_Lot.PartNo` and `MES.FVN_MaterialLot.PartNo` are factory part keys. A material-lot link is valid only for the same `SiteCode + PartNo`.

## 5. Allowed resolution statuses

| Status | Meaning | Scan / posting |
|---|---|---|
| `MATCH` | FCC factory code is a usable IFS candidate with no required/unknown unit conversion | Accept this part-code check |
| `MISMATCH` | Customer part is known, but FCC factory code is not one of its candidates | Reject |
| `MATCH_CONVERSION` | FCC code is a candidate, but unit conversion is REQUIRED / UNKNOWN | Reject until conversion is mastered |
| `NOT_FOUND` | No usable IFS Sales Part/Cross Reference path and no allowed direct Inventory Part fallback | Reject |
| `ERROR` | SQL, function, Site or IFS mirror query failed | Reject; surface error/log, never fallback |

Only `MATCH` is success. No `tbl_QR_ComparePart` lookup and no direct string equality fallback is allowed in application code.

### Legacy ComparePart mode decision

`PCTP.DeliveryPartCompare` is **not a configuration flag** and is not part of the runtime contract. The delivery resolver is IFS-only (IFS Cross Reference → Sales Part → Inventory Part, plus approved MES variants). Migration 104 retires the legacy ComparePart table by archiving it; there is no LEGACY/IFS dual-run switch and no automatic rollback path. If a controlled comparison is needed, perform it as a separate read-only reconciliation/report against archived data; do not re-enable legacy matching for scan validation or stock posting.

## 6. Migration / deployment order

1. IFS sync includes Sales Part and Sales Part Cross Reference (097).
2. Apply 098–103 in their required order where not already applied; 100 requires 095 + 097, 101 requires 097 + 100, 102 requires 101, 103 requires 102.
3. Apply 104 after 103. It drops the legacy reconcile view, renames `dbo.tbl_QR_ComparePart` to `dbo.FVN_Archive_QR_ComparePart` (preserves rows), and replaces `MES.fn_FVN_DeliveryPartCheck`.
4. Apply 105 after 100 and 104. It automatically resolves saved header keys after insert/update; ambiguous results clear stale `CatalogNo` / `PartNo`.
6. Deploy the application commit that uses IFS only.
7. Run `MES.vw_FVN_DeliveryPartKeyCheck` and `MES.vw_FVN_StockPartCoverage`; resolve ambiguous, missing or conversion-required rows in IFS before live delivery.
8. Apply 107 after 106 to enable the delivery genealogy timeline by `DeliveryRowId`. It follows the factory `PartNo` saved from actual StockTP LOT details and traverses `MES.FVN_FinishedLotGenealogy`; it does not derive a factory variant from planned BOM.

## 7. Diagnostics

Saved delivery key audit:

```sql
SELECT SiteCode, KeyStatus, COUNT(*) AS Rows
FROM MES.vw_FVN_DeliveryPartKeyCheck
GROUP BY SiteCode, KeyStatus
ORDER BY SiteCode, KeyStatus;
```

Customer code variant and stock audit:

```sql
SELECT SiteCode, CustomerNo, CustomerPartNo, StockPartNo, CatalogNo, QtyConversion, OnHand
FROM MES.vw_FVN_StockPartVariants
ORDER BY SiteCode, CustomerNo, CustomerPartNo, StockPartNo;
```

Before posting, verify that the scanned FCC code equals the selected `PartNo` after the documented normalization and that conversion status is `NONE`.


MES variant mapping audit:

```sql
SELECT SiteCode, CatalogNo, FactoryPartNo, MappingSource, IsAvailable, IsActive, Reason
FROM MES.vw_FVN_SalesPartInventoryVariantAdmin
ORDER BY SiteCode, CatalogNo, MappingSource, FactoryPartNo;
```

Manage only additional variants in `MES.FVN_SalesPartInventoryVariant`. Do not insert the IFS default as a variant; the resolver already includes it. Variant rows must reference an existing IFS Sales Part and Inventory Part at the same Site. Mark a row inactive rather than deleting its audit history.


Variant maintenance UI: **Thiết lập master (IFS & Map) → ⑦ Quản lý biến thể Inventory Part theo Sales Part**. It is Site-scoped and uses `MES.IFS_MAP_CENTER` VIEW / EDIT. The IFS default is read-only; add only additional factory parts through `MES.usp_FVN_SalesPartInventoryVariant_Save`, and deactivate rather than delete old mappings.
