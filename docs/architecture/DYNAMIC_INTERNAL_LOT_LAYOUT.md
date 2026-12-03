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

Migrations 163-165 establish the metadata, dynamic production generator and administration surface. V1 remains the only seeded production layout and continues to generate the same 20-character LOT. Before publishing a layout that changes generated LOTs, complete and verify:

1. Draft/preview/publish/retire procedures with MES permission MES.IFS_MAP_CENTER / EDIT, site scope, immutable published versions and audit.
2. Dynamic source resolver and renderer in MES.usp_FVN_BuildProductionLotNo; change @LotNo from char(20) to nvarchar(120) and append a backward-compatible optional LotType/output metadata contract.
3. Upgrade MES.usp_FVN_ProductionLot_Create to pass the selected WIP/FG layout and persist LotLayoutId/GearCode on both MaterialLot and ProductionLot in the same transaction.
4. Upgrade every other canonical writer before making LotLayoutId NOT NULL.
5. Replace all 13/20/28-character and fixed-offset consumers with layout-aware APIs. Keep explicit V1 compatibility only for historical data.
6. Add the separate layout administration UI and site PlantCode editor.
7. Replicate published configuration to DB57 locally if that database is ever required to interpret a future layout; never call back to MES.
8. Compare every existing WIP/FG LOT with the V1 inline reader and old accessors; execute SQL and C# tests before a future layout is published.

Migration 164/165 now make a future V2 technically possible, but do not publish V2 until the remaining legacy consumers, SQL reports, DB57-local configuration strategy and end-to-end label/trace tests are complete. V1 remains the active baseline.

## Implemented application surface

- `PCTP/Shared/Common/LotNoLayoutProvider.cs` resolves `LotLayoutId` and `GearCode` from the canonical `MES.FVN_MaterialLot` row and caches the immutable layout by `LayoutId`.
- `PCTP/Modules/IfsSync/FormLotNoLayoutAdmin.cs` is a separate internal LOT layout screen. It supports Site/LOT type selection, segment editing, draft save, sample LOT preview, publish/retire and Site PlantCode maintenance.
- Menu entry: **Cấu hình hệ thống → Cấu trúc LOT nội bộ (Layout / Gear / Plant)**, permission `MES.IFS_MAP_CENTER` with Site scope. It is intentionally separate from **Quy tắc mã LOT / Lô sản xuất**.


## Read-only rollout verification

After applying migrations 164 and 165, run `SQL/FVN_PCTP/05_MES/Diagnostics/ValidateDynamicInternalLotLayout.sql` in FVN_PCTP. It reports migration ledger state, layouts/segments, missing or mismatched canonical LayoutId/GearCode, generated LOT length and Gear snapshot mismatches, ProductionLot-vs-MaterialLot snapshot mismatches, and label suffix lengths. Resolve every mismatch before publishing V2.
