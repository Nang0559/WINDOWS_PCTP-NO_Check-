# Dynamic internal LOT layout

## Scope and distinction

MES.FVN_MaterialLot.LotNo is the canonical internal LOT identity. It is distinct from the business/customer-facing code in MES.FVN_LotCodeRegistration.ProductionLotCode and its FVN_LotCodeRule configuration. Do not use the customer/business LOT rule editor to configure the internal LOT structure.

Migration 163 introduces layout metadata and inline readers. It deliberately does not switch production LOT generation yet. Migration 120 still owns MES.usp_FVN_BuildProductionLotNo until a writer cutover migration updates both its output type and every caller in the same deployment.

## V1 compatibility layout

For WIP and FG, V1 reproduces the existing 20-character production LOT:

| Order | Segment | Width | Source |
|---:|---|---:|---|
| 1 | DATE | 6 | Production date, YYMMDD |
| 2 | ITEM | 5 | Historical ItemId5 mapping |
| 3 | SHIFT | 1 | Character 1 of ProductionOrder.ShiftCode |
| 4 | GEAR | 1 | Character 2 of ProductionOrder.ShiftCode |
| 5 | LINE | 3 | Production line LOT code |
| 6 | MACHINE | 4 | Site + line + department machine map |

The DepartmentCode is still a lookup key for FVN_ProductionLotMachineCodeMap; it is not the final four-character LOT segment. The final segment is MachineCode4.

For RAW and PACK, the source LOT may be assigned by a supplier or external process. Their V1 layout is EXTERNAL/opaque: it preserves the complete original LOT and does not invent a production date or Gear.

## Data model added by migration 163

- MES.FVN_LotNoLayout: Site + LotType + version, mode, status, effective date and maximum length.
- MES.FVN_LotNoLayoutSegment: ordered segments, width, registered value source and source parameter.
- MES.FVN_SitePlantCode: optional two-character PlantCode per Site. No plant codes are guessed or seeded.
- MES.FVN_LotNoLayoutAudit: seed/backfill audit events.
- MES.FVN_MaterialLot.LotLayoutId and GearCode: canonical snapshot fields.
- MES.FVN_ProductionLot.LotLayoutId and GearCode: production trace snapshot fields.

The new columns remain nullable in migration 163 as a compatibility bridge. Existing LOTs are backfilled, and AFTER INSERT compatibility triggers assign the effective LayoutId/GearCode for new canonical MaterialLot and ProductionLot rows. They are not made NOT NULL until all write paths and deployment data have been verified.

## Read APIs

- MES.ufn_FVN_LotNoLayout_Resolve(SiteCode, LotType, AsOf) resolves a published layout by scope and effective date.
- MES.ufn_FVN_LotNo_ReadSegments(LayoutId, LotNo) returns every segment with its calculated position and value.
- MES.ufn_FVN_LotNo_Read(LayoutId, LotNo) returns standard fields (DATE, ITEM, SHIFT, GEAR, LINE, DEPT, MACHINE, PLANT, EXTERNAL).

Readers require the stored LayoutId. They must not infer a layout from the LOT text because LotType is not encoded in the LOT.

## Locked decisions

- Gear is a segment in the layout. V1 reads it from character 2 of the two-character ShiftCode.
- A later layout may source Gear independently, but only from a registered source such as a production-order or line master field.
- PLANT is a supported two-character segment. SiteCode is not truncated to derive it; the site-to-plant mapping must be configured.
- The initial generated LOT limit is 60 characters; canonical database storage ceiling remains 120 to preserve existing supplier and business LOT compatibility.
- All four LotTypes use the same layout metadata and reader framework. RAW/PACK may remain external/opaque or use a generated layout; the shared renderer accepts RAW/WIP/FG/PACK and will not rewrite supplier LOTs under an EXTERNAL layout.
- DB57 must not call MES procedures/functions or use a linked-server dependency. Future configuration must be replicated locally before DB57 can consume a new layout.

## Cutover and remaining compatibility work

Migrations 163-165 establish the metadata, dynamic production generator, delivery-session segment matching and administration surface. V1 remains the only seeded production layout and continues to generate the same 20-character LOT. The following work remains before publishing a layout that changes LOT structure:

