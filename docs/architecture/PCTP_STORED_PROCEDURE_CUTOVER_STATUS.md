# PCTP stored-procedure system completion plan

Branch: `feature/mes-product-genealogy-timeline`

Status: active cutover tracking. Migrations 108–111 are committed; 110's QR claim now consistently uses PartNo. Migration 111 retires the legacy vNhapTP implementation. SQL Server runtime validation and the remaining delivery-command rewrites are still outstanding.

## Stock authority (mandatory)

- `MES.FVN_InventoryTransaction` is the immutable movement ledger.
- `MES.FVN_InventoryBalance` is the current balance derived/maintained by the MES posting procedure.
- All stock-changing application paths call `dbo.usp_FVN_PCTP_PostStockMovement` (migration 025), which delegates to `MES.usp_PostInventoryMovement`.
- `dbo.FVN_STOCKTP` / `dbo.vFVN_STOCKTP` and `dbo.FVN_SlotLot` are compatibility/reporting projections. They must never be the stock authority and must not be directly quantity-updated by a new procedure.
- Every posting must validate `SiteCode + PartNo + MaterialLotId`, use a stable idempotency key, record actor/reference, respect available balance/reservations, and return `InventoryTransactionId`.
- Delivery trace keys must persist actual factory `PartNo` and `MaterialLotId`; customer `MAHANG` / `CustomerPartNo` is not a stock key.

## Known procedure cutover inventory

| Legacy procedure / area | Required FVN/MES target | State / blocker |
|---|---|---|
| `Usp_Qrcode_Update_Stock2405` / wrappers `Usp_Qrcode_Update_Stock_SP` | `dbo.usp_FVN_Delivery_ConfirmStock` | **Still pending, critical redesign.** Migration 110 now provides the site-scoped BusinessKey/QR claim procedures used by the new command handler. The legacy confirmation caller is not switched yet; needs exact source pick/SlotLot and delivery row contracts, then one transaction must post MES movements and close pending rows. |
| `Usp_Qrcode_gheplot*` | `dbo.usp_FVN_Delivery_MergeLot` | **Critical redesign.** Legacy candidate has repeated STOCKTP writes. Allocation must reserve/claim exact physical lots and use site/PartNo + MES balances; gear-code mapping must come from approved IFS/local cross-reference. |
| `Usp_Qrcode_Take_Lot*` | `dbo.usp_FVN_Delivery_TakeLot` | Still pending. Use site-scoped QR claim/command ledger (migration 110), exact MES LOT resolution and FIFO; do not claim that migration 110 itself performs LOT allocation. |
| `Usp_Qrcode_LOAD_PHIEU_DOCQR*` | `dbo.usp_FVN_Delivery_LoadOrderDocQr` | **Pending**. FVN IFS order snapshots and QR tables exist, but the legacy C# staging contract still uses configurable TMP/source/QR tables; must replace that contract with explicit SiteCode and FVN tables together. |
| `Usp_Qrcode_LOAD_HANGTHIEU*` | `dbo.usp_FVN_Delivery_LoadShortage` | **Pending**. The current shortage preview service already resolves SalesPart/InventoryPart candidates and MES FIFO balances; legacy SQL load procedure still needs removal from remaining callers. |
| `sp_GetCurrentStockStatus` | `dbo.usp_FVN_Report_CurrentStock` | **Promoted in migration 093**; C# current-stock repository calls the site-scoped procedure. Audit other remaining callers. |
| `sp_GetStockHistory` | `dbo.usp_FVN_Report_StockHistory` | **Promoted in migration 108**; site-scoped, with QR/document/slot fields. Repository direct query and fallback are site-scoped. |
| `Usp_gheplotPrint*` / split-lot reports | `dbo.usp_FVN_Report_MergeLotLabel`, `dbo.usp_FVN_Report_SplitLotLabel` | **Pending**. Need verify report datasets/parameters for FCC/HVN and replace old report procedure strings. |
| `Usp_QrReaderLock*` / machine | `dbo.usp_FVN_QrReaderLock_*` | Promoted in migration 109, MP/SP; C# service calls FVN names. |
| `Usp_Qrcode_LUU_PHIEU`, `trgupdatetblDoctem` | retire / replace with explicit application commands | Unsafe legacy path; do not install in FVN_PCTP. |

## Completed in this pass\n\n- Migration 108: `dbo.usp_FVN_Report_StockHistory` and site-scoped repository fallback.\n- Migration 109: QR Reader Lock/Machine procedure set, MP/SP, ordered migration.\n- Migration 110: site-scoped delivery command ledger and idempotency/QR claim procedures; claim stores factory `PartNo` (not `PartCode`) and repository calls these SPs.\n- Migration 111: `dbo.vNhapTP` is a compatibility view over `dbo.vFVN_NhapTP`; retired the old B30/vB20/Stocktp view candidate.\n- Source contract tests added for migrations 108–111 and site-scoped repositories.\n\n## Required execution sequence

1. Replace legacy delivery load/shortage procedure calls with explicit SiteCode/FVN procedures; migrate FCC/HVN report datasets for merge/split labels.
2. Rewrite load-order / shortage read procedures and replace C# procedure-name strings in the same commit.
3. Rewrite take-lot and merge-lot as explicit command procedures with locking/idempotency.
4. Rewrite delivery confirmation last, because it is the final stock-posting boundary and must reconcile QR rows, delivery row/detail, exact source location, MES transaction and projection.
5. Search every C# SQL command string and deployed SQL module for legacy procedure names; every remaining call must be either explicitly retired or covered by a compatibility adapter that does not mutate legacy stock.
6. Validate on a disposable SQL Server 2016 database: clean install, re-run, rollback, two-site isolation, duplicate QR/idempotency, concurrent allocation, partial LOT resolution, and ledger/projection reconciliation.

## No unsafe shortcut

Do not create a generic `sp_updatestock` replacement that subtracts a number from a stock table. The delivery confirmation procedure cannot safely post until the source location/slot and actual delivered LOT quantity are known. Migration 095 resolves the delivery LOT to `MaterialLotId`, but a merged delivery line may contain several detail LOTs and does not by itself prove which slot/location was picked.