1. Upgrade every remaining canonical LOT writer to pass an explicit `LotLayoutId`/`GearCode`; keep nullable columns only until no insert path relies on the migration 163 AFTER INSERT compatibility trigger. Then backfill/verify and make `LotLayoutId` NOT NULL.
2. Migrate the remaining C# consumers that currently receive only a LOT string to pass Site + Part + MaterialLotId/LayoutId. Use `LotNoLayoutProvider` and the named-segment overloads; parameterless `LotCodeHelper` methods remain V1 compatibility only.
3. Migrate remaining SQL reports and legacy procedures that still use `LEFT(...,13)`, `LEFT(...,20)`, `SUBSTRING(...,13,1)` or fixed Gear offsets. Migration 164 already replaces migration 162 delivery allocation comparison with named DATE/ITEM/SHIFT/GEAR segments under each candidate LOT's stored LayoutId.
4. DB57 must never call MES procedures/functions or use a linked-server dependency. If DB57 needs to interpret a future layout, its own local copy of the published layout snapshot must be provisioned; otherwise keep the DB57 procedure on the legacy V1 contract.
5. Run exact V1 parity diagnostics, SQL Server execution of migrations 164/165, Windows build, full QC, SQL integration and real label print/scan/trace tests before publishing V2.

A CI guard now rejects new literal Gear/13-character offsets in changed C#/SQL files. The explicit V1 compatibility helper, migration 163 backfill, migration 164 guarded replacement text and read-only V1 parity diagnostic are allowlisted because they must reference the historical representation.

Migration 164/165 make a future V2 technically possible, but do not publish V2 until the remaining C# consumers, legacy SQL reports, DB57-local decision and end-to-end tests are complete. V1 remains the active baseline.

## Implemented application surface

- `PCTP/Shared/Common/LotNoLayoutProvider.cs` resolves `LotLayoutId` and `GearCode` from the canonical `MES.FVN_MaterialLot` row and caches the immutable layout by `LayoutId`.
- `PCTP/Modules/IfsSync/FormLotNoLayoutAdmin.cs` is a separate internal LOT layout screen. It supports Site/LOT type selection, segment editing, draft save, sample LOT preview, publish/retire and Site PlantCode maintenance.
- Menu entry: **Cấu hình hệ thống → Cấu trúc LOT nội bộ (Layout / Gear / Plant)**, permission `MES.IFS_MAP_CENTER` with Site scope. It is intentionally separate from **Quy tắc mã LOT / Lô sản xuất**.


## Read-only rollout verification

After applying migrations 164 and 165, run `SQL/FVN_PCTP/05_MES/Diagnostics/ValidateDynamicInternalLotLayout.sql` in FVN_PCTP. It reports migration ledger state, layouts/segments, missing or mismatched canonical LayoutId/GearCode, generated LOT length and Gear snapshot mismatches, ProductionLot-vs-MaterialLot snapshot mismatches, and label suffix lengths. Resolve every mismatch before publishing V2.

## Update after migrations 168 and 169

Fresh-install order is `163 -> 164 -> 166 -> 167 -> 165 -> 168 -> 169` (164 no longer patches procedures; 166 does). 168 adds the Publish allow-list, the filtered unique PUBLISHED index, the 60-character cap for GENERATED layouts and stored-LOT carton/pallet labels. 169 adds the retire guard, the SaveDraft 60 cap, the V2/DB57 readiness gate, the Site V1 seed, LOT-date layout assignment, the DB57 export/import and the exact-length check (see `SQL/FVN_PCTP/05_MES/Migrations/README.md`).

Still open (not solved by a migration): phase D (remaining fixed-offset C#/SQL consumers, legacy report procedures on DB57), the layout-less `LotCodeHelper.GetSearchKey/GetFullKey/BuildLotMatchSql/StripCounterAndQty` compatibility methods (they still cut to the V1 widths; new code must use the overloads that take a `LotNoLayout`), a generator dry-run at Publish, a SQL job that runs 163-169 on an empty database, a parser configuration for supplier (RAW) LOTs, and the V2 end-to-end test. Do not publish V2 before these are closed.

