# FVN_PCTP / MES SQL deployment package

## Quy ước đặt tên

- Tên file: `NNN_MES_TenNgan.sql`; không khoảng trắng. Mã migration đầy đủ (`NNN` hoặc `NNNA`) phải duy nhất; cùng tiền tố 3 chữ số được phép có hậu tố chữ khác nhau (`335A`, `335B`).
- `MigrationVersion` ghi vào ledger đúng bằng số trong tên file (kể cả hậu tố).
- Thư mục này chỉ chứa migration và `Rollback/`. Script chẩn đoán để ở `../Diagnostics`, job SQL Agent ở `../Jobs` (chạy tay sau 339/346), worksheet ở `../Worksheets`.

**Target:** the new FVN_PCTP database. Select the target database in SSMS before executing.
**Compatibility:** SQL Server 2016 RTM or later, with database compatibility level 130 or later for JSON and `STRING_SPLIT` migrations. The migration source avoids `CREATE OR ALTER` (introduced in SQL Server 2016 SP1) and uses SQL Server RTM-compatible create-stub + `ALTER` patterns where an object must be upgraded without dropping it. Scripts do not use `STRING_AGG`, do not hardcode `USE`, and do not write to IFS9 or B7R2_FCC. Run migrations in order, one file at a time, with a batch-aware executor (SSMS `GO` processing or equivalent). `GO` is a client batch separator, not a SQL Server statement; a generic `SqlCommand` cannot execute a file containing `GO`. A runner must stop on any batch error (`sqlcmd -b` or equivalent) and verify the migration ledger after each file. Migration 142 repeats its database/prerequisite guards across batches so a continuing batch runner cannot reach later DDL after a failed guard; this protection is not a claim that all historical migrations have identical guards.

## SQL Server RTM compatibility repairs

The following historical migrations contained executable `CREATE OR ALTER` statements and have been converted to RTM-compatible object creation/upgrade patterns: 061, 062, 063, 064, 067, 077 and 105. The object definitions are now created as a minimal stub only when absent, followed by `ALTER`; existing procedures/views/triggers are not dropped merely to change their definition. References to `CREATE OR ALTER` inside comments or dynamic-definition conversion logic (for example migrations 075, 116 and 120) are not executable top-level syntax.

SQL Server 2014 or earlier is not supported by this package as currently designed: migrations 012 and later use SQL Server 2016 JSON functionality, and migrations 095/100/112/118 use `STRING_SPLIT`. Those features require SQL Server 2016 and database compatibility level 130. If the actual engine is older than 2016, the JSON and split logic must be rewritten; removing `CREATE OR ALTER` alone is insufficient.

## SQL Server 2016 RTM compatibility rule for migrations 163–165 and later LOT-layout work

The deployment baseline is **SQL Server 2016 RTM (13.0.1742.0) with database compatibility level 130**. Migrations 163–165 are compatible with this baseline. Migration 165 deliberately accepts a typed XML segment document (`@SegmentsXml xml`) from the WinForms caller; XML is the selected interface contract, not a workaround required by this server version.

For every new migration in this LOT-layout stream:
- Declare the minimum tested SQL Server version in the header; target SQL Server 2016 RTM with compatibility level 130.
- `OPENJSON`, `ISJSON`, and `STRING_SPLIT` are available at compatibility level 130; use them when appropriate, while retaining XML where it is the established typed contract.
- Do not use `CREATE OR ALTER`: the deployed engine is SQL Server 2016 RTM, before SP1. Use guarded create-stub + `ALTER` patterns where an existing object must be upgraded.
- Do not introduce `STRING_AGG` or syntax/features requiring a later SQL Server release unless the deployment baseline is formally raised.
- Use idempotent object/column/index/constraint guards, explicit prerequisite checks, and a migration-ledger write only after all changes succeed.
- Use `GO` only as a client-side batch separator and run with an error-stopping batch-aware executor.

The package-wide compatibility baseline remains SQL Server 2016 RTM; the focused LOT-layout stream must not silently lower that baseline or require a newer engine.

## Migration order

Run one file at a time, in order:

| Version | File | Contents |
|---|---|---|
| 000 | 000_MES_MigrationFramework.sql | MES schema and migration ledger |
| 001 | 001_MES_MasterAndBom.sql | IFS9 read models, staged IFS cost buckets, controlled BOM revision/components |
| 002 | 002_MES_InventoryProductionGenealogy.sql | PO, Lot, immutable stock ledger, balance projection, receipts, production and genealogy |
| 003 | 003_MES_Types.sql | TVP contracts for scans, movement batches and BOM components |
| 004 | 004_MES_Procedures.sql | Stock posting, FIFO candidates, trace queries and BOM approval |
| 005 | 005_MES_Indexes.sql | FIFO, stock history, production and genealogy indexes |
| 006 | 006_MES_Functions.sql | Inline TVFs for available stock and Lot movement timeline |
| 007 | 007_MES_IntegrityAndReservations.sql | Cross-site/BOM/PO integrity and reservation table |
| 008 | 008_MES_ReservationAndGenealogyProcedures.sql | Reserve, consume, release and link actual consumption to finished Lot |
| 009 | 009_MES_ValidationAndGuards.sql | PO receipt consistency trigger and ledger-vs-balance reconciliation |
| 010 | 010_MES_SecurityRoles.sql | Least-privilege database roles and object grants |
| 011 | 011_MES_BatchPostingProcedure.sql | Atomic TVP inventory movement batch (maximum 500 rows) |
| 012 | 012_IFS_MasterDataSync.sql | IFS one-way Part Catalog, Inventory Part and BOM snapshots with staging/apply |
| 013 | 013_FVN_TablePrefixStandardization.sql | Renames every physical user table in FVN_PCTP to FVN_* and creates legacy-name synonyms for compatibility |
| 014 | 014_PCTP_SiteScopedPartAndWarehouse.sql | Explicit PCTP site allow-list, (SiteCode, PartNo) extensions, Warehouse/Rack/Slot hierarchy and Slot→MES location mapping |
| 015 | 015_PCTP_TpLotSlotAndHistory.sql | TP LOT attributes, SlotLot projection and StockHistory evidence; no duplicate quantity ledger |
| 016 | 016_PCTP_IFSOrderSnapshotsAndDelivery.sql | IFS MP/SP delivery-order snapshots and PCTP delivery history |
| 017 | 017_PCTP_QrDeliveryAndInternalTransfers.sql | QR/delivery idempotency, quarantine audit and internal transfer/return documents |
| 018 | 018_PCTP_ReturnAndAbnormalWorkflow.sql | Return header/detail, QT Chung, affected LOT, initial QC, rework, disposition, compensation and workflow transitions |
| 019 | 019_PCTP_SlotLotProjectionContract.sql | Site-aware SlotLot TVP and atomic replacement guarded by MES balance reconciliation |
| 020 | 020_PCTP_QueuedDeliveryFifoAndPurchaseOrders.sql | Queued delivery/pick details, per-site FIFO configuration and special DB purchase-order snapshots |
| 021 | 021_PCTP_FifoPolicyAndSlotInventoryViews.sql | Site-scoped FIFO upsert and MES-backed slot inventory view |
| 022 | 022_PCTP_CustomerLotNormalizationAndQrWrite.sql | Customer-specific LOT normalization and site-aware QR insert contract |
| 023 | 023_PCTP_InspectionLog.sql | Site-scoped inspection/tem reconciliation history |
| 024 | 024_PCTP_LegacySiteMappingAndPreflight.sql | Optional data-migration mapping tables and read-only B7R2_FCC preflight; requires source DB on the same SQL Server |
| 025 | 025_PCTP_MESInventoryPostingAdapter.sql | PCTP slot-aware adapter to the canonical MES inventory posting procedure |
| 026 | 026_PCTP_StockMovementGuardAndLotAdjustmentHistory.sql | Idempotency guard and LOT adjustment audit |
| 027 | 027_IFS_WarehouseSyncAndEntityStatus.sql | Add IFS WAREHOUSE staging/apply, 800-character description and warehouse batch counts |
| 028 | 028_IFS_SupplierAndCanonicalComponentLot.sql | IFS supplier master sync, five-character canonical item identity allocation and component LOT builder |
| 029 | 029_FVN_InternalItemAndSupplierIdentity.sql | FVN-owned ItemId5 and SupplierId5 identity masters with internal IDENTITY keys and stable base-36 tokens |
| 030 | 030_CanonicalItemIdentityInIfsApply.sql | Makes MES.FVN_ItemIdentity the only ItemId5 allocator used by IFS apply; dbo.FVN_PartIdentity remains compatibility-only |
| 031 | 031_MES_ComponentPurchaseOrderReleaseAndLabels.sql | MES-owned component PO and component LOT release |
| 032 | 032_MES_ComponentLotCanonicalReceiptPosting.sql | Component LOT receipt through canonical MES stock ledger |
| 033 | 033_MES_ShiftPlanningBomDemandAndPartToWip.sql | Shift production plan, IFS BOM demand and PART-to-WIP issue |
| 034 | 034_MES_ProductionExecutionRoutingAndComponentTrace.sql | Routing, production LOT execution, direct/WIP transfer and actual component genealogy |
| 035 | 035_MES_PerUnitProcessLabels.sql | Unique per-product labels reserved and printed at each operation |
| 036 | 036_MES_ProductionLifecycleWorkflow.sql | Shared workflow transitions for plan/order/operation, state projection, guards, audit and timeline |

### Supplemental MES migrations 037–129

Run the existing supplemental MES migration files in the order below, after their declared prerequisites are satisfied. Each script's prerequisite guards and the actual migration ledger take precedence over assuming every numeric version exists.

| Version | File |
|---:|---|
| 037 | 037_IFS_SelectiveEntitySync.sql |
| 038 | 038_MES_FirmPlanAutoComponentDemand.sql |
| 039 | 039_MES_DocumentMetadataRegistry.sql |
| 045 | 045_MES_ComponentPoLabelPrint.sql |
| 046 | 046_MES_ProductionOrderRequiresFirmPlan.sql |
| 047 | 047_MES_ProductionFlowControlTower.sql |
| 048 | 048_MES_ProductionOrderRequiresFulfilledComponents.sql |
| 049 | 049_MES_ProductionFlowChangeVersionAndBomVisibility.sql |
| 050 | 050_MES_ComponentDemandDocumentViewsAndMetadata.sql |
| 051 | 051_MES_DocumentDesignerMetadataWrite.sql |
| 052 | 052_MES_DocumentDesignerCreateAndMenu.sql |
| 053 | 053_MES_UiDesignerTrustedRegistryOnly.sql |
| 054 | 054_MES_UiDesignerMenuConcurrency.sql |
| 055 | 055_MES_UiMenuRuntimeList.sql |
| 056 | 056_MES_UiLayoutDesigner.sql |
| 057 | 057_MES_UiScreenCatalog.sql |
| 058 | 058_MES_UiScreenAuditList.sql |
| 059 | 059_MES_UiMenuProfiles.sql |
| 060 | 060_MES_UiMenuProfileOrderDelete.sql |
| 061 | 061_MES_ComponentPackSpecAndQrLabels.sql |
| 062 | 062_MES_ComponentReceiptIdempotencyAndLabelLog.sql |
| 063 | 063_MES_ComponentPalletLabels.sql |
| 064 | 064_MES_ComponentPackSpecImportBravo.sql |
| 065 | 065_MES_ProductionOrderLabels.sql |
| 066 | 066_MES_ProductionUiScreens.sql |
| 067 | 067_IFS_ProductionLineSync.sql |
| 068 | 068_IFS_SiteWorkCenterSyncAndProductionLink.sql |
| 069 | 069_IFS_SyncRuntimeSelectedEntitiesCompatibility.sql |
| 070 | 070_IFS_SyncBatchModeConstraint.sql |
| 071 | 071_IFS_SelectiveApplyGuardFvnCompatibility.sql |
| 072 | 072_IFS_SelectiveApplyGuardSemicolonFix.sql |
| 073 | 073_IFS_SelectiveApplyGuardExactTerminator.sql |
| 075 | 075_MES_ProductionLineSiteAndMappingConsistency.sql |
| 076 | 076_MES_MasterDataUnification.sql |
| 077 | 077_MES_WorkCenterDepartmentConsistencyAndSiteSetup.sql |
| 078 | 078_MES_WorkCenterLinkCodesFromIfs.sql |
| 079 | 079_MES_LineCodeCrossRef5To3.sql |
| 079b | 079b_MES_LineCodeCrossRefSeed.sql |
| 080 | 080_MES_DepartmentCodeCrossRefAndMaintenance.sql |
| 081 | 081_MES_StrictMasterDataChain.sql |
| 082 | 082_MES_ControlTowerExtrasAndComponentFlow.sql |
| 083 | 083_MES_SlotMesLocationMapping.sql |
| 084 | 084_IFS_InventoryLocationSync.sql |
| 085 | 085_IFS_WarehouseMapAndMapCenter.sql |
| 086 | 086_IFS_LocationPerWarehouse.sql |
| 088 | 088_MES_FinishedGoodsShippingFlow.sql |
| 089 | 089_IFS_CustomerSyncAndCustomerMap.sql |
| 090 | 090_IFS_MasterDataMapHub.sql |
| 091 | 091_SEC_SiteAccessAdministration.sql |
| 092 | 092_MES_CustomerMapPerSite.sql |
| 093 | 093_PCTP_ReportCurrentStockPerSite.sql |
| 094 | 094_PCTP_NhapTPReceivingWorklistView.sql |
| 095 | 095_PCTP_DeliveryLotMaterialLotLink.sql |
| 096 | 096_MES_OneAreaOneLocationPerWarehouse.sql |
| 097 | 097_IFS_SalesPartAndCrossReferenceSync.sql |
| 098 | 098_DeliveryPart_IfsCompare.sql |
| 099 | 099_IFS_SalesPartMapHub.sql |
| 100 | 100_PCTP_DeliveryPartSalesPartKeys.sql |
| 101 | 101_MES_StockPartOfCustomerPart.sql |
| 102 | 102_MES_StockPartCandidatesOfCustomerPart.sql |
| 103 | 103_MES_DeliveryPartCheckConversionGuard.sql |
| 104 | 104_MES_DeliveryPartIfsOnlyAndRetireComparePart.sql |
| 105 | 105_MES_DeliveryPartKeysOnSave.sql |
| 106 | 106_MES_DeliveryFactoryPartVariants.sql |
| 107 | 107_MES_DeliveryPartGenealogyTimeline.sql |
| 108 | 108_MES_ReportStockHistory.sql |
| 109 | 109_MES_QrReaderLockProcedures.sql |
| 110 | 110_MES_DeliveryCommandLedgerProcedures.sql |
| 111 | 111_MES_RetireBravoNhapTPView.sql |
| 112 | 112_MES_DeliveryTmpLineAndTakeLot.sql |
| 113 | 113_MES_DeliveryCommandQrClaimPartNo.sql |
| 114 | 114_MES_DeliveryOrderShortageAndMergeLot.sql |
| 115 | 115_MES_DeliveryCommandDeliveryRowsAndQrArchive.sql |
| 116 | 116_MES_CanonicalDeliveryQrScannerBridge.sql |
| 117 | 117_MES_QrChangeTimeTable.sql |
| 118 | 118_MES_DeliveryPreflightAndConfirmStockPlan.sql |
| 119 | 119_MES_DeliveryConfirmStock.sql |
| 120 | 120_MES_ThreeLayerPartActiveGuardAndLegacyLotCodeMap.sql |
| 121 | 121_MES_ProductionLotItemIdFromBravo.sql |
| 122 | 122_MES_ItemIdBravoThreeCodeMatch.sql |
| 123 | 123_MES_ItemIdBravoExactPartWins.sql |
| 124 | 124_MES_ItemIdBravoCompareReport.sql |
| 125 | 125_MES_PartCodeThreeLayerView.sql |
| 126 | 126_MES_WarehouseCreateLinkedToSiteAndIfs.sql |
| 127 | 127_MES_SiteAreaWarehouse.sql |
| 128 | 128_MES_InternalTransferSiteAreaWarehouse.sql |
| 129 | 129_MES_MaterialLotIdStandard.sql |

The supplemental table above lists the MES migration files that exist in the repository for versions 037–129. Numbering gaps are real: do not create placeholder scripts or infer a migration from a missing number. Security scripts under `08_Security` (including 037–044, 074 and 087) are a separate deployment package and must be reviewed/applied according to `08_Security/README.md`; they are not interchangeable with same-numbered MES migration files.

### MES migrations 135+

| Version | File | Contents |
|---:|---|---|
| 135 | 135_MES_CanonicalInventoryBalanceViews.sql | Canonical location/LOT balance views and FIFO date; no legacy stock projection; requires 025 and 129 |
| 136 | 136_MES_CanonicalFifoLocationAllocation.sql | Read-only FIFO allocation preview across canonical LOTs and locations; requires canonical inventory views 135 |
| 137 | 137_MES_DeliverySessionReadModel.sql | Durable delivery session and session-line read model; requires delivery QR/TakeLot migration 134 |
| 138 | 138_MES_DeliveryScanAndAllocation.sql | Persist session-scoped QR scans with `(DeliverySessionId, QrHash)` idempotency and canonical LOT/location allocations; requires 025, 129, 136 and 137 |
| 139 | 139_MES_DeliveryScanFifoReserve.sql | Register QR idempotently and reserve canonical FIFO quantity across LOTs/locations; requires 129, 135, 136, 137 and 138 |
| 140 | 140_MES_DeliveryPreflightAndLocationPostingAdapter.sql | Add SlotId-free location posting adapter and read-only session preflight; requires 025, 135 and 139 |
| 141 | 141_MES_DeliveryConfirmSessionIssue.sql | Confirm by DeliverySessionId, release reservations and post ISSUE with transaction IDs atomically; requires 140 |
| 142 | 142_MES_TypedDeliveryCustomerProfile.sql | Typed Site + Customer + DeliveryMode (MP/SP) + OrderSource profile, RequireShipment, append-only audit (UPDATE/DELETE blocked by trigger), required-profile procedure and active-only view; business flags have no defaults; preserves CustomerMap/ConfigKey; requires 092 and 141 |
| 161 | 161_MES_DeliverySessionLifecycleHardening.sql | `usp_FVN_Delivery_CancelSession` (releases ReservedQty, scans, lines and handling-unit claims atomically; refuses posted sessions), `usp_FVN_Delivery_ReleaseStaleSessions` (explicit, bounded sweep of idle sessions holding reservations), append-only `FVN_DeliveryScanRejection` + `usp_FVN_Delivery_LogRejectedScan`, and Preflight/Confirm `@AllowPartial` (default 1 = unchanged) with new `LINE_OVER_REQUIRED` / `ONHAND_SHORT` / strict `LINE_SHORT` checks; requires 141 and 156; guarded by `SET NOEXEC` so it never half-applies |

The applied versions are recorded in `MES.FVN_SchemaMigration` after migration 013. Before migration 013, query `MES.SchemaMigration`; after migration 013, use the physical table:

```sql
SELECT MigrationVersion,MigrationName,AppliedAtUtc,AppliedBy
FROM MES.FVN_SchemaMigration ORDER BY MigrationVersion;
```

Run migration 013 only after 000–012 have completed successfully. Run 014–030 after 013 in version order; migration 024 is optional for source-data preflight, but 025 and later still require their documented prerequisites. Migration 027 requires migration 026; migration 028 requires 027; migration 029 requires 028; migration 030 requires 029.

Mapping worksheet: `../Worksheets/142_ProfileMapping_Worksheet.sql` requires explicit CustomerNo + Site + MP/SP profile rows; it aborts while empty/placeholders remain and never falls back to ConfigKey.

## Migration 161 — operational notes

- Rows for 143–160 are not listed in the table above; they are applied in numeric order and recorded in `MES.FVN_SchemaMigration`.
- 161 does not schedule anything. To release abandoned sessions run, for example:
  `EXEC MES.usp_FVN_Delivery_ReleaseStaleSessions @IdleHours=24, @Actor=N'job:delivery-sweep', @MaxSessions=50;`
  from an explicit admin action or a SQL Agent job, after reviewing the returned `Outcome` rows (`CANCELLED` / `FAILED`).
- A session with POSTED allocations cannot be cancelled (error 58453); correct it with a controlled return/reversal.
- Not changed by 161: QR payloads that are not `FVN-HU:` are still reserved by FIFO, not by the physical LOT, and the same legacy QR can be scanned in two different sessions while stock exists. Closing that needs a business decision on whether legacy QR payloads are unique per container.

## Migration numbering note

Migration scripts 130 and 131 are absent from this repository; the sequence resumes at 132. The historical reason is not yet verified, so do not label these numbers intentional reservations until branch/commit history and the target migration ledger have been checked. Do not renumber existing scripts or invent a missing migration. Confirm whether 130/131 were skipped, retired, or omitted before deployment.

## Architecture rules

- IFS9 is read-only and authoritative for synchronized part/site/location data. MES.Ifs* tables are read models, not manually maintained masters.
- Part and location identity is scoped by SiteCode plus source code until global uniqueness is proven.
- IFS cost bucket data is staged in MES.IfsBomBucketStage and remains PENDING_ENGINEERING_VERIFICATION. It is not an approved production BOM.
- MES.InventoryTransaction is the immutable quantity movement ledger. MES.InventoryBalance is the transactionally maintained projection.
- MES.MaterialExecutionEvent records production execution and references the stock movement; it is not a second stock ledger.
- MES.FinishedLotGenealogy must be linked from actual CONSUME events, never inferred from BOM quantities or planned quantities.
- No price, cost, currency, valuation, GL/AP/AR or accounting posting columns are introduced.
- Migration 013 applies the FVN_ prefix to every physical user table in every schema in FVN_PCTP. It preserves the former two-part names as synonyms for SQL compatibility; all new physical PCTP tables in dbo or other domain schemas must be created as dbo.FVN_<Name> (or <Schema>.FVN_<Name>). Synonyms are compatibility aliases, not physical tables.
- Direct bulk-load APIs such as SqlBulkCopy must target the physical FVN_ table name, not a compatibility synonym.
- Migrations 000–012 create the initial unprefixed MES/IFS tables; migration 013 normalizes their physical names after those migrations have run.

## Important deployment limitation

These migrations now provide the PCTP site-scoped schema foundation and several business document/workflow tables. They are **not yet the complete production installer or legacy data migration** from B7R2_FCC/PCTP. That migration must be built only after source-to-target mapping for STOCKTP, SlotLot, StockHistory, LUUPHIEUGIAOHANG, IFSPHIEUGIAHANG and IFSPHIEUGIAHANG_SP, including the Slot/Rack/Warehouse dependency closure, is reconciled against the live source metadata and application usage.

## Required validation before production

1. Confirm target context with SELECT DB_NAME() AS TargetDatabase, @@VERSION AS SqlServerVersion.
2. Confirm IFS9 PartNo, SiteCode, warehouse and location key semantics and maximum lengths.
3. Confirm receipt acceptance/quarantine workflow, unit conversion, negative-stock policy, return and adjustment approval.
4. Confirm FIFO priority (expiry-first vs manufacture-date-first) with operations.
5. Confirm the approved Engineering BOM source. Until verified, do not promote cost bucket snapshots. The approval procedure intentionally blocks SourceKind=IFS_VERIFIED pending a dedicated source-mapping gate.
6. Run migration scripts in a clean non-production database first.
7. Run MES.usp_ValidateInventoryBalance after test movements; it must return no rows.
8. Test duplicate idempotency keys, simultaneous reservations, simultaneous issues, rollback, split/merge and genealogy allocation.
9. Map actual database users into MES_Reader, MES_Operator and MES_BOMApprover only after role review. Migration 010 creates roles; it does not create users or logins.
10. Do not give application users direct INSERT/UPDATE/DELETE permission on inventory ledger or balance tables. Grant EXECUTE on approved procedures and SELECT on approved views/functions.

## Known next build items

- Reviewed conversion of the remaining PCTP QR/LOT/stock/delivery stored procedures and triggers to physical FVN_ names and MES ledger posting.
- PCTP C# repository conversion to pass SiteCode/PartNo and call the new FVN_ procedures/TVPs.
- PO receipt posting procedure with over-receipt and duplicate-document policy.
- Production order create/release procedure validating approved BOM, effective dates, site and product.
- Finished Lot receipt procedure and QR/document binding.
- Incremental IFS watermark policy after validating source change semantics; migration 012 currently performs full snapshot upserts.
- Data migration scripts with source/target counts, rejected-row staging, reconciliation and restart checkpoints.
- Deployment smoke tests, concurrency tests and rollback rehearsal.


## Migration 012 — IFS synchronization

Run `012_IFS_MasterDataSync.sql` after the preceding migrations 000–011 (it checks that 000 and 001 prerequisites exist). It creates the
`IFS` schema, raw-payload staging, typed Part Catalog / Inventory Part / BOM
snapshots and `IFS.usp_ApplySyncBatch`. It also refreshes the compatibility
projection `MES.IfsInventoryPart` used by existing MES foreign keys.
No Oracle connection is made by SQL Server; the PCTP C# service performs the
read-only Oracle extraction and SQL Server bulk staging.


## PCTP site setup after migration 020

Before creating PCTP warehouses or writing PCTP documents, register only the IFS sites that PCTP is authorized to use in `dbo.FVN_PCTPSite`. Then create each `dbo.FVN_Warehouse` with its `SiteCode`, preserve/assign its numeric `WarehouseId`, and create Rack/Slot rows. Map every active Slot to exactly one primary `MES.FVN_IfsInventoryLocation` using `dbo.FVN_SlotMesLocation`. Do not infer SiteCode from PartNo or equate SlotId with LocationNo.

PCTP part-extension records (`FVN_PartIdentity`, `FVN_PartOperationalProfile`, `FVN_PartCustomerRule`, FIFO configuration) must reference `IFS.FVN_InventoryPart` with both SiteCode and PartNo. New return/abnormal/delivery C# writes must supply SiteCode and the canonical PartNo; the current source repositories do not yet do so.

`019` intentionally makes `usp_FVN_Slot_SaveLots` a projection-only operation: it replaces QR/LOT rows only when aggregate quantities equal MES on-hand at the mapped location. It does not post stock movements. Post stock changes through the MES inventory posting contract first.

`021` adds `dbo.usp_FVN_ItemFifoConfig_Upsert` and `dbo.vFVN_PCTP_SlotInventory`; `022` adds `dbo.ufn_FVN_NormalizeCustomerLot` and `dbo.usp_FVN_DocQrCode_Insert`. The customer LOT rule is data-driven. Configure it only for confirmed customer/part combinations after mapping source codes to IFS `(SiteCode, PartNo)`.

Migration 024 is **not required to create the empty FVN_PCTP schema**. It creates explicit mapping tables and a read-only preflight procedure; it does not copy or update any B7R2_FCC data.

Migration 025 requires the MES posting procedure from migration 004. It does not depend on optional data-migration preflight 024.

- `026_PCTP_StockMovementGuardAndLotAdjustmentHistory.sql`: creates `dbo.FVN_StockMovementGuard` and `dbo.FVN_StockLotAdjustmentHistory` (replace `PCTPStockMovementGuard` / `PCTPStockLotAdjustmentHistory`). Prerequisite: 025.


## Migration 027 — IFS Warehouse synchronization

Run `027_IFS_WarehouseSyncAndEntityStatus.sql` after migration 026 and after the FVN_ table-name standardization in migration 013. It extends the existing IFS sync batch/staging contract to include `IFSAPP.WAREHOUSE`, applies the warehouse snapshot to `MES.FVN_IfsWarehouse`, and keeps the IFS source read-only. Oracle `CONTRACT`, `WAREHOUSE_ID`, `DESCRIPTION`, `OBJKEY`, and `OBJVERSION` are mapped to SiteCode, WarehouseCode, Description, SourceRowKey, and source-payload version respectively. IFS WAREHOUSE has no active-state column; a row returned by IFS is projected as IsActive=1, and missing rows are not automatically deactivated. The IFS sync form displays per-entity source batch counts, target counts, latest batch state and errors.


## Migration 028 — Supplier master and LOT identity

Migration 028 adds the read-only mirror `IFS.FVN_Supplier` from
`IFSAPP.SUPPLIER_INFO_GENERAL`. Supplier identity is global in IFS and is
therefore keyed by `SupplierCode`, not by PCTP SiteCode. It adds
`SupplierRows` to the sync batch and extends the existing IFS apply procedure.
The PCTP sync reads only `SUPPLIER_ID`, `NAME`, `OBJKEY`, and `OBJVERSION`.

The old Bravo name `Code0` is not used in the new domain model. Use
`SupplierCode` for the exact IFS supplier key and `SupplierId5` for the FVN-owned
five-character LOT token. Component LOTs retain the supplier identity using the FVN-owned SupplierId5 token
and follow this semantic layout:

```text
YYMMDD + SupplierId5 + ItemId5 + DocNo
```

`ItemId5` is a stable five-character MES item identity linked to the IFS
`(SiteCode, PartNo)`; it is not generated differently by each import or screen.
Existing `LegacyQrItemCode` values are preserved. Migration 028 extends the IFS apply procedure to allocate a stable `ItemId5` for every newly synchronized `(SiteCode, PartNo)`; `dbo.usp_FVN_PartIdentity_AllocateItemId5` is the serialized fallback for any part identity not yet assigned. The shared component LOT
builder is `MES.usp_FVN_BuildComponentLotNo`. Production/finished LOTs use a separate builder, `MES.usp_FVN_BuildProductionLotNo`, and the configured 2+3+4-character shift/line/department codes. It requires a supplier already
present in the synchronized IFS supplier master; migration 029 resolves that IFS key
to the stable internal `SupplierId5` before building the LOT.

The supplier foreign key is added WITH NOCHECK to preserve historical Bravo
LOT values while enforcing supplier validity for new/changed values. Reconcile
old supplier codes against IFS before trusting the legacy rows.

The 20-character production/finished-goods LOT is a separate identity domain:
YYMMDD (6) + ItemId5 (5) + ShiftCode (2: shift + gear) + LineCode (3) + DepartmentCode (4). Migration 028 creates `dbo.FVN_ProductionLine` and `dbo.FVN_ProductionDepartment`; configure the active site/line/department mapping before generating production LOTs. `MES.usp_FVN_BuildProductionLotNo` validates the mapping and returns exactly 20 characters.
It does not contain the printed-label sequence or quantity suffix. Do not add
SupplierCode to production/finished-goods LOTs. The QR token may append those
print-only fields, but the stock identity remains the first 20 characters.

Important source prerequisite: confirm the live IFS view metadata for
`SUPPLIER_INFO_GENERAL` before running the first sync. The C# extraction
expects `SUPPLIER_ID`, `NAME`, `OBJKEY`, and `OBJVERSION`; a source-view
column mismatch will stop the batch and record entity `SUPPLIER`.


## Migration 029 — FVN-owned ItemId5 and SupplierId5

Run `029_FVN_InternalItemAndSupplierIdentity.sql` after migration 028.

IFS keys remain unchanged and read-only:
- Item key: `(SiteCode, PartNo)` from `IFS.FVN_InventoryPart`.
- Supplier key: `SupplierCode` = the exact IFS `SUPPLIER_ID` string (including alphanumeric values such as `100002A`).

FVN_PCTP owns separate identity tables:
- `MES.FVN_ItemIdentity`: numeric `ItemIdentityId IDENTITY` plus stable unique `ItemId5` for each `(SiteCode, PartNo)`.
- `MES.FVN_SupplierIdentity`: numeric `SupplierIdentityId IDENTITY` plus stable unique `SupplierId5` for each IFS `SupplierCode`.

The 5-character tokens are FVN-generated base-36 identifiers in an alphabetic namespace (`A0001` etc.) so they cannot collide with migration 028's legacy numeric `ItemId5` values. Existing `ItemId5` values issued by migration 028 are copied without change. New tokens are allocated under application locks and are never recycled. Supplier names are refreshed from the IFS mirror; the IFS `SUPPLIER_ID` is never cast to a number.

Migration 029 replaces the component LOT builder to use:
`YYMMDD + SupplierId5 + ItemId5 + DocNo`.
Production LOT remains exactly 20 characters:
`YYMMDD + ItemId5 + ShiftCode(2) + LineCode(3) + DepartmentCode(4)`.

The compatibility procedure `dbo.usp_FVN_PartIdentity_AllocateItemId5` delegates to the new MES identity allocator. New application code should call the canonical MES procedures and must not generate the 5-character values itself.


## Migration 030 — Canonical ItemId5 allocation

Run `030_CanonicalItemIdentityInIfsApply.sql` after migration 029. Migration 028 originally embedded a second allocator in the IFS apply procedure and wrote new item tokens directly into `dbo.FVN_PartIdentity`. Migration 029 introduced the authoritative `MES.FVN_ItemIdentity` master, but the old IFS apply block must also be replaced to prevent two allocation authorities. Migration 030 patches `IFS.usp_ApplySyncBatch` so it delegates missing item tokens to `MES.usp_FVN_AllocateItemId5`. The old `dbo.FVN_PartIdentity` remains only as a compatibility projection for legacy readers; its trigger rejects changes to already-issued tokens. No IDENTITY columns are added to every IFS, BOM, inventory, or transaction table: the internal identity keys live only in the two dedicated identity masters.


## Migration 031 — MES-owned component purchase orders and LOT release

Run `031_MES_ComponentPurchaseOrderReleaseAndLabels.sql` after migration 030. Component purchase orders and their statuses are owned entirely by MES_PCTP; no IFS purchase-order status is read or required. IFS is referenced only as the read-only Site/Part/Supplier master source. Excel import creates/updates MES-owned DRAFT orders; validation moves an order to VALIDATED. Only the MES release procedure issues a stable component LOT per order line and a persistent `FVN1|<LOTNO>` QR payload. Releasing an already released order is idempotent. Reprinting records an audit row and returns the exact original LOT and QR payload; it never allocates a new LOT. Receipt processing must consume this issued LOT and post stock through the established MES stock-movement contract; this migration does not directly update inventory balance or claim to implement the WinForms Excel/scan UI.


## Migration 032 — Component LOT receiving

Run `032_MES_ComponentLotCanonicalReceiptPosting.sql` after 031. It links each MES-issued component QR LOT to `MES.FVN_MaterialLot` at release time (initially BLOCKED), then posts every accepted receiving quantity through `dbo.usp_FVN_PCTP_PostStockMovement`. Partial receipts are supported across multiple receipt documents; the receipt-line idempotency key prevents duplicate posting. The procedure requires an active `dbo.FVN_SlotMesLocation` mapping for the selected Site/Slot. It does not write inventory balances directly. Use `MES.usp_FVN_ComponentReceipt_Post` for the receiving transaction.


## Migration 033 — Production shifts, BOM demand and PART-to-WIP issue

Run `033_MES_ShiftPlanningBomDemandAndPartToWip.sql` after migration 032. Configure each active Site's shift codes in `MES.FVN_ProductionShift` and map physical Slots to exactly one inventory area using `dbo.FVN_InventoryAreaSlot` (`PART` or `WIP`). Upload rows carry Site, PlanNo, production date, shift, line, product, quantity and UOM; each upload batch is committed atomically. Demand generation reads the synchronized IFS BOM header/alternative/component snapshots, rejects missing or ambiguous effective alternatives, and calculates net requirements against unreserved PART-area on-hand. It does not use unverified cost-bucket staging. Component issue posts a single MES `MOVE` transaction from PART/AVAILABLE to WIP/WIP through the existing PCTP stock adapter; the stock ledger and balances remain the sole quantity authority.


## Production shift setup

Migration 033 intentionally does not assume a universal shift calendar. Configure the real Site-specific shifts before importing a plan, for example:

```sql
INSERT MES.FVN_ProductionShift(SiteCode,ShiftCode,ShiftName,StartTime,EndTime,CrossesMidnight)
VALUES(N'<SITE>',N'<SHIFT_CODE>',N'<SHIFT_NAME>','07:00','15:00',0);
```

Use the actual times and codes approved by production; overnight shifts set `CrossesMidnight=1`. Map each physical slot to exactly one inventory area after checking its MES location mapping:

```sql
INSERT dbo.FVN_InventoryAreaSlot(SiteCode,SlotId,AreaCode,CreatedBy)
VALUES(N'<SITE>',<SLOT_ID>,'PART',N'<USER>');
-- Configure a separate destination slot as WIP:
INSERT dbo.FVN_InventoryAreaSlot(SiteCode,SlotId,AreaCode,CreatedBy)
VALUES(N'<SITE>',<WIP_SLOT_ID>,'WIP',N'<USER>');
```

Do not assign one slot to both areas. Shift setup and PART/WIP area assignment are explicit configuration, not inferred from slot or warehouse names.


## Migration 034 — production execution and component genealogy

Run `034_MES_ProductionExecutionRoutingAndComponentTrace.sql` after 033.
It extends the existing MES production-order/material and genealogy structures;
it does not create a second stock ledger. Production output LOTs are canonical
`MES.FVN_MaterialLot` records created through
`MES.usp_FVN_BuildProductionLotNo`.

Before releasing production orders, configure:
- `MES.FVN_ProductionPartPolicy`: each internally produced (SiteCode, PartNo)
  must be explicitly classified as `WIP` (manufactured subassembly) or `FG`
  (finished product). A component with this policy is `MAKE`; a component
  without it is treated as purchased `BUY`. MAKE demand reads available stock
  from the configured WIP/FG area and is never issued from PART.
  The policy is checked when a production LOT is created.
- `MES.FVN_ProductionLotCodeMap`: map the plan's production line code to the
  three-character LOT line code and four-character department code.
- `MES.FVN_ProductionRouting` and `MES.FVN_ProductionRoutingStep`: configure
  the effective operation sequence and `DIRECT` / `VIA_WIP` transfer mode.
  Exactly one final step must have `IsFinalOutput=1`; all earlier steps must
  have `IsFinalOutput=0`. The selected routing revision is snapshotted on
  the production order so later route edits do not rewrite an active order.
- Map WIP/FG physical Slots in `dbo.FVN_InventoryAreaSlot` and
  `dbo.FVN_SlotMesLocation`. Migration 034 adds the `FG` area.

`DIRECT` records the same production LOT handoff without a stock posting.
`VIA_WIP` posts output into the WIP Slot and issues that same LOT when the next
operation starts. Actual component consumption posts an ISSUE to the canonical
MES ledger and inserts the matching `MES.FVN_FinishedLotGenealogy` edge.
This supports multi-level trace because a manufactured subassembly LOT is
itself the finished LOT of its own production order and the component LOT of
its parent order.

The 20-character LOT builder has no order sequence component. Therefore only
one production order can exist for the same Site + Part + ProductionDate +
Shift + mapped Line + Department identity. The create procedure and filtered
unique index reject a second order with the same LOT identity; combine the
plan quantity into one plan line/order for that identity.

The PCTP production receipt lookup is switched to
`dbo.vFVN_MES_ProductionReceiptWorklist`; the production repository no longer
reads Bravo `vNhapTP`. The existing PCTP receipt service still performs the
physical receipt through the canonical stock movement service, posting
`PROD_RECEIPT` with reference type `NHAP_TP` into MES AVAILABLE stock. The
worklist derives received quantity from those MES ledger transactions and
current balance. The worklist exposes only completed FG production orders;
finished product is not pre-received into WIP, preventing double stock when
PCTP receives it.

Trace report: `MES.usp_FVN_ComponentLot_Trace` supports `UPSTREAM` (produced
LOT to its component LOTs, recursively) and `DOWNSTREAM` (component LOT to
all produced LOTs using it, recursively). Quantities shown are actual
genealogy allocations, not BOM planned quantities.

Important: migration 034 does not configure site-specific routes, part output
policies, line/department mappings, or WIP/FG slots automatically. These are
master-data decisions and must be configured before production execution.


### Multi-level manufactured components

The demand generator is level-aware for the immediate BOM: a child with an
active `FVN_ProductionPartPolicy` is identified as MAKE and its availability
is read from WIP/FG, while an unclassified child is BUY and reads PART.
MAKE lines cannot be posted through PART → WIP; actual use must be recorded
with `usp_FVN_ProductionMaterial_Consume`, which issues the exact child LOT
and writes the parent-to-child genealogy edge.

BOM demand generation remains one direct IFS Structure level per plan line.
A plan line is released only when exactly one effective routing revision and
one final operation are configured. The 20-character LOT format has no order
sequence; a second order with the same product/date/shift/line/department key
is rejected.
A manufactured child must have its own plan line/order and its own operation
execution before its LOT can be consumed by the parent. Automatic recursive
subassembly order scheduling is not inferred because each child may require a
different production line, shift, route and effective schedule. The genealogy
report itself traverses all recorded levels recursively.

## Migration 035 — per-product labels prepared at each process

Run `035_MES_PerUnitProcessLabels.sql` after migration 034. Each physical
product receives a unique MES `LabelCode`; the label references, but never
replaces, the existing 20-character production LOT. Labels are reserved for
the selected routing operation when production prepares that process. The
target quantity is the cumulative number of labels required for that LOT and
operation; increasing it creates only the additional labels.

Use `MES.usp_FVN_ProductionLabel_Prepare` before printing,
`MES.usp_FVN_ProductionLabel_Print` to authorize initial print/reprint,
`MES.usp_FVN_ProductionLabel_Apply` after scanning the label at the process,
and `MES.usp_FVN_ProductionLabel_Void` to cancel an unused label with a
mandatory reason. Applied labels cannot be voided. Reprints return the same
LabelCode and QR payload; they do not allocate another product identity.
Label reservations and print/apply/void events are audited independently of
actual production quantities and genealogy.

The WinForms print surface generates a real QR Code from the exact `QrPayload`
using the project's DevExpress barcode controls and prints one 75x50 mm label
per product. The process scan accepts either the scanned LabelCode or the full
`FVN2|LabelCode|LOT|OperationNo` QR payload.


## Migration 036 — production lifecycle workflow

Run `036_MES_ProductionLifecycleWorkflow.sql` after 035. It reuses
`dbo.FVN_sys_WorkflowTransitions` and the existing
`IWorkflowTransitionService`; it does not create a second workflow engine.
The three process codes are:

- `MES_PRODUCTION_PLAN`: 0 IMPORTED → 10 VALIDATED → 20 FIRM; cancellation = 900.
- `MES_PRODUCTION_ORDER`: 0 CREATED → 10 RELEASED → 20 RUNNING ↔ 30 PAUSED
  → 40 COMPLETED → 50 CLOSED; cancellation = 900.
- `MES_PRODUCTION_OPERATION`: 0 WAITING → 10 PREPARING → 20 READY
  → 30 IN_PROGRESS ↔ 40 PAUSED → 50 COMPLETED; cancellation before execution = 900.

The plan/order projections are kept aligned with existing legacy status writers.
Each production LOT gets an independent state row for every active routing step;
therefore one order may have different operations in different states. The
migration adds immutable transition history in
`MES.FVN_ProductionWorkflowEvent` and process execution evidence in
`MES.FVN_ProductionOperationEvent`. Query a plan/order/operation history with
`MES.usp_FVN_ProductionWorkflow_Timeline`.

The application boundary is:
`IProductionWorkflowService` → `IWorkflowTransitionService` →
`IProductionWorkflowRepository` → `MES.usp_FVN_ProductionWorkflow_Transition`.
The SQL procedure rechecks configured transitions and business guards inside
the state/audit transaction. Plan FIRM is guarded by the follow-up migration 038, which generates
component demand for every plan line in the same transaction as the FIRM transition. Order completion is blocked while any LOT has unfinished
routing operations; close is blocked while reserved/printed labels remain.
Operation READY requires prior operations complete and labels prepared.
Actual operation execution remains the source of production quantities and
automatically updates the operation workflow projection.

This migration is additive and does not post stock, consume material, issue
labels or receive finished goods. Those facts remain owned by the existing MES
production, label and canonical inventory procedures. Apply in a test database
first, then configure/verify the shared transition rows and exercise all three
workflow levels before production use.


## Migration 038 — automatic component demand on FIRM

Run `038_MES_FirmPlanAutoComponentDemand.sql` after migrations 033 and 036.
A production plan entering `FIRM` now generates one component-demand document
for each plan line from the effective IFS BOM and planned quantity. The
generation runs inside the plan status transaction: if BOM resolution fails
(missing or ambiguous effective alternative, or no usable component rows), the
FIRM transition is rolled back instead of leaving a firm plan without material
requirements.

The migration adds `MES.usp_FVN_GenerateComponentDemandV2`, an idempotent
entry point used by the plan trigger and the application. Repeated calls return
the existing demand ID rather than creating duplicates. The earlier manual
demand action can therefore be retained as a safe retry/reconciliation action;
it is no longer the normal production workflow. IFS remains a read-only BOM
source and all demand documents remain MES-owned.

Apply migrations 033, 036 and 038 in order on a test database. Then validate
both the successful FIRM transition and rollback behavior with a plan whose
IFS BOM is missing or ambiguous. Migration 038 has not been executed by the
application developer; database deployment and validation remain an operator
step.


## Migration 039 — trusted Document Runtime metadata

Run `039_MES_DocumentMetadataRegistry.sql` after migration 038. It creates
presentation metadata tables for document definitions, layouts, fields,
toolbar commands and configuration audit. These tables are not an executable
workflow or SQL-command registry.

The trusted C# `PCTP.Framework.Documents.DocumentRegistry` remains the
allow-list for module codes, schema-qualified read views, workflow codes,
command codes, permission codes and stored-procedure bindings. SQL metadata
may configure captions, field order, editor types, visibility and layout only.
The runtime must reject a SQL definition that does not exactly match the
registered module/view/workflow/command contract. Never execute SQL text,
procedure names or expressions supplied by metadata or by the client.

Migration 039 intentionally does not seed a document definition until the
actual production read views and command procedures have been verified against
the existing MES schema. It does not grant broad DML permissions; deployment
must assign only the least-privilege administration and runtime permissions
after reviewing the existing SEC/database-role model.


## Migration 046 — production orders require a FIRM plan

Run `046_MES_ProductionOrderRequiresFirmPlan.sql` after migrations 036 and 038.
The production execution service checks the selected plan line is FIRM before
creating an order. Migration 046 adds a SQL trigger on new production orders
as a second enforcement boundary, so direct SQL or another client cannot
create an order from an imported/validated/nonexistent plan line.

This trigger does not create orders, alter BOM snapshots or post inventory; it
only rejects an insert that is not linked to a FIRM plan line. The existing
`MES.usp_FVN_ProductionOrder_CreateFromPlan` remains the order creation path.


## Migration 047 — MES Production Flow Control Tower

Run `047_MES_ProductionFlowControlTower.sql` after 036, 038 and 046.
It adds the read-only `MES.PRODUCTION_FLOW` permission catalog entry, the
`MES.FVN_ProductionDepartmentRelation` configuration table and the
`MES.usp_FVN_ProductionFlow_Dashboard` read model.

The dashboard combines canonical plan, component-demand, production-order,
production-LOT, operation-workflow and latest workflow-event facts. It does
not update business status, issue inventory or execute transitions.

Grant `MES.PRODUCTION_FLOW / VIEW` and data scope deliberately:
- Site-level scope allows a site-wide read-only overview.
- Department-level scope limits the owner departments visible to the user.
- Component-department visibility is derived from the IFS BOM alternative
  snapshotted on each FIRM plan line's component-demand header.
- Additional upstream/downstream/shared visibility can be configured in
  `MES.FVN_ProductionDepartmentRelation` using owner and related product PartNo.
- A related department row is marked as read-only context in the dashboard.
The form's task-navigation buttons are independently enabled only when the
user has the corresponding workflow VIEW permission; the destination service
continues to enforce action permissions and data scope.

Configure department/product dependencies using actual site, department and
PartNo values from the plant. Do not copy the illustrative INSERT in the
migration without replacing its sample values. After applying the migration,
assign `MES.PRODUCTION_FLOW / VIEW` and Site/Department scopes in the existing
security administration screen.


## Migration 048 — require fulfilled component demand before order creation

Run `048_MES_ProductionOrderRequiresFulfilledComponents.sql` after 047.
The production execution service gives an early validation message; the SQL
trigger is the final guard and rejects an order insert if the FIRM plan line has
no active component-demand header or any component line still has
`NetRequiredQty > IssuedQty`. It does not post inventory or change the demand;
the existing PART → WIP issue workflow must fulfill it first.


## Migration 049 — Control Tower BOM visibility and change-version polling

Run `049_MES_ProductionFlowChangeVersionAndBomVisibility.sql` after 047.
This is intentionally an ALTER migration: it replaces the dashboard procedure
for databases where 047 is already registered, removes the invalid outer-alias
reference from the PlanFlow CTE, and derives upstream department visibility
from effective IFS BOM rows without requiring a ComponentDemandHeader.

It also creates `MES.FVN_ProductionFlowChangeVersion` and change triggers for
plan, plan-line, component demand/header lines, production order, LOT,
operation workflow and workflow events. The desktop client polls only this
single version value every five seconds and reloads the dashboard projection
only when the value changes. This is database-backed cross-machine signaling;
it is not a push channel. It intentionally avoids per-client full stored
procedure refreshes on every timer tick.

DB57 verification after applying 049:

```sql
SELECT ChangeVersion, ChangedAtUtc
FROM MES.FVN_ProductionFlowChangeVersion
WHERE ChangeVersionId=1;

EXEC MES.usp_FVN_ProductionFlow_Dashboard
    @SiteCode = N'<SITE>',
    @FromDate = NULL,
    @ToDate = NULL,
    @DepartmentScopeXml = N'<Scopes><Department>*</Department></Scopes>';
```

Use a real Site and a least-privilege department scope when verifying access.
Do not use the wildcard in production role tests.


## Migration 050 — Component Demand Document views and metadata

Run `050_MES_ComponentDemandDocumentViewsAndMetadata.sql` after 049 and 039. It creates read-only Component Demand header/detail views and seeds approved presentation metadata for `COMPONENT_DEMAND`. Before running 050, verify all five metadata tables created by 039 exist. If migration 039 is already recorded but one or more tables are missing, rerun `039_MES_DocumentMetadataRegistry.sql`; the repair-safe script recreates missing tables without duplicating the migration ledger row. Migration 050 does not grant arbitrary SQL execution rights or replace the C# Trusted Registry.

## Migration 051 — Document Designer (metadata write path)

Run `051_MES_DocumentDesignerMetadataWrite.sql` after 050. It adds the RBAC function `ADMIN.DOCUMENT_DESIGNER` (VIEW = open/read/audit, EDIT = save presentation, APPROVE = declare a code-registered document or complete missing rows) and three procedures: `MES.usp_FVN_DocumentMetadata_Save`, `_Provision`, `_ListAudit`. Every procedure re-checks the actor's permission in SQL through `MES.fn_FVN_DocumentDesigner_HasAction` (role grants + user overrides), so hiding a button is never the control. No role is granted automatically: grant the function in the security administration screen first.

`Save` is update-only (caption, sequence, width, display format, visibility), uses `ConfigVersion` optimistic concurrency under `UPDLOCK, HOLDLOCK`, requires every field to be a real column of the registered view and writes before/after JSON to `MES.FVN_DocumentConfigAudit`. It cannot add fields/commands/layouts or change editor, read-only, required, lookup, status restriction, view or workflow. `Provision` only accepts `MES.vw_FVN_*` views that exist, seeds fields read-only and never overwrites existing rows. The C# registry remains the allow-list: a mismatch still disables the document at startup.


## Migration 053 — PCTP UI Designer / Trusted Registry enforcement

Run `053_MES_UiDesignerTrustedRegistryOnly.sql` after 051 and, if already applied, 052. Migration 052 introduced a SQL-created screen declaration route; that route is retired because SQL metadata must not expand the C# Trusted Registry. Migration 053 quarantines module codes created through that route, removes its create/list-view/list-function procedures and declaration table, and changes menu metadata to reference only the existing seeded `MES.FVN_DocumentDefinition` catalogue. It adds `MES.usp_FVN_UiScreenMenu_List` and `MES.usp_FVN_UiScreenMenu_Save` for presentation-only menu placement. It does not register new screens or authorize arbitrary views/procedures/workflows.

## Migration 054 — menu configuration concurrency

Run `054_MES_UiDesignerMenuConcurrency.sql` after 053. It replaces the menu-save procedure with optimistic concurrency on `FVN_DocumentDefinition.ConfigVersion`, under `UPDLOCK, HOLDLOCK`. A stale designer receives SQL error 55131, which the C# menu store maps to `DocumentConfigConflictException`; changed menu metadata increments the shared configuration version and writes before/after audit. The migration changes presentation-only menu columns and cannot expand the Trusted Registry. Apply on DB57 after 053, then test with two designer sessions: save from the first, and verify the second must reload before saving.


## Migration 055 — shell runtime menu configuration

Run `055_MES_UiMenuRuntimeList.sql` after 054. It adds the read-only `MES.usp_FVN_UiScreenMenu_Runtime` procedure used by the desktop shell. It returns only configured menu placement and visibility for active, non-quarantined definitions. The C# `DocumentMenuProvider` applies a second allow-list check against registered modules and each screen's VIEW permission; SQL cannot create a shell item or supply an event handler. If the procedure is unavailable or the query fails, the shell keeps its standard navigation. After applying 055 on DB57, sign in with users who have and do not have the relevant screen VIEW permission, then verify menu visibility, group and sequence.

## UI Layout Designer (Bravo style) - migrations 056-058

| Version | File | Contents |
|---|---|---|
| 056 | 056_MES_UiLayoutDesigner.sql | Approved data sources (`MES.FVN_UiDataSource`), structured layouts (`FVN_UiScreen`, `FVN_UiScreenColumn`, `FVN_UiScreenChild`, `FVN_UiScreenFilter`), audit, procedures (`usp_FVN_UiDataSource_*`, `usp_FVN_UiScreen_Create/Load/Save`), seed screen `COMPONENT_PO` (Phiếu đặt hàng linh kiện) |
| 057 | 057_MES_UiScreenCatalog.sql | `usp_FVN_UiScreen_List`: approved screens the actor may open (drives the shell menu only) |
| 058 | 058_MES_UiScreenAuditList.sql | `usp_FVN_UiScreen_ListAudit`: read-only change history for the designer "LỊCH SỬ" button |

Run in order after 055, in FVN_PCTP. Rules: a layout names only columns of an approved `MES.vw_FVN_*` view (re-validated against `sys.columns` on every save); the permission that guards reading a source belongs to the source row and is set by APPROVE; the Site column is mandatory; quick filters are column + operator + (closed token list | typed literal); there is no SQL text, expression, procedure, DLL or class name in any layout table. Layout screens are read-only; commands stay registered in C#.

After applying on DB57: sign in with a user holding `WAREHOUSE.COMPONENT_PO` VIEW and a SITE scope, open Kho → Phiếu đặt hàng linh kiện, check the quick filters, the two child tabs and the grouping by status; then with a user holding `ADMIN.DOCUMENT_DESIGNER` EDIT right-click → Khai báo layout, change a caption/width, save, open from a second session to see the conflict message, and check LỊCH SỬ.

## UI Menu Designer (Bravo "Tùy chọn các mục trình đơn") - migration 059

| Version | File | Contents |
|---|---|---|
| 059 | 059_MES_UiMenuProfiles.sql | `MES.FVN_UiMenuProfile`, `FVN_UiMenuProfileRole`, `FVN_UiMenuNode`; procedures `usp_FVN_UiMenuProfile_List/ListRoles/Load/Create/Save/Runtime`; seed profile `DEFAULT` (empty = standard shell menu) |

Run after 058, in FVN_PCTP. A profile is a tree (max 3 levels, 300 nodes) of GROUP and ITEM nodes. An ITEM stores only `ItemKey`, the Name of a menu item that already exists in the C# shell (or of a dynamic UI screen item). The shell resolves keys against the items it really has, drops unknown keys and empty groups, and never makes visible an item that RBAC hid, so the menu cannot gain a screen, command or permission from SQL. A profile may be assigned to roles (a role belongs to one profile); a user with no matching role gets `DEFAULT`. VIEW on `ADMIN.DOCUMENT_DESIGNER` opens the designer, EDIT saves or creates a profile; `usp_FVN_UiMenuProfile_Runtime` needs only an active signed-in user. History is in `MES.FVN_UiScreenAudit` with ScreenCode `MENU:<ProfileCode>` (read with `usp_FVN_UiScreen_ListAudit`).

After applying: Quản trị hệ thống -> Thiết kế menu, drag items into groups, Lưu, restart the app and sign in; then assign a profile to a role and check a user of that role sees it while another user still sees DEFAULT / the standard menu.

## UI Menu Designer - priority, delete profile, full catalogue - migration 060

| Version | File | Contents |
|---|---|---|
| 060 | 060_MES_UiMenuProfileOrderDelete.sql | `FVN_UiMenuProfile.ProfileOrder` (1-9999, default 100); `usp_FVN_UiMenuProfile_SetOrder`, `usp_FVN_UiMenuProfile_Delete`, `usp_FVN_UiMenuProfile_ListScreens`; `List`, `Load`, `Runtime` re-created |
| 061 | 061_MES_ComponentPackSpecAndQrLabels.sql | `MES.FVN_ComponentPackSpec`; `usp_FVN_ComponentPackSpec_Upsert`; `usp_FVN_ComponentPO_Release` re-created (one QR LOT per pack, stops listing parts without an active pack spec); `usp_FVN_ComponentPO_LabelData`, `usp_FVN_ComponentPO_LabelLog` |
| 062 | 062_MES_ComponentReceiptIdempotencyAndLabelLog.sql | `usp_FVN_ComponentReceipt_Post` re-created: replay of an already-posted IdempotencyKey (same site/QR/quantity) returns the original document instead of failing, same key with different content -> 53233; `usp_FVN_ComponentPO_LabelLog` re-created: INITIAL_PRINT logged once per LOT, serialized per PO |
| 063 | 063_MES_ComponentPalletLabels.sql | Pallet labels from `MaxCloseQty`: `FVN_ComponentPallet` (+ `FVN_ComponentLot.ComponentPalletId`, `FVN_ComponentPalletLabelHistory`), `usp_FVN_ComponentPO_PalletBuild / PalletData / PalletLabelLog`, `usp_FVN_ComponentPallet_Lots` (QR `FVN2\|<PalletNo>`); REPRINT allowed for CLOSED PO |
| 064 | 064_MES_ComponentPackSpecImportBravo.sql | `usp_FVN_ComponentPackSpec_ImportBravo`: loads `FVN_ComponentPackSpec` from Bravo `dbo.B20ItemQuyCach` (CustomerCode→SupplierCode, ItemCode→PartNo, Quantity→PackQty, MaxCloseQty, IsActive; IsGroup rows skipped), dry-run by default, lists rows it cannot load with the reason |

Run after 059, in FVN_PCTP, **before** deploying the matching build (the new designer reads `ProfileOrder`). A user whose roles sit in several profiles gets the profile with the smallest `ProfileOrder` (ties: `ProfileCode`). Delete removes the profile, its nodes and role links (roles fall back to `DEFAULT`); a JSON copy stays in `MES.FVN_UiScreenAudit` (`MENU:<ProfileCode>`, action `DELETE`). `ListScreens` lists every active approved UI screen for the designer's left list, whatever the designer may open; the shell still creates a screen item only for users who may open it.

After applying: open Thiết kế menu, change a profile and press Lưu, close the dialog and check the menu changes without restarting; give two profiles to one user through two roles, set different Ưu tiên and check the smaller one wins after restart; delete a test profile and check its role now gets DEFAULT; sign in as a designer without VIEW on some screen source and check that screen is still in the left list.

### Menu migrations 059/060 - schema drift (Msg 207 on DisplayName / NodeId / ParentNodeId)

Cause: a table named `MES.FVN_UiMenuProfile`, `FVN_UiMenuProfileRole` or `FVN_UiMenuNode` already existed with other columns, and `CREATE TABLE ... IF OBJECT_ID IS NULL` kept it. Fix: re-run `059_MES_UiMenuProfiles.sql` (it now renames the three tables with their constraints and indexes to `*_Legacy_<UTC time>` and re-creates them; no data is deleted, nothing is dynamic SQL), then run `060_MES_UiMenuProfileOrderDelete.sql`. 060 now stops with error 60004 and skips its remaining batches when the structure is still wrong. Menu profiles stored in the legacy tables must be re-entered in the designer (or copied from `*_Legacy_*` by hand).

### Migration 067 - IFS PRODUCTION_LINE sync and production line setup

Apply after 066, in FVN_PCTP. Adds `IFS.FVN_ProductionLine` (copy of IFSAPP.PRODUCTION_LINE, key SiteCode = CONTRACT + ProductionLineCode), the `PRODUCTION_LINE` entity in the selective IFS sync, `MES.vFVN_ProductionLineSetup` and `MES.usp_FVN_ProductionLotCodeMap_Save`.
After applying: run Đồng bộ dữ liệu IFS with PRODUCTION_LINE ticked, then Sản xuất -> Khai báo chuyền sản xuất theo Site to give each IFS line its 3-character LOT line code and 4-character department code (this is what the plan upload screen lists). Typed columns are read from the IFS payload by column name (DESCRIPTION, CALENDAR_ID, TAKT_*, DAILY_OPERATING_MINUTES, ...); if a name differs in your IFS version the typed column stays NULL but the full row is kept in `SourcePayloadJson`.


### Migration 068 - IFS SITE / WORK_CENTER sync and Site-Department-Line link

Apply after 067, in FVN_PCTP. Adds `IFS.FVN_Site` / `IFS.FVN_WorkCenter` (copies of IFSAPP.SITE / IFSAPP.WORK_CENTER), the `SITE` and `WORK_CENTER` entities in the selective IFS sync (own apply procedure `IFS.usp_ApplySiteWorkCenterBatch`; `IFS.usp_ApplySyncBatch` and the `PRODUCTION_LINE` entity from 067 are untouched), `dbo.FVN_ProductionDepartment.WorkCenterNo` and `MES.usp_FVN_SiteDepartmentLine_Link` / `_Unlink`. Sync never creates lines, departments or links by itself.


### Migration 069 - IFS sync runtime SelectedEntities compatibility

Apply after 068 in `FVN_PCTP`. Fixes the schema mismatch between the current application runtime (which uses `IFS.SyncBatch` / `IFS.SyncStageRow`) and migration 037 (which added `SelectedEntities` to `IFS.FVN_SyncBatch`). Adds `SelectedEntities`, `SiteRows`, and `WorkCenterRows` to the runtime batch table and permits the `SITE` / `WORK_CENTER` staging entity names. It is idempotent and does not rename or delete existing sync data.


### Migration 075 - IFS Site / Production Line mapping consistency

Apply after 067 and 068 in `FVN_PCTP`. Rebuilds `MES.vFVN_ProductionLineSetup` so the setup UI shows IFS Site name/presence, PCTP Site activation, all IFS production lines (including unmapped), and existing stale mappings. Adds SQL-side checks to `MES.usp_FVN_ProductionLotCodeMap_Save` and `MES.usp_FVN_ProductionPlan_ImportRow`: IFS Site must be present, IFS line must be active for the same Site, and the MES mapping must be active for the composite key `(SiteCode, PlanProductionLineCode)`. The matching C# build uses IFS descriptions in the upload line selector and disables mapping edits unless the user has `MES.PRODUCTION_LINE_SETUP / CREATE`.

Do not drop similarly named objects: `IFS.FVN_ProductionLine` is the IFS mirror; `dbo.FVN_ProductionLine` is the 3-character LOT-line master; `MES.FVN_ProductionLotCodeMap` is the bridge. `IFS.FVN_Site` is the IFS mirror while `dbo.FVN_PCTPSite` is the PCTP allow-list. They are separate responsibilities, not duplicate tables. Optional stale-map preview/deactivation is in `SQL/FVN_PCTP/05_MES/Diagnostics/ProductionLineMappingInventoryAndCleanup.sql` (read-only by default).

### Migration 076 - Site / Line / Department master data unification

Apply after 067, 068 and 075 in `FVN_PCTP`. Nothing is dropped or merged: `IFS.FVN_Site`, `IFS.FVN_ProductionLine` and `IFS.FVN_WorkCenter` are IFS mirrors (source of truth for names and IFS lines); `dbo.FVN_PCTPSite` is the PCTP allow-list (activation); `dbo.FVN_ProductionLine` / `dbo.FVN_ProductionDepartment` are the LOT line / department masters; `MES.FVN_ProductionLotCodeMap` is the bridge. 076 fills empty `dbo.FVN_PCTPSite.SiteName` from IFS, adds `dbo.vFVN_Site`, adds the missing link `FK_FVN_ProductionLotCodeMap_IfsLine` (`NOCHECK`, so legacy rows stay readable), adds `MES.vw_FVN_MasterDataConsistency` (every remaining disagreement, one row each) and `MES.usp_FVN_MasterData_Reconcile` (preview by default; `@Apply = 1` only creates missing LOT line / department rows implied by active mappings; `@DeactivateStaleMappings = 1` deactivates mappings whose IFS line is gone; never deletes). Run `SELECT * FROM MES.vw_FVN_MasterDataConsistency;` first and review it before using `@Apply`.

### Migration 077 - Work Center / Department / IFS line consistency and Site management

Apply after 076 in `FVN_PCTP`. IFS is the source of truth for the production line of a work center (`IFS.FVN_WorkCenter.IfsProductionLine`); `MES.FVN_ProductionLotCodeMap` maps that IFS line to a LOT line + department. 077 makes the two agree: `MES.vw_FVN_MasterDataConsistency` gains `MAP_DEPT_WORKCENTER_IFS_LINE_MISMATCH` (ERROR) and `DEPT_WORKCENTER_NO_IFS_LINE` (INFO); `MES.vw_FVN_LotCodeMapIntegrity` gains `WORKCENTER_IFS_LINE_MISMATCH`; `MES.usp_FVN_SiteDepartmentLine_Link` refuses a work center whose IFS line differs from an active mapping of the department (error 57700); trigger `MES.trg_FVN_ProductionLotCodeMap_WorkCenterLine` refuses the opposite direction, an active mapping whose department already holds a work center of another IFS line (error 57701). Only rows being inserted / updated are checked; legacy rows stay readable and are listed by the view. Site management: `MES.FVN_PCTPSiteAudit`, `MES.usp_FVN_PCTPSite_Save` (allow / enable / disable / rename; a site can be turned on only when `IFS.FVN_Site` has it, the name comes from IFS) and the SEC function `MES.SITE_SETUP` (grant VIEW / EDIT to the administrators). Menus: **Khai báo Site PCTP** and **Liên kết Work Center IFS ↔ Bộ phận** under *Sản xuất MES*. Run `SELECT * FROM MES.vw_FVN_MasterDataConsistency;` after applying and fix the ERROR rows by hand.

### Migration 078 - Work Center link: department / LOT line codes derived from IFS

Apply after 077 in `FVN_PCTP`. The link dialog no longer asks to type codes or names. Department code (4 chars) = IFS `WorkCenterNo` left-padded with `0` (`19A` -> `019A`); a work center number longer than 4 characters or with characters outside A-Z / 0-9 (for example `1100E`) must still be typed. LOT line code (3 chars) is generated from the IFS production line code by `MES.usp_FVN_LotLineCode_Resolve` (existing LOT line of that IFS line first, otherwise the first 3 letters/digits, with a number replacing the tail on a clash inside the Site) and stored in the new `dbo.FVN_ProductionLine.IfsProductionLineCode` (filtered unique per Site; backfilled from active `MES.FVN_ProductionLotCodeMap` rows that point to one IFS line). Names come from IFS (department = work center description, line = IFS production line description). `MES.usp_FVN_SiteDepartmentLine_Link` keeps its old parameters (now optional) and gains `@IfsProductionLine`; old callers still work. `MES.vw_FVN_WorkCenterLinkCandidates` suggests the padded department code.

### Migration 079 - 5-character line code (reference) <-> 3-character LOT line code

Apply after 078 in `FVN_PCTP`, then optionally `079b_MES_LineCodeCrossRefSeed.sql` (the 140 codes in use today: 84 VN2W, 56 VN4W, with their generated 3-character code; review the 3-character column first). The LOT keeps the 3-character `dbo.FVN_ProductionLine.LineCode`; the 5-character code is only a reference shown beside it. Adds `MES.FVN_LineCodeSitePrefix` (VN2W -> V, VN4W -> 4), `MES.FVN_LineCodeCrossRef` (both codes unique per Site, optional IFS line), `MES.vw_FVN_LineCodeCrossRef` and `MES.usp_FVN_LineCodeCrossRef_Generate` (`@Preview = 1` writes nothing). 5-character standard: prefix + family (2-3 letters) + sequence for numbered machines (`4DC01`, `VSK10`, `4NFP1`), or prefix + 4 characters for a single machine (`VPRDR`). 3-character code: 2 family letters + base-36 sequence (`SK01` -> `SK1`, `SK10` -> `SKA`), or the first free of body characters 123 / 124 / 134 / 234, or typed by hand. `MES.usp_FVN_LotLineCode_Resolve` consults the cross reference first, so linking a work center to an IFS line uses the cross-referenced 3-character code. Menu: **Mã chuyền 5 ký tự <-> 3 ký tự (LOT)** under *Sản xuất MES*.

### Migration 080 - Work center ↔ 4-character department cross reference; manual maintenance of both cross references

Apply after 079 in `FVN_PCTP` (run with `sqlcmd -b -I` so a failed prerequisite stops the script). IFS work center numbers run up to 5 characters (`1100E`, `19A`) while the LOT department code is 4. `MES.FVN_DepartmentCodeCrossRef` maps `(SiteCode, WorkCenterNo)` <-> `(SiteCode, DepartmentCode)`, both unique; existing links in `dbo.FVN_ProductionDepartment` are copied in. `MES.usp_FVN_DepartmentCodeCrossRef_Generate` (`@Preview = 1` writes nothing): 1-4 characters are left-padded with `0` (`19A` -> `019A`), 5 characters keep the suffix (`1100E` -> `110E`, then other combinations until a free one), anything else is typed by hand. When IFS adds new records the codes can be added or edited by hand with `MES.usp_FVN_LineCodeCrossRef_Save / _Delete` and `MES.usp_FVN_DepartmentCodeCrossRef_Save / _Delete`; a 3/4-character code already defined in PCTP cannot be changed or deleted from there. `MES.usp_FVN_SiteDepartmentLine_Link` consults the work center cross reference first and registers the row when it is missing. Written without `CREATE OR ALTER`. Menus: **Mã chuyền 5 ký tự <-> 3 ký tự (LOT)** gains Thêm tay / Sửa / Xóa; new **Work Center IFS <-> mã bộ phận 4 ký tự (LOT)** under *Sản xuất MES*.

### Migration 081 - Strict master data chain (every LOT code is picked from a list)

Apply after 080 in `FVN_PCTP` (`sqlcmd -b -I`). Declaration order, each step only picks what the previous steps declared: **① Work Center IFS <-> mã bộ phận 4 ký tự** (`MES.FVN_DepartmentCodeCrossRef`) -> **② Mã chuyền 5 ký tự <-> 3 ký tự** (`MES.FVN_LineCodeCrossRef`) -> **③ Liên kết Work Center** (creates / ties `dbo.FVN_ProductionLine` and `dbo.FVN_ProductionDepartment`) -> **④ Khai báo chuyền sản xuất** (`MES.FVN_ProductionLotCodeMap`). New views `MES.vw_FVN_WorkCenterCodeStatus` and `MES.vw_FVN_IfsLineCodeStatus` list EVERY synchronized IFS work center / active line with `CodeStatus` NO_CODE / HAS_CODE, so screens ① and ② are no longer empty until someone types a row. `MES.usp_FVN_SiteDepartmentLine_Link` takes the department code only from ① (57822) and the LOT line code only from ② or the LOT line already tied to the IFS line (57823 / 57824); it no longer pads, generates or registers codes silently. `MES.usp_FVN_ProductionLotCodeMap_Save` no longer inserts master rows: the LOT line must already belong to the IFS line (57820) and the department must be linked to a work center of that LOT line (57821). Screen ④ therefore only offers combo boxes, and its dialog opens ①, ② or ③ when the list is empty. Menu captions are numbered ① - ④ in that order.

### Migration 083 - Slot kho ↔ MES Location (IFS) and PART / WIP area mapping

Apply after 082 in `FVN_PCTP` (`sqlcmd -b -I`). Component receiving (`Kiểm kê hàng về`), stock lookup and Part -> WIP issue only see a slot that has an active area in `dbo.FVN_InventoryAreaSlot` (PART / WIP) AND a primary active `dbo.FVN_SlotMesLocation` pointing to an active `MES.FVN_IfsInventoryLocation`; no screen wrote those two tables, so a Site like VN2W reported "chưa có Slot PART hoạt động được map sang MES Location". New view `MES.vw_FVN_SlotMesLocationStatus` (MapStatus READY / NO_AREA / NO_LOCATION / LOCATION_INACTIVE), procedures `MES.usp_FVN_SlotMesLocation_Assign` / `_Clear` (57833-57839), function `WAREHOUSE.SLOT_MES_LOCATION` (VIEW / EDIT by Site; SYSTEM_ADMIN and the holders of `MES.SITE_DEPARTMENT_LINE` VIEW / EDIT keep access). UI: menu `Linh kiện PART > Map Slot kho ↔ MES Location (IFS)` and a "Map Slot ↔ Location…" button on the receiving screen when the Site has no PART slot. Prerequisites: warehouses / racks / slots exist, and IFS inventory locations are synchronized into `MES.FVN_IfsInventoryLocation`.


### Migration 084 - IFS INVENTORY_LOCATION sync

Apply after 083 in `FVN_PCTP` (`sqlcmd -b -I`) and BEFORE deploying the matching application build (the sync form reads `IFS.FVN_SyncBatch.InventoryLocationRows`). Adds the sync entity `INVENTORY_LOCATION` (`IFSAPP.INVENTORY_LOCATION` -> `MES.FVN_IfsInventoryLocation`) with its own apply procedure `IFS.usp_ApplyInventoryLocationBatch` (runs after `IFS.usp_ApplySyncBatch`; selecting INVENTORY_LOCATION automatically includes WAREHOUSE). This is the list the Map Slot screen (083) selects from. `MES.FVN_IfsWarehouse` stays a reference list: the physical Kho / Rack / Slot (`dbo.FVN_Warehouse / FVN_Rack / FVN_Slot`) are still created in the warehouse management screens. `SyncBatchId` on the MES.* mirrors stays NULL on purpose (027).

### Migration 085 - IFS warehouse ↔ dbo.FVN_Warehouse map, warehouse-aware slot map, IFS Map Center

Apply after 084 in `FVN_PCTP` (`sqlcmd -b -I`) BEFORE deploying the matching application build. Warehouses follow the same pattern as Site / Work Center / Production Line: IFS mirror (`MES.FVN_IfsWarehouse`, `MES.FVN_IfsInventoryLocation`) → PCTP master (`dbo.FVN_Warehouse` / `FVN_Rack` / `FVN_Slot`). `dbo.FVN_Warehouse.IfsWarehouseCode` (FK to `MES.FVN_IfsWarehouse` of the same Site, one active PCTP warehouse per IFS warehouse); Rack and Slot already carry `SiteCode` through their warehouse, so they inherit Site and IFS warehouse from it. New: `MES.vw_FVN_WarehouseIfsMapStatus` (MAPPED / NO_IFS_MAP / IFS_ONLY / IFS_INACTIVE), `MES.usp_FVN_Warehouse_MapIfs` (57854-57860), `MES.usp_FVN_Warehouse_CreateFromIfs` (`@Preview = 1` by default, never touches Rack / Slot), `MES.usp_FVN_SlotMesLocation_Assign` now refuses (57851) a Location whose IFS warehouse differs from the one mapped to the slot's warehouse (slots of an unmapped warehouse keep working; `MES.vw_FVN_SlotMesLocationStatus` gains trailing `WarehouseIfsCode` / `WarehouseMapStatus`), `MES.vw_FVN_IfsMapHub` (Total / Mapped / Pending per Site and stage SITE, WORK_CENTER, PRODUCTION_LINE, WAREHOUSE, LOCATION, SLOT) and functions `WAREHOUSE.WAREHOUSE_IFS_MAP` / `MES.IFS_MAP_CENTER` (granted to SYSTEM_ADMIN and carried from `MES.SITE_DEPARTMENT_LINE`). Application: menu group **Đồng bộ & Map IFS** (hub, IFS sync, Site, ① - ④, ⑤ Map Kho, ⑥ Map Slot), `FormIfsMapCenter`, `FormWarehouseIfsMap`. The Site of the warehouse screens now comes from the logged-in user's SITE data scope (`ActiveSiteStore`) when `App.config` `PctpSiteCode` is empty; the setting stays as an override.

### Migration 086 - IFS Location per Kho (IFS has no Rack / Slot)

Apply after 085 in `FVN_PCTP` (`sqlcmd -b -I`) BEFORE deploying the matching application build. IFS only knows **Site -> Warehouse -> Location**; Rack and Slot exist only in MES (`dbo.FVN_Warehouse` -> `FVN_Rack` -> `FVN_Slot`). 083 asked for an IFS Location per Slot, which mixed both layers. From 086: `dbo.FVN_Warehouse.IfsWarehouseCode` (085) maps the Kho to its IFS warehouse and the new `dbo.FVN_Warehouse.IfsLocationNo` picks the ONE IFS Location (of that IFS warehouse) used by every Slot of the Kho. A Slot only gets its area (PART / WIP); its `dbo.FVN_SlotMesLocation` row is a derived projection of the Kho Location (same table, so receiving, stock lookup, Part -> WIP and the posting adapters read exactly what they read before). Adds `MES.usp_FVN_Warehouse_SetLocation` / `_SyncSlotLocations`, changes `_MapIfs`, `usp_FVN_SlotMesLocation_Assign` (area only; a `@LocationNo` other than the Kho Location is refused, 57877) and `_Clear` (removes the area only), adds trigger `dbo.TR_FVN_Slot_InheritWarehouseLocation` (new Slot inherits the Kho Location) and extends `vw_FVN_WarehouseIfsMapStatus` / `vw_FVN_SlotMesLocationStatus` (trailing columns) / `vw_FVN_IfsMapHub` (LOCATION stage counts Kho, not Slots). Backfill: a Kho already mapped to an IFS warehouse whose active Slots all point to one Location of that warehouse gets that Location; a Kho whose Slots point to several Locations is left untouched (still READY, flagged `SLOT_LEVEL_LEGACY` / `NO_WH_LOCATION`) until a Location is chosen for the Kho in **Map Kho PCTP <-> Kho IFS + Location IFS**. Nothing is deleted; no stock, Rack or Slot row changes. A Rack moved to another Kho needs "Đồng bộ lại Slot" (or choosing the Location again) because only Slot inserts are handled by the trigger.

### Migration 087 / 088 - Finished-goods shipping tower (kho thành phẩm)

Apply 087 (`SQL/FVN_PCTP/08_Security/087_MES_FgShippingTowerPermission.sql`, adds view-only `SHIPPING.FG_TOWER`, carries forward `SHIPPING.DISPATCH` VIEW roles / Site scopes) then 088 (`dbo.FVN_sys_WorkflowStatusLabels` + `HANG_CHO_GIAO` transitions seed, read-only `MES.usp_FVN_FgFlow_Grid` / `_Summary`) in `FVN_PCTP`. Screens: `FormMesFgControlTower` (6 stages) and `FormMesFgFlowConsole` (flow map + Active Context), both read-only; XUẤT GIAO reopens the existing delivery forms. FG stock = slots with `FVN_InventoryAreaSlot.AreaCode = 'FG'`. Day boundary for night shift: appSettings `FgFlowDayStartHour` (default 6). Nothing is written.

### Migration 090 - Supplier and Customer cards in the IFS map center

Apply after 089 in `FVN_PCTP` (read-only view, nothing is changed). Supplier and customer are global in IFS (no Site), so they are not in `MES.vw_FVN_IfsMapHub`. `MES.vw_FVN_IfsMasterMapHub` returns stages `SUPPLIER` (Mapped = supplier has a `SupplierId5` LOT token) and `CUSTOMER` (Mapped = active `MES.FVN_CustomerMap` row with a delivery profile that still exists in IFS; Pending = active map rows without a profile or no longer in IFS) with the same Total / Mapped / Pending contract. Application: cards **07 NHÀ CUNG CẤP** and **08 KHÁCH HÀNG** in `FormIfsMapCenter` (not filtered by Site) and the new `FormCustomerIfsMap` (declare / change / deactivate a customer map through `MES.usp_FVN_CustomerMap_Save`, permission `MES.IFS_MAP_CENTER` VIEW / EDIT).

### Working Site (no Site prompt when the application opens)

The application no longer asks for a Site at startup. `ActiveSiteStore` is seeded from the account's SITE data scope (one Site = used automatically; several Sites = the account's last working Site stored per user in `%LocalAppData%\PCTP\site-preference.txt`, only if still permitted). Background loads at startup (home dashboard) run inside `ActiveSiteStore.NoPrompt()` and show "chọn Site ở thanh trạng thái" instead of a dialog; the Site button on the status bar changes the working Site and reloads the Site-scoped home numbers. A function that really needs Site data and has none still asks once (`ResolveSiteOnDemand`).

### Migration 091 (rev 2) - Site access is granted in the permission screen, once, for every function

Apply in `FVN_PCTP` after the security migrations. Re-running the file upgrades rev 1 objects in place. **Read the last result set (pre-flight) before deploying the application build**: an account that was restricted by its own function-wide SITE rows while its role grants ALL / more Sites will widen, because from this build an account's function-wide SITE rows are *added* to its roles' Sites (deny always wins). Fix such accounts with `SEC.usp_Admin_SetSiteAccess @Mode = 'REVOKE'`.

- Effective Sites of an account = own function-wide SITE rows + active roles' function-wide SITE / ALL rows - denies (`SEC.fn_SiteAccess`).
- `SEC.usp_Admin_SetSiteAccess @TargetType ROLE|USER, @TargetId, @SiteCode, @Mode GRANT|REVOKE|INHERIT, @ActorUserId`. REVOKE writes an explicit deny only when the Site would otherwise stay granted (ALL scope, or role for an account); GRANT fails and rolls back when a role deny still blocks the Site.
- Function-specific scope rows stay exceptions (they are counted as `FunctionExceptions`). A function-specific account policy is still the complete allow-list of that function.
- Application: `FormSecurityAdministration` tabs "Site được phép (mọi chức năng)" (role and account) are the only place Sites are granted. `AppSettingsSiteContext.SiteCode` re-validates the working Site against the session (`UserSession.CanWorkInSite`) on every use.

### Migration 092 - customer setup per Site; Site per document (application)

- `MES.FVN_CustomerMap` is keyed `(SiteCode, CustomerNo)`. IFS customers stay company-wide; each Site declares the customers it delivers to, their display name and delivery profile (a profile is unique per Site). 089 rows are copied to every active Site, so nothing changes on the day of the migration. Apply after 089 and 091; re-runnable. Deploy the application build of the same commit (`GetCustomerSetup(site)`, `SaveCustomerMap(site, ...)`, `GetCustomers(site)`).
- `ActiveSiteStore.UseSite(site, functionCode)`: Site BY DOCUMENT. Inside the using (same thread) every repository and every `AuthorizationGuard` call that goes through `ISiteContext` works in that Site; entry is refused unless the account has VIEW on the function and a SITE scope for that Site. Background threads re-open the scope with `CaptureScope()`. `FormHangChoGiao` lists pending shipping of every permitted Site and cancels a row inside the row's Site.

### Migration 095 - delivered LOT ↔ MES.FVN_MaterialLot (truy xuất từ dòng đã giao tới LOT linh kiện)

Apply after 094, BEFORE the matching application build. `FVN_LUUPHIEUGIAOHANG.MaterialLotId` is the key of a FINISHED-GOODS lot in `MES.FVN_MaterialLot` (LotType RAW / WIP / FG / PACK; genealogy in `MES.FVN_FinishedLotGenealogy`), so it is not a "component lot" column. It was never filled, and a single column cannot describe a merged row (`LOT` = `LOT1-SL1,LOT2-SL2`). New `dbo.FVN_LUUPHIEUGIAOHANG_Lot` (one row per LOT of a delivery row), `MES.usp_FVN_DeliveryLot_Resolve` (same parsing as `LotCodeHelper.ParseCompositeLotTolerant`; 20 character key, else 13 character legacy key; a lot is linked only when exactly one MES lot matches, otherwise NOT_FOUND / AMBIGUOUS / NO_PART / BAD_TOKEN and `MaterialLotId` stays NULL), `MES.vw_FVN_DeliveredLot`, and a back-fill of existing rows (summary at the end of the script). `FVN_LUUPHIEUGIAOHANG.PartNo` = `MAHANG` (the application already compares `cfg.PartNo = tmp.MAHANG`); header `MaterialLotId` is filled only for a row with exactly one resolved LOT. Application: `GIAOHANGYMN` calls the procedure right after the save INSERT and lists unresolved lots in a warning (the save itself is never blocked). Trace: `SELECT * FROM MES.vw_FVN_DeliveredLot WHERE ...`, then `EXEC MES.usp_FVN_ComponentLot_Trace @LotNo = <MaterialLotNo>, @Direction = 'UPSTREAM', @SiteCode = <site>`. Not covered: `PhieuKhoRepository` still inserts into the legacy unqualified `LUUPHIEUGIAOHANG`.

### Migration 096 - one area and one IFS Location per Kho (stock is no longer multiplied by Slots)

Apply after 095 in `FVN_PCTP` (`sqlcmd -b -I`; re-runnable). Optional pre-check: `Diagnostics/096_check_before_apply.sql` (read only). `MES.FVN_InventoryBalance` has a Location dimension but no Slot dimension, and since 086 all Slots of a Kho share the Kho Location. Rule from 096: a Kho has one area (PART / WIP / FG) and one Location, and a Location belongs to one Kho, so stock by (LOT, Location) is stock by (LOT, area) - the PART and the WIP quantity of a LOT are different Locations (e.g. `20_PART`, `30_WIP`) because they are different Kho.

- `MES.vw_FVN_LocationArea` = one row per (Site, Location) with its area; every stock join uses it instead of the Slot rows. `AreaCount > 1` (a Location mixing areas) is ignored by consumers and listed by `MES.vw_FVN_WarehouseAreaStatus`.
- Fixed: 033 `usp_FVN_GenerateComponentDemand` (and the 034 V2 only when it is the live definition), 082 `usp_FVN_ComponentFlow_Grid` / `_Summary`, 021 `vFVN_PCTP_SlotInventory` (one representative Slot per Location), 088 `usp_FVN_FgFlow_Grid` (location text = Kho), 019 `usp_FVN_Slot_SaveLots` (compares the saved Slot together with the other Slots of the Location; lock per Location), application queries `ComponentStockFilter` and `ComponentDemandRepository.GetLots`.
- 082 behaviour change: the WIP quantity now counts stock in StockState `WIP` (what 033 / 034 post for PART -> WIP) as well as `AVAILABLE`.
- New: `MES.usp_FVN_Warehouse_SetArea` (area of the whole Kho; refused while the Kho Location holds stock), guards 57892 (Location already used by another Kho) and 57897 (Slot area differs from the Kho area), new Slots inherit the Kho area.
- Stock by LOT x Location: `MES.vw_FVN_LotLocationStock` (one row per balance row: LOT, Location, Kho, area, state, on hand / reserved / available) and `MES.vw_FVN_LotAreaStock` (per LOT: `PartOnHandQty`, `WipOnHandQty`, `FgOnHandQty`, `UnmappedOnHandQty`, `TotalOnHandQty`).
- Consequence of option A: stock cannot be split per Slot. Moving a LOT between two Slots of the same Kho is refused by 043 (54365, same Location); Slot placement stays in `dbo.FVN_SlotLot`.

### Migration 097 - IFS Sales Part + Sales Part Cross Reference (mã bán ↔ mã khách ↔ mã nhà máy)

Apply after 096 in `FVN_PCTP` (re-runnable). Adds IFS entities `SALES_PART` (`IFSAPP.SALES_PART`, key CONTRACT + CATALOG_NO, `PART_NO` = Inventory Part) and `SALES_PART_CROSS_REF` (`IFSAPP.SALES_PART_CROSS_REFERENCE`, key CONTRACT + CUSTOMER_NO + CATALOG_NO, `CUSTOMER_PART_NO` = customer code) to the IFS sync screen. Staging layout for the cross reference: `SiteCode` = CONTRACT, `PartNo` = CATALOG_NO, `AlternativeNo` = CUSTOMER_NO. Mirrors: `IFS.FVN_SalesPart`, `IFS.FVN_SalesPartCrossReference` (vanished rows get `IsPresentInIfs = 0`, never deleted). Apply: `IFS.usp_ApplySalesPartBatch` (runs after `usp_ApplySyncBatch`; the shared apply is not modified).

- Rule: FG tem, receipt and stock stay on the INVENTORY (factory) part. The customer code is resolved at delivery: `SELECT * FROM MES.fn_FVN_ResolveCustomerPart(@Site, @Customer, @CustomerPartNo)` returns `UNIQUE` / `AMBIGUOUS` / `NOT_FOUND`; the caller must never take the first row of an ambiguous result. Inventory part -> customer code is one-to-many and is not guessed.
- Check: `MES.vw_FVN_SalesPartStatus` (CheckStatus OK / NO_INVENTORY_LINK / INVENTORY_PART_NOT_SYNCED / IFS_REMOVED) and `MES.vw_FVN_CustomerPartResolve` (ResolveStatus UNIQUE / AMBIGUOUS / NO_SALES_PART / NO_INVENTORY_PART).
- IFS column names are read from the JSON payload (plain and `_DB` variants); a key that does not exist gives NULL. Verify with `SELECT TOP 5 SourcePayloadJson FROM IFS.FVN_SalesPart` after the first sync. Not done: switching the delivery screens from the hand-kept `tbl_QR_ComparePart` to this resolver.


### Migration 098 - initial IFS delivery part validation (historical)

Apply after 097. Defines `MES.fn_FVN_DeliveryPartCheck` and the historical ComparePart reconciliation view. Migration 104 retires that view and manual mapping table; do not deploy the legacy ComparePart UI or fallback. The function's current runtime definition is replaced by migration 104.

### Migration 099 - Sales Part / Cross Reference in the IFS map center

Apply after 097. Adds IFS Sales Part and Customer Cross Reference status to the IFS map center. The map center shows IFS master data; users correct missing or invalid values in IFS and sync again. No manually maintained customer-to-factory mapping is created in PCTP.

### Migration 100 - saved delivery keys (Customer Part / CatalogNo / Factory Part)

Apply after 095 and 097. `dbo.FVN_LUUPHIEUGIAOHANG.MAHANG` is the CUSTOMER part code. Migration 100 adds `CustomerPartNo`, `CatalogNo`, `PartSource`, resolves the IFS chain and stores `PartNo` as the factory Inventory Part. `CatalogNo` is the Sales Part key; it is not the code read from the FCC label. Existing rows are backfilled by `MES.usp_FVN_DeliveryLot_Resolve`; unresolved/ambiguous keys remain visible in `MES.vw_FVN_DeliveryPartKeyCheck` and must not be guessed. See [Delivery part-code standard](../../../../docs/architecture/DELIVERY_PART_CODE_STANDARD.md).

### Migration 101 - stock resolver for the three code layers

Apply after 097 and 100. `MES.fn_FVN_StockPartOfCustomerPart` is the shared Customer Part → Sales Part → Factory Inventory Part resolver. It is site- and customer-scoped, never uses TOP 1, and only allows direct Inventory Part fallback when there is no active Cross Reference and the customer code itself is a real Inventory Part. Stock, LOT, Slot and FIFO are keyed by the factory part.

### Migration 102 - one customer part, multiple factory variants

Apply after 101. `MES.fn_FVN_StockPartCandidates` returns the IFS candidate factory parts and `MES.vw_FVN_StockPartVariants` audits variants/on-hand. Migration 106 later extends the candidate set with MES-managed variants. The actual delivery is one factory PartNo selected by FCC; shortage preview is governed by migration 106 and may aggregate supply across the allowed set without choosing the actual PartNo.

### Migration 103 - reject FCC candidates with unconfirmed conversion

Apply after 102. Extends delivery validation with `MATCH_CONVERSION` and candidate details. A candidate requiring or having unknown unit conversion is not usable for deduction.

### Migration 104 - IFS-only validation and retire manual ComparePart

Apply after 103 in `FVN_PCTP`. Replaces `MES.fn_FVN_DeliveryPartCheck` with the strict current contract:
- Active IFS Cross Reference → Sales Part → Inventory Part is authoritative.
- Direct Inventory Part is accepted only if no active Cross Reference exists for that customer part and the customer code itself is a real Inventory Part.
- `MATCH` is the only accepted result. `MISMATCH`, `MATCH_CONVERSION`, `NOT_FOUND` and application `ERROR` all fail closed.
- Drops `MES.vw_FVN_ComparePartReconcile` and renames `dbo.tbl_QR_ComparePart` to `dbo.FVN_Archive_QR_ComparePart` to preserve old rows while retiring the active mapping table.
- Application code and UI no longer query or maintain ComparePart. The IFS map center has only Sales Part and Customer Part → Factory Part checks.

The normalized comparison removes hyphens and spaces and ignores case; it is only for comparison. Preserve the source code string for display and persistence. The FCC label supplies the factory Inventory Part code, never CatalogNo.

### Migration 105 - resolve part keys on delivery save

Apply after 100 and 104. Adds the initial save-time delivery key resolver/trigger and backfills existing rows. Migration 106 supersedes the resolver/trigger to support IFS + MES variants and retain a PartNo only when it is the valid FCC/LOT-selected candidate; ambiguous PartNo is not guessed. See [Delivery part-code standard](../../../docs/architecture/DELIVERY_PART_CODE_STANDARD.md).


### Migration 106 - MES factory variants and FCC-selected PartNo

Apply after migrations 102, 103 and 105 in `FVN_PCTP`. Creates MES-owned
`MES.FVN_SalesPartInventoryVariant` with Site + CatalogNo + InventoryPartNo
keys and FKs to the IFS Sales Part / Inventory Part mirrors. IFS sync does not
overwrite this table. The default Inventory Part from IFS is included
automatically; add only additional approved factory variants.

Migration 106 replaces `MES.fn_FVN_StockPartCandidates` so it returns the IFS
default plus active MES variants, replaces `MES.fn_FVN_DeliveryPartCheck` so
the FCC factory label is validated against that set (including conversion and
normalized-code collision guards), and recreates `MES.vw_FVN_StockPartVariants`.
The save-time resolver requires explicit `CustomerCode` on the delivery row and never uses a minimum/first CustomerNo fallback. A direct Inventory Part fallback without a unique `CatalogNo` is rejected for FCC validation and posting; complete the IFS Cross Reference / Sales Part instead. The FCC scan is also checked against the selected LOT's actual `PART` in
`dbo.vFVN_STOCKTP`. The save-time LOT resolver derives header `PartNo` from the
selected StockTP LOT(s), requires one PartNo per delivery row, and checks that
factory part against the customer → Sales Part candidate set. When a matching
`MES.FVN_MaterialLot` exists, it links the genealogy; legacy stock lots can
still identify the factory PartNo without fabricating a MES MaterialLot link.

`MES.usp_FVN_SalesPartInventoryVariant_Save` is the audited MES mapping write
procedure. The new Site-scoped UI is under **Thiết lập master (IFS & Map) →
⑦ Quản lý biến thể Inventory Part theo Sales Part** and requires
`MES.IFS_MAP_CENTER` VIEW / EDIT. IFS default rows are read-only; add only
extra factory variants and deactivate rows instead of deleting them.

At order load / shortage preview, the allowed factory-part stock pool is
summed for supply availability and simulated globally by PartNo to avoid
double-counting shared stock. After FCC scan, actual LOT/FIFO/posting uses the
exact scanned factory PartNo. Audit view: `MES.vw_FVN_SalesPartInventoryVariantAdmin`.
Runtime delivery code remains IFS-only; the retired `FVN_Archive_QR_ComparePart`
is not consulted.

The shortage preview may sum stock across the allowed candidate set as an
aggregate supply indicator. After the FCC scan selects a variant, posting,
FIFO and stock deduction must use only the exact selected factory PartNo.

### Migration 113 - canonical delivery QR claim PartNo

Apply after 110. Recreates the site-scoped QR claim procedure using the factory Inventory Part key `PartNo` (not legacy `PartCode`). The claim is idempotent by `SiteCode + QrKey`; a duplicate returns `Claimed=0`.

### Migration 114 - canonical delivery order, shortage and LOT merge

Apply after 112 (and therefore after 016/020). Adds:
- `usp_FVN_Delivery_LoadOrderDocQr`: site/customer/date-scoped read model over the FVN IFS order snapshots.
- `usp_FVN_Delivery_StageOrderDocQr`: safely loads snapshot rows into canonical staging; refuses to overwrite a session with unconfirmed rows and recycles only completed staging rows.
- `usp_FVN_Delivery_LoadShortage`: shortage rows from canonical `FVN_DeliveryTmpLine` and the selected MAIN/DB QR stream.
- `usp_FVN_Delivery_MergeLot`: consolidates claimed QR LOT payloads onto the exact staging row and validates the total against delivery quantity.
- `usp_FVN_Delivery_TakeLotAndMerge`: recommended atomic wrapper around TakeLot + MergeLot; QR claims and LOT staging update commit or roll back together.

The C# canonical command path is registered by `GiaoHangKhachModuleFactory`: `FvnDeliveryStockCommandFactory` builds a command from the canonical staging/claimed QR and physical SlotLot allocations; `PhieuService.ConfirmMesDeliveryStock(customerNo, deliveryKind, qrStream, performedBy)` calls the handler; `FvnDeliveryPendingGate` archives the FVN delivery row and links the ledger/QR rows in the same transaction. The gate revalidates locked staging LOT/PartNo/quantity against the command before close. Migration 115 adds a many-delivery-row link for one command and an immutable archive of consumed QR payloads. The canonical gate links each QR to its own STT delivery row, archives its full payload, then removes it from the active MAIN/DB scan table within the stock transaction. This prevents already-delivered QR rows from being accidentally selected when STT values are reused. These procedures do not post inventory and do not directly mutate STOCKTP or SlotLot. Migration 116 adds the canonical QR scanner write/update/delete procedures and upgrades the installed TakeLot procedure to associate scanned rows by `MAHANGHVN` (CustomerPartNo), not `MAHANGFCC` (factory label code). The QR repository now dual-writes the canonical FVN QR stream and the legacy grid row transactionally; IFS MP/SP QR confirmation is routed through the MES command. Exact filtered IFS rows are staged with the same STT used by the scanner, while Gear/YMVN, uploaded/table-order and Giao DB flows remain explicitly outside this cutover.


### Migration 115 - multi-row command links and QR archive

Apply after 114 and after the 017/020 delivery QR schema. Adds `FVN_DeliveryCommandDeliveryRow` so one idempotent command can archive multiple STT rows, and `FVN_DeliveryQrArchive` to retain the full QR scan payload. The canonical gate links each QR row to its own STT, archives it, and removes it from the active MAIN/DB scan stream atomically with stock confirmation. QR claim keys include the stream prefix (`MAIN:<QrRowId>` or `DB:<QrRowId>`) because identity values are independent across the two QR tables.


### Migration 116 - canonical delivery QR scanner bridge

Apply after 114 and 115 (which require 112 and 022). Creates the DB QR insert, paired-HVN update, pending delete, and quantity update procedures; upgrades the installed `usp_FVN_Delivery_TakeLot` to filter by customer-part association. The WinForms QR repository mirrors standard QR scans to canonical FVN QR storage while retaining the legacy grid compatibility row in the same SQL transaction. IFS MP/SP QR `CapNhapKho` now executes the canonical MES stock command; the legacy Gear/YMVN, table-order upload and Giao DB workflows are not silently redirected.

### Migration 121 - ItemId5 của LOT 20 ký tự từ Bravo B20Item.Id

Apply sau 106 và 120 trong `FVN_PCTP` (chạy lại được). LOT sản xuất = `YYMMDD(6) + ItemId5(5) + Shift(2) + Line(3) + Machine(4)`; ItemId5 là `B20Item.Id` đã nằm trong LOT của StockTP / SlotLot nên phải đúng số cũ mới dùng lại được các LOT đó. Thêm `MES.vw_FVN_ProductionLotItemIdStatus` (mã nhà máy đang cho phép giao: ItemId5, ItemId5 đang nằm trong LOT StockTP, `MapStatus` OK / MISSING_ITEM_ID / MISMATCH_STOCK_LOT), `MES.vw_FVN_ProductionLotItemIdMapHub` (thẻ "11 ITEM ID LOT" ở trung tâm Map IFS) và `MES.usp_FVN_ProductionLotItemId_ImportBravo` (đọc `B20Item` cùng SQL Server, `@DryRun = 1` mặc định, chỉ gán khi `B20Item.Code` = mã nhà máy hoặc = mã bán của mã đó và không mơ hồ; không ghi đè map đã có; mã bỏ qua được liệt kê kèm lý do). Màn hình: `FormProductionLotItemId` (Item ID LOT), cột Item ID LOT ở `FormSalesPartInventoryVariant`, thẻ 11 ở `FormIfsMapCenter`.

### Migration 122 - Bravo B20Item.Code là mã khách: so khớp cả ba mã để lấy ItemId5

Apply sau 121 trong `FVN_PCTP` (chạy lại được). Bravo định nghĩa `B20Item.Code` là mã **khách** (IFS `CUSTOMER_PART_NO` trong Sales Part Cross Reference), nên 121 (chỉ so mã nhà máy và mã bán) bỏ sót nhiều mã. 122 thêm:
- `MES.vw_FVN_PartCodeTriple`: ba tầng mã cạnh nhau (CatalogNo, FactoryPartNo, CustomerNo/CustomerPartNo); `MES.vw_FVN_SalesPartCustomerCodes`: danh sách `CustomerNo: CustomerPartNo` theo mã bán (cho màn Biến thể); `MES.vw_FVN_ProductionLotItemIdStatus` thêm `CustomerCount`, `CustomerPartNos` ở cuối.
- `MES.usp_FVN_ProductionLotItemId_ImportBravo` so `B20Item.Code` với cả ba mã. Chỉ nhận khi MỌI mã khớp ra cùng một `B20Item.Id` (cột Source ví dụ `PART+CUSTOMER_PART`). Hai Id khác nhau trở lên thì bỏ qua với `MULTIPLE_BRAVO_IDS` và liệt kê Id ở cột `Candidates` (không còn chọn theo thứ tự ưu tiên như 121). Các chốt chặn khác giữ nguyên (`STOCK_LOT_MISMATCH`, `DIFFERS_FROM_EXISTING_MAP`, `DUPLICATE_ID_IN_BATCH`, `ID_USED_BY_OTHER_PART`; map đã có không bị ghi đè; `@DryRun = 1` mặc định).
- Hai biến thể (hai mã nhà máy) dưới cùng một mã bán/mã khách cho ra cùng một Id Bravo sẽ bị `DUPLICATE_ID_IN_BATCH` vì `UNIQUE(SiteCode, LegacyItemId5)`; nhập tay bằng màn Item ID LOT sau khi đối chiếu LOT thật trong StockTP.

### Migration 123 - mã nhà máy trùng mã Bravo nhận ID, biến thể được báo riêng

Apply sau 122 trong `FVN_PCTP` (chạy lại được). Sau 122, nhiều mã nhà máy cùng ra **một** `B20Item.Id` (mã gốc `22110-K35-J000` và các biến thể `-SEAL`, `-Y2-HEAT`, `-EXP` dùng chung mã khách) nên cả nhóm bị `DUPLICATE_ID_IN_BATCH` và không mã nào được gán, kể cả mã gốc. 123 chỉ đổi `usp_FVN_ProductionLotItemId_ImportBravo`: mã nhà máy có `PartNo = B20Item.Code` nhận Id; mã khác mà Id đó thuộc về PartNo của một mã nhà máy khác được báo `VARIANT_SHARES_BRAVO_ID` (không đoán). Biến thể vẫn chưa có ItemId5: cần quyết định có cho biến thể dùng chung ItemId5 với mã gốc (bỏ `UNIQUE(SiteCode, LegacyItemId5)`) hay cấp số riêng.

### Migration 124 - báo cáo so sánh Bravo với ba loại mã (chỉ đọc)

Apply sau 123 trong `FVN_PCTP`. `MES.usp_FVN_ProductionLotItemId_BravoCompare` trả mỗi mã nhà máy một dòng: `B20Item.Id` (Code) khớp theo mã nhà máy (`ByPart`), mã bán (`ByCatalog`), mã khách (`ByCustomer`), số Id khác nhau và kết luận `NO_MATCH` / `SINGLE_SOURCE` / `AGREE` / `CONFLICT`. Không ghi dữ liệu. Màn Item ID LOT có nút **SO SÁNH 3 MÃ**.


### Migration 125 - view ba tầng mã (chỉ đọc)

Apply sau 124 trong `FVN_PCTP`. `MES.vw_FVN_PartCodeThreeLayer`: mỗi dòng = Sales Part (`CatalogNo`) + mã khách (`CustomerNo`, `CustomerPartNo`) + Inventory Part nhà máy (`FactoryPartNo`) + `ItemId5` (Bravo) và `ItemIdStatus` (OK / MISSING_ITEM_ID / INACTIVE). Màn Biến thể có nút **XEM 3 MÃ** (mở `FormPartCodeThreeLayer`) và **XUẤT EXCEL**.

### Migration 126 - tạo Kho PCTP gắn Site + Kho IFS

Apply sau 125 trong `FVN_PCTP`. `MES.usp_FVN_Warehouse_Create(@SiteCode, @Name, @IfsWarehouseCode, @LocationNo, @ActorCode)` tạo `dbo.FVN_Warehouse` trong MỘT transaction và bắt buộc: Site đang hoạt động trong `dbo.FVN_PCTPSite`, Kho IFS có trong `MES.FVN_IfsWarehouse` và chưa map Kho PCTP khác, Location (tùy chọn) thuộc đúng Kho IFS và chưa Kho khác dùng, tên Kho không trùng trong Site. Màn **⑤ Đăng ký Warehouse** có nút **Khai báo Kho mới…** gọi proc này; màn **Đăng ký Rack** chỉ chọn Kho đã khai báo.

### Migration 128 - chuyển hàng nội bộ theo Site → Area → Warehouse

Apply sau 127 trong `FVN_PCTP`. Thêm `SiteCode / AreaCode / WarehouseId` vào `PCTP_InternalLocation`, `PCTP_InternalTransfer`, `PCTP_InternalStock`, `PCTP_InternalReturn`; vị trí nội bộ = một Kho chuẩn (cùng Site + Area, có Kho IFS, không phải A0). Thêm `MES.usp_FVN_InternalLocation_EnsureForWarehouse`, `MES.usp_FVN_InternalLocation_MapToWarehouse`, `MES.vw_FVN_InternalLocationAssignment`. Vị trí nội bộ cũ không được đoán (chỉ tự gán khi tên trùng đúng một Kho của Site đã phát sinh chuyển); phần còn lại gán tay. Chạy lại được. Chi tiết: `docs/architecture/SITE_AREA_WAREHOUSE_RACK_STANDARD.md`.


### Migration 135 - canonical inventory balance read model

Apply after 025 and 129, before initial IFS inventory / stock synchronization. Creates two read-only views from `MES.FVN_InventoryBalance` and `MES.FVN_MaterialLot`:
- `MES.vw_FVN_InventoryLocationBalance`: balance per canonical LOT + MES location + stock state, with available quantity derived as `OnHandQty - ReservedQty`.
- `MES.vw_FVN_InventoryLotBalance`: aggregates a LOT across all locations; FIFO date is based on the earliest posted `RECEIPT / PROD_RECEIPT / RETURN` in `MES.FVN_InventoryTransaction`, falling back to LOT creation time. It does not read `FVN_STOCKTP` or `FVN_SlotLot`.

No stock data is copied or modified. The delivery shortage preview now reads this canonical LOT balance view. This is the first cutover step; before dropping the old tables, the remaining receiving, slot, move, NG, export and delivery-posting writers must be migrated to the MES balance and the legacy table dependencies removed in a subsequent clean-cutover migration.


### Migration 136 - canonical FIFO allocation across LOTs and locations

Apply after 135 in `FVN_PCTP`. Adds read-only `MES.usp_FVN_Inventory_FifoAllocate`:
- selects available LOTs by canonical FIFO timestamp;
- allocates requested quantity across LOTs and then across MES locations within each LOT;
- returns the LOT, MaterialLotId, LocationNo, StockState, available quantity and planned pick quantity;
- supports full allocation (default) or partial allocation for shortage display.

This is an allocation preview, not a reservation or stock posting. The caller must revalidate and post each movement through the canonical MES posting procedure inside its own UnitOfWork transaction; concurrent picks must not rely on this result alone.

### Migration 137 - durable delivery session read model

Apply after 134 in `FVN_PCTP`. Creates `MES.FVN_DeliverySession`, `MES.FVN_DeliverySessionLine`, TVP `MES.FVN_DeliverySessionLineInput`, and procedures to create a session, replace order lines while the session is still OPEN and unallocated, and read the session/line projection by `DeliverySessionId`. The C# typed context/repository is the client boundary for new callers.

This is a non-destructive foundation only: it does not backfill TMP/DOCQR snapshots or switch existing IFS/TableOrder/GiaoDB order loaders, QR scanning, LOT allocation or shipment confirmation. Do not retire legacy tables until those callers are wired and reconciled.

### Migration 138 - persisted delivery scans and LOT/location allocations

Apply after 136 and 137 in `FVN_PCTP`. Creates `MES.FVN_DeliveryScan` with a unique `(DeliverySessionId, QrHash)` key and scan validation state, plus `MES.FVN_DeliveryAllocation` linking the session line, scan, `MaterialLotId`, `LocationNo`, stock state and quantity. A posted allocation can retain its canonical `InventoryTransactionId`.

This migration creates persistence only. It does not implement Scan/FIFO allocation, Preflight or Confirm; it does not reserve or change inventory and does not migrate legacy TMP/DOCQR data. Those procedures must revalidate and post through the canonical ledger in a single transaction.

### Migration 139 - delivery scan and FIFO reservation

Apply after 138. `MES.usp_FVN_Delivery_ScanAndAllocate` accepts a durable session ID, session-line ID, raw QR payload, quantity and scanner identity. It hashes the payload in SQL, serializes retries within the session, rejects a duplicate QR retried with a different line/quantity, validates the resolved factory part and remaining order-line quantity, and reserves available canonical balance across FIFO LOT/location rows by increasing `ReservedQty` under update/hold locks. It inserts `FVN_DeliveryAllocation` rows and updates the session-line allocated quantity in the same transaction.

The procedure does **not** decrement `OnHandQty` or post ISSUE. Confirm must atomically release the allocation reservation and post each ISSUE via migration 025, then set allocation `InventoryTransactionId`/POSTED. The procedure currently expects the caller to resolve the QR to a valid session line and quantity; it does not parse customer QR formats or read legacy TMP/DOCQR tables.

### Migration 140 - location-native delivery preflight and posting adapter

Adds `dbo.usp_FVN_PCTP_PostStockMovementByLocation`, a sibling of the existing 025 slot-mapped adapter. It accepts canonical `LocationNo` directly, validates the active IFS location/site and LOT/part, and delegates the movement to `MES.usp_PostInventoryMovement`. Also adds `MES.usp_FVN_Delivery_Preflight` to report session state, scan, line-allocation and reservation issues without changing stock.

### Migration 141 - session-native delivery confirmation

Adds `MES.usp_FVN_Delivery_Confirm`. It locks the session, runs preflight, releases each allocation's `ReservedQty`, posts ISSUE through the location-native PCTP adapter, stores the returned `InventoryTransactionId` on the allocation, updates scan/line status and closes the session, all in one transaction. Retry after successful confirmation returns the already-posted allocation rows without posting again.

Migration 141 removes the new session-confirm path's direct `SlotId` dependency, but the legacy 119 procedure and UI are not retired or redirected yet. The C# `DeliverySessionReadModelRepository` now exposes typed `ScanAndAllocate`, `Preflight` and `Confirm` methods using `DeliverySessionContext`; it returns a DataSet so summary and allocation result sets are preserved. Apply only after migrations 140 and 139 and validate on a clean database before cutover.

## C# order-source adapter (no new SQL migration)

`DeliverySessionOrderAdapter` converts a loaded customer-order `DataTable` into `MES.FVN_DeliverySession` and `MES.FVN_DeliverySessionLine` through `DeliverySessionReadModelRepository.CreateSessionWithLines`. Session creation and line replacement share one SQL transaction, so invalid line payloads roll back the session instead of leaving an orphan OPEN session.

The adapter requires a caller-supplied `Func<DataRow, DeliverySessionPartMapping>` to resolve the approved code chain `CustomerPartNo → CatalogNo → FactoryPartNo`. It does not assume the customer's `MAHANG` is the factory `PartNo` and does not read/write TMP or DOCQR. It currently maps common source columns `SOLUONG`, `CUA`, `TRUYEN`, `GIOGIAO`, `TENHANG`, `DVT` when present. The adapter is exposed by `GiaoHangKhachModuleFactory.Module.DeliverySessionOrderAdapter`, but the existing `PhieuLoadService`/View/scanner pipeline is intentionally not switched until the actual customer-code resolver and UI binding are supplied.



### Migration 143 - session View grid read model

Apply after 142 in `FVN_PCTP`. Adds a line reference to persisted scans (138/139), backfills it only from unambiguous allocation links, and replaces `MES.usp_FVN_DeliverySession_ReadModel` with a line-centric `INNER JOIN`. The read model now returns real order lines only, QR scan count/quantity, allocated LOTs and locations, and calculated shortage. Empty sessions return zero rows and are rejected by the C# View client. The migration is safe to rerun.

### Migration 144 - active customer profile view and audit permission

Apply after 143. Makes `MES.vFVN_DeliveryCustomerProfile` active-only using an inner join; the profile lookup continues to require the complete key `SiteCode + CustomerNo + DeliveryMode + OrderSource`. Denies `ALTER` to `public` on the immutable audit table, preventing ordinary principals from using `TRUNCATE` (which requires ALTER). Database owner/sysadmin remain privileged and must be controlled operationally.


### Migration 145 - MES delivery session picker

Apply after 144. Adds `MES.usp_FVN_DeliverySession_List`, scoped by Site, Customer, optional date and MP/SP, and limited to OPEN/PREPARING sessions. Line totals and scan counts are aggregated independently to avoid join multiplication. Used by the UI picker; users no longer need to type a session GUID.


### Migration 147 - SQL fence for legacy delivery writers

Apply after 141 in `FVN_PCTP` on a test database first. Requires the legacy TMP, delivery history, MAIN DOCQR and DOCQRCODE_DB tables to be present. Adds a transaction-scoped SQL guard keyed by `SiteCode + CustomerNo + SessionDate + DeliveryMode(MP/SP)`; it rejects writes when an `OPEN/PREPARING` session has any persisted scan or an `ALLOCATED` reservation. Triggers fence changes to `FVN_DeliveryTmpLine`, delivery-history inserts (including migration 119 before its subsequent ISSUE), and both legacy QR streams. A trigger error aborts the caller's transaction.

This is a database-side boundary for the legacy writers that touch these tables; it is not proof that every legacy SQL inventory writer is covered. Any writer that can change inventory without touching one of these fenced tables must call the guard inside its own transaction or be retired. Gear/YMVN/table-order is not session-bound by this migration. Do not merge or deploy until the trigger column assumptions and rollback behavior are validated on the actual SQL Server schema.

### Migration 146 - authoritative profile guard at session creation

Apply after 145. Replaces `MES.usp_FVN_DeliverySession_Create` so SQL itself requires an active profile for the exact `SiteCode + CustomerNo + DeliveryMode + OrderSource` key. The C# pre-check provides a clearer early warning, but this SQL guard is authoritative inside the session+line creation transaction.


### Migration 148 - dynamic customer and delivery-profile administration

Apply as migration 148 after the existing delivery migrations 143–147 (and after prerequisites 092 and 142). Customer master remains IFS-owned; PCTP administrators can map any synchronized IFS customer to an active Site. Replaces `MES.usp_FVN_CustomerMap_Save` with an audited upsert, adds `MES.usp_FVN_CustomerMap_Delete` (safe deactivation, including deactivation of active typed profiles), and adds `MES.usp_FVN_DeliveryCustomerProfile_Delete` (profile deactivation through the audited 142 save procedure). `MES.FVN_CustomerMapAudit` is append-only. Customer/profile history is preserved; no hard delete is performed. See `148_CustomerDeliveryProfile_AdminGuide.md`. The existing `FormCustomerIfsMap` under Trung tâm đồng bộ & Map IFS now exposes add/edit/deactivate mapping and opens `FormDeliveryCustomerProfile` for typed profile CRUD. Both use `MES.IFS_MAP_CENTER` VIEW/EDIT Site scope. Migration 148 SQL must be applied before opening the forms.

### Migration 149 - dynamic customer delivery configuration

Apply after 148. Adds `DeliveryConfigJson` to each typed profile key (Site + Customer + MP/SP + OrderSource), an append-only configuration audit, `MES.usp_FVN_DeliveryCustomerConfig_Save`, and profile resolvers `MES.usp_FVN_DeliveryCustomerConfig_Resolve` / `ResolveAny`. It does not seed customer numbers; new customer behavior is stored as profile data. The Customer Delivery Profile screen includes a JSON configuration editor, guarded by the existing `MES.IFS_MAP_CENTER` EDIT Site permission. SQL validates JSON and identifier tokens before saving. Existing profiles are initialized to `{}`; populate and validate each profile before opening delivery. The Main_APP delivery entry is now a Site-scoped dynamic customer picker, the delivery factory resolves profiles from SQL, `CustomerTableConfig` is a SQL-backed compatibility facade (no compiled customer dictionary), and the table-order repository reads customer number/table/dock/gear-column settings from the profile. Remaining obsolete customer-specific legacy forms should be retired or migrated before claiming every historical handler has been cut over.

Example JSON structure (replace every empty identifier with the customer-approved SQL object name; keep table names in the nested `Delivery` object):
```json
{
  "CustomerName": "Customer display name",
  "NhaMayMatchPatterns": ["customer-specific plant label"],
  "Delivery": {
    "TmpTable": "approved_tmp_table",
    "IfsTable": "approved_ifs_table",
    "DocQRTable": "approved_docqr_table",
    "ViewTablePrefix": "approved_view_prefix",
    "TmpTableSP": "",
    "IfsTableSP": "",
    "DocQRTableSP": "",
    "TmpTableGiaoDB": "",
    "IfsTableGiaoDB": "",
    "DocQRTableGiaoDB": "",
    "OrderTable": "",
    "GearHistoryColumn": "",
    "OrderTableGiaoDacBiet": "",
    "CoGear": false,
    "CoLoaiSP": false,
    "DockCodeSP": "",
    "CustomerNoIFS": "",
    "LabelDocQR": "",
    "BatBuocPickChoGiao": false,
    "CoNhieuNhaMay": false,
    "AddNmMacDinh": 1,
    "TenNhaMay": "",
    "NhaMayStrategy": "EMPTY",
    "NhaMayShipAddrNo": 1,
    "NhaMayShipAddrNoValue": "",
    "NhaMayShipAddrOtherValue": "",
    "LoadTheoNgay": false,
    "RequirePoRelNo": true,
    "CoHoanThanhYMVN": false,
    "DanhSachAddNm": [1]
  }
}
```
Set `NhaMayStrategy` to `EMPTY`, `FIXED` (uses `TenNhaMay`), or `SHIP_ADDR_NO` (uses the configured ShipAddr number and both display labels). Do not put SQL expressions in `NhaMayCase` or `DockFilterExpr`; those raw-fragment properties are rejected. Profile flags (RequirePoRelease/Shipment/Pick and AllowGearGrouping) remain in the typed profile columns and are applied by the resolver.


### Migration 150 - restore the legacy delivery profiles

Apply after 149 to restore the delivery behavior that was previously compiled in `CustomerTableConfig`. This is a controlled one-time data migration for the legacy customer keys 100001 (HVN), 100002 (YMVN), and 100003 (Honda Trading), applied only to active Site mappings already present in `MES.FVN_CustomerMap`.

It creates the missing profile keys required by the dynamic Main_APP delivery picker and fills `DeliveryConfigJson` only when it is blank or `{}`. Existing non-empty JSON is preserved. The seeded runtime data restores the legacy TMP/IFS/DOCQR/order tables, MP/SP variants, HVN GiaoDB table set, plant-name strategies, YMVN Gear settings and Honda Trading pick requirement. It does not create customer mappings or alter the IFS customer master.

After applying migration 150, verify its result set shows active profiles with `HasRuntimeConfig=1` for the mapped legacy customers at the current Site. Then reopen **Giao hàng khách hàng** from Main_APP; the picker should list the customer and the dynamic factory should resolve its SQL profile. If a customer is not listed, verify its mapping is active at the selected Site and that the profile is active. Migration 150 is safe to rerun: it does not replace non-empty user JSON.


### Migration 154 - versioned business LOT code rules and issuance

Apply corrected full script after migrations 120 and 129 (branch sequence is through 153). At that migration stage it keeps canonical `MaterialLotId` and the then-current 20-character internal `LotNo`, and separately registers `ProductionLotCode` using immutable published rule versions. The internal LotNo structure is later made dynamic by migrations 163-165; `ProductionLotCode` remains a separate business-code concept. It adds draft/preview/publish/retire, sequence scopes, purpose 1/2/3 and production LOT result code. If an earlier run reported procedure syntax errors, rerun the entire corrected 154; the script does not short-circuit on the 154 ledger row.

### Migration 155 - handling unit / container QR

Apply after successful 154. Adds `MES.FVN_HandlingUnit` and `MES.FVN_HandlingUnitContent`. Each box has a unique `FVN-HU:<GUID>` QR and contains one Site + PartNo + MaterialLotId. One production LOT may be split into multiple boxes. FG packing requires a registered `ProductionLotCode`. The Finished Goods menu adds **Đóng gói LOT / phát hành QR thùng** for create/add/seal/print.

### Migration 156 - delivery scan exact container LOT

Apply after 139, 154 and 155. The MES session scanner recognizes a sealed Handling Unit QR, validates Site/PartNo/packed quantity, and reserves inventory from the exact `MaterialLotId` instead of applying FIFO across other LOTs. The container is claimed once and becomes SHIPPED on delivery ISSUE posting. Unposted claims can be released with `MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim`. Legacy non-container QR keeps the existing FIFO path.

### Migration 158 - LOT code rule lifecycle hardening

Apply after 154 (and 155/156/157 if present); safe to re-run. Follows the LOT rule architecture document:

- Lifecycle is `DRAFT -> VALIDATED -> PUBLISHED -> RETIRED`. `MES.usp_FVN_LotCodeRule_Validate` checks tokens, counter scope vs template (PartNo/Shift/Machine), machine mapping, worst-case length (<=120) and back-dated `EffectiveFrom`. `Publish` re-runs the same checks, so existing callers keep working. Editing a VALIDATED version returns it to DRAFT.
- `Retire` now retires only the selected version; the rule and other versions stay enabled and visible (154 retired every version and disabled the rule).
- `MES.fn_FVN_LotCode_Render` is the single renderer for Preview and Register. Empty optional segments (administrative shift) no longer leave stray `.`/`-`/`_`, including templates written as `{Shift}.{Date}...` without brackets.
- Legacy 20-character LOT is recorded as retired V1 (`LEGACY20-WIP` / `LEGACY20-FG` per Site, `ProductionLotCode = LotNo`). Existing production LOTs without a registration are backfilled (the script prints how many were skipped because of duplicate LotNo in a Site). LOTs created while no rule is published are registered under V1.
  **Behaviour change:** because these LOTs now have a registered code, FG packing (155) no longer rejects old LOTs for "no registered ProductionLotCode".
- `MES.FVN_LotCodeRegistration` is immutable (UPDATE/DELETE rejected).

### Migration 159 - LOT rule scope by Department / Line, own permission, default Lo drafts

Apply after 158. Two identifiers stay separate: **LotNo** (20-character internal LOT, unchanged generator, canonical with `MaterialLotId`) and **Lo / `ProductionLotCode`** rendered from a published rule, e.g. `[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}` -> `1.190519.1.2.1` (shift 1) or `190519.1.2.1` (administrative shift).

- A rule is scoped by Site + LotType and optionally PartNo, DepartmentCode (4) and LotLineCode (3); empty means all. For a LOT the most specific published rule wins: Part (4) + Department (2) + Line (1), then the newest effective version. Department/line are read from the LOT's production order. Scope is immutable once a version is published.
- New counter scope `DAILY_SHIFT_MACHINE` (one running number per date + shift + machine). Validate requires `{Shift}` and a machine segment for it, `{PartNo}` for part counters, and rejects two published rules of the same Site + LotType with an identical template that has no `{PartNo}`/machine segment.
- New permission `MES.LOT_CODE_RULE` (VIEW/EDIT by Site), copied from `MES.IFS_MAP_CENTER` grants so existing users keep access. New menu item **Cấu hình hệ thống -> Quy tắc mã LOT / Lô sản xuất**; the old button in the IFS Map Center remains.
- Seeds `LOT-DEFAULT-WIP` / `LOT-DEFAULT-FG` as **DRAFT** per active Site (width 3, `DAILY_SHIFT_MACHINE`) unless the Site + LotType already has a rule. Nothing is published automatically: open the screen, VALIDATE and PUBLISH.

### Migration 160 - LOT code scope comes from the Site master data

Apply after 159. Part / Department / Line / Shift / Machine of a LOT code rule or a LOT registration are chosen from the Site master data and never typed (same rule as migration 081).

- New `MES.usp_FVN_LotCodeScope_Assert @SiteCode,@PartNo,@DepartmentCode,@LotLineCode,@ShiftCode,@MachineCode`: checks only the values that are given (NULL/empty = all). Part in `IFS.FVN_InventoryPart` (55666), Line active in `dbo.FVN_ProductionLine` (55662), Department active in `dbo.FVN_ProductionDepartment` (55661) and belonging to the Line (55663), Shift active in `MES.FVN_ProductionShift` (55664), Machine active in `MES.FVN_ProductionLotMachineCodeMap` and inside the Department + Line (55665).
- `MES.usp_FVN_LotCodeRule_SaveDraft` is the 159 text plus one call to the assert proc, so a draft can no longer be saved with a Department / Line that is only length-checked. `MES.usp_FVN_LotCode_Register` is unchanged (other flows call it); the LOT code screen asserts Shift / Machine before registering an existing LOT.
- Nothing existing is rewritten. The migration ends with two read-only result sets (`RULE_SCOPE_NOT_IN_MASTER`, `MACHINE_MAP_NOT_IN_MASTER`) listing rules and machine-map rows outside the master data: complete `dbo.FVN_ProductionLine` / `dbo.FVN_ProductionDepartment` / `MES.FVN_ProductionShift` for the Site before editing those rules again, otherwise the screen offers no Line / Department to choose.
- App side: `FvnMasterDataDirectory` (completed) plus the shared lookups `FvnProductionLineLookupEdit`, `FvnDepartmentLookupEdit` (filtered by Line), `FvnShiftLookupEdit`, `FvnMachineLookupEdit`, `FvnPartLookupEdit`; `FormLotCodeRuleAdmin` uses them everywhere.


### Migration 163 - dynamic internal LOT layout foundation

Apply after 162. Adds Site + LotType + version layout metadata, ordered segments, Site-to-PlantCode mapping, audit, V1 seed for RAW/WIP/FG/PACK, inline layout readers and canonical `LotLayoutId` / `GearCode` snapshots on `MES.FVN_MaterialLot` and `MES.FVN_ProductionLot`. WIP/FG V1 reproduces the exact existing 20-character format. RAW/PACK use opaque EXTERNAL layouts so supplier LOTs are preserved. DB57 has no MES dependency.

### Migration 164 - dynamic production LOT generator and writer cutover

**Update (fresh installs):** 164 no longer patches `usp_FVN_ProductionLot_Create`, `usp_FVN_Delivery_ScanAndAllocate` or `usp_FVN_ProductionOrder_LabelBuild`; those REPLACE anchors did not match the live definitions. 164 now installs only the renderer, widens the label column and records its ledger row. Migration 166 patches the three procedures. Databases that already ran 164 are unaffected.

Apply after 163. Replaces the hard-coded 20-character `MES.usp_FVN_BuildProductionLotNo` with a segment-driven renderer using the published Site + LotType + production date layout. Existing named parameters remain compatible; `@LotType` defaults to WIP, output `@LotNo` is widened to `nvarchar(120)`, and the procedure returns `LayoutId` and `GearCode`. Updates `MES.usp_FVN_ProductionLot_Create` to pass WIP/FG type and persist the exact layout snapshot. Updates `MES.usp_FVN_ProductionLot_Create` to pass WIP/FG type and persist `LotLayoutId`/`GearCode` with the canonical MaterialLot; ProductionLot inherits the same snapshot through the existing trigger. Replaces migration 162's fixed LEFT(13)/LEFT(20) delivery LOT pairing with DATE/ITEM/SHIFT/GEAR segment comparison under each candidate MaterialLot's stored LayoutId. Updates `MES.usp_FVN_ProductionOrder_LabelBuild` and widens `LabelNo` so the suffix remains `counter(4)+quantity(4)` independent of LOT length. V1 output remains byte-for-byte 20 characters. Verify SQL procedure definitions match the migration's guarded patch patterns before running.

### Migration 166 - repair the partial dynamic LOT migration 164 cutover

Apply after the 164 ledger entry is present and before 165. This is the recovery migration for databases where 164 recorded its ledger but one or more procedure patches failed. It repairs the live MES.usp_FVN_ProductionLot_Create, MES.usp_FVN_Delivery_ScanAndAllocate, and MES.usp_FVN_ProductionOrder_LabelBuild definitions without dropping/recreating procedures or changing LOT data. Delivery LOT matching reads each candidate MaterialLot's persisted LotLayoutId and compares all complete configured segments; a scanned value may contain the full LOT plus the carton/pallet 8-character suffix. Production carton/pallet labels use the FG layout and retain counter(4)+quantity(4). Migration 166 writes its ledger only after transactional post-checks pass. Do not rerun 164. Migration 165 is gated on ledger 166.

### Migration 165 - internal LOT layout lifecycle and permission

Apply after 166. The script checks for migration 166 and refuses to run before the repair is verified. Uses the existing `MES.IFS_MAP_CENTER` VIEW/EDIT permission and Site scope; immutable published layout headers; `SaveDraft`, `Preview`, `Publish`, `Retire`, `List`; and audited Site PlantCode maintenance. New layout versions can only be published with a future `EffectiveFrom`; no backdating. The menu **Cấu hình hệ thống → Cấu trúc LOT nội bộ (Layout / Gear / Plant)** is separate from business **Quy tắc mã LOT / Lô sản xuất**. The app uses `LotNoLayoutProvider` to resolve stored `LotLayoutId` and `GearCode` and cache immutable layout definitions.

**Deployment note:** migration 163 is already applied by the operator. The known recovery path for the affected database is `163 → 164 (ledger may exist although one or more patches failed) → 166 → 167 → 165`. Do not rerun 163 or 164. Apply 166 only when the 164 ledger entry exists; apply 167 to repair the FormatCode reader/Preview contract; then apply 165 only if its ledger entry is still absent. If 165 is already recorded, do not rerun it. Always inspect `MES.FVN_SchemaMigration` before choosing the path. The read-only `Diagnostics/ValidateDynamicInternalLotLayout.sql` reports versions 163–167 and the current layout/data checks. Do not publish V2 until remaining legacy fixed-offset consumers, old SQL reports and DB57-local configuration strategy are migrated and verified.


### Migration 167 - repair LOT layout reader FormatCode projection

Apply after migration 166 when migration 165 fails at `usp_FVN_LotNoLayout_Preview` with `Invalid column name 'FormatCode'`. The segment table already stores `FormatCode`, but the inline reader `MES.ufn_FVN_LotNo_ReadSegments` created by migration 163 did not expose it. Migration 167 alters the reader in place (preserving its dependencies), adds the missing projection, recreates the Preview procedure so it compiles against the corrected reader metadata, verifies both objects and only then records migration 167. It does not alter LOT values, layout segment data, or the 20-character V1 format.

If migration 165 did not complete, apply migration 167 first and then rerun migration 165 from the corrected branch so the remaining lifecycle objects and its ledger entry are installed. If migration 165 is already recorded, do not rerun it; migration 167 independently repairs the reader and Preview. Check `MES.FVN_SchemaMigration` before choosing the path.

### Migration 168 - LOT layout publish guard and stored-LOT production labels

Apply after 163, 164, 166, 167 and 165. Adds `MES.usp_FVN_LotNoLayout_AssertPublishable` (allow-list of SegmentCode / ValueSource / length / FormatCode / SourceParameter for GENERATED layouts; `GEAR_CODE` and `LOT_PURPOSE_CODE` are rejected because no writer supplies them; ITEM shorter than 5 is rejected), recreates `usp_FVN_LotNoLayout_Publish` to call it, adds the filtered unique index `UX_FVN_LotNoLayout_Published_Effective` (Site + LotType + EffectiveFrom where PUBLISHED) and the `CK_FVN_LotNoLayout_GeneratedMax60` constraint (GENERATED <= 60, EXTERNAL keeps 120). Carton/pallet labels now read the LOT stored on the order's ProductionLot; with no ProductionLot the LOT is built with `ProductionPartPolicy.OutputLotType` (default FG). The ledger row is written last, after post-checks. THROW range 55740-55759. Fresh-install order: `163 -> 164 -> 166 -> 167 -> 165 -> 168`. Note: THROW codes 55680-55704 are used by both 165 and 166; they are left unchanged because both migrations may already be applied.

### Migration 169 - LOT layout hardening (retire guard, V2/DB57 gate, Site seed, LOT-date assignment)

Apply after 168 (fresh-install order: `163 -> 164 -> 166 -> 167 -> 165 -> 168 -> 169`). Rollback: `Migrations/Rollback/169_ROLLBACK.sql`. THROW range 55760-55779.

- **Retire** (`THROW 55760`) refuses the layout that is effective today for its Site + LotType; before, retiring it left the resolver to fall back to an older version. To replace a layout: publish the successor with a future `EffectiveFrom`, wait until it is effective, then retire the old one.
- **SaveDraft** rejects `MaxLotLength > 60` for GENERATED layouts (`THROW 55761`).
- **V2/DB57 gate** (`THROW 55762`): Publish of layout version >= 2 requires the newest `MES.FVN_LotLayoutSiteReadiness` row of the Site to have both `Db57LocalConfigReady` and `LegacyConsumersMigrated` = 1. Write it with `MES.usp_FVN_LotLayoutReadiness_Set @SiteCode,@Db57LocalConfigReady,@LegacyConsumersMigrated,@Actor,@Note`. The table is append-only. Set the flags only after `05_MES/Db57/DB57_LotNoLayoutLocalConfig.sql` is applied on DB57, the layouts are imported there and the remaining fixed-offset consumers are migrated.
- **Site seed**: `MES.usp_FVN_LotNoLayout_SeedSiteV1 @SiteCode,@Actor` creates the V1 baseline (WIP/FG generated, RAW/PACK external, `EffectiveFrom` 1900-01-01) for a Site that has no layout of a LotType. Publish forbids today/past dates, so a Site created after 163 could not create LOTs without it.

## LOT-layout consumer migration audit (C#)

The following consumers have been moved from fixed V1 offsets to the active layout bridge on branch `fix/customer-label-scan-routing`:

| Consumer | Change |
|---|---|
| `QRCodeParser.ParseQRCode` | Preserves printed token in `RawLotNoSL` / `RawQr`; sets `LotNo` to the layout-resolved canonical LOT. V1-only fallback is allowed only when no catalog is installed. |
| `QRCodeWorkflowAdapter` | Both receiving and delivery requests consume parser-normalized `qr.LotNo`; the printed QR remains in `QrData`. |
| `QRCodeParser.ParseTachLotQr` | Removes the 27-character branch; strips only a quantity suffix proven by the QR quantity field, otherwise rejects. |
| `PhieuRepository` | Selected LOT keys, FIFO grouping and Gear extraction use `LotNoLayoutAmbient`; FIFO no longer groups by SQL `LEFT(LOT,20)` / Gear offset 12. |
| `StockTPRepository` | Exact stock lookup uses the resolved canonical LOT length and the layout genealogy key for legacy-prefix compatibility. |
| `YMVNDOCQRCODE.cs`, `GIAOHANGYMN.cs`, `YAMAHAQRCDE_SP.cs` | Active layout is preferred for genealogy key and Gear; the YMVN stock Gear filter resolves each LOT in C# rather than fixed SQL substring offsets. Legacy 26-character branch remains only when no catalog is installed. |
| `DocQRScanEngine`, `TemFccParseResult` | Layout-configured Sites must resolve the scan through the catalog; unresolved tokens fail closed. Legacy short-token construction remains only when no catalog is installed. |
| `FifoSessionState`, `FormGhepLotThuCong` | Gear extraction uses the layout-aware compatibility bridge. |
| `BaoCao.StockHistoryRepository` | Report LOT filter uses the full canonical LOT from `GetSearchKey`, preserving all layout segments instead of truncating to 13/20 characters. |

The compatibility bridge falls back to V1 only when no layout catalog is available. If a catalog exists and a generated LOT cannot be resolved, it fails closed rather than silently applying V1 offsets.

**Known residual risk:** `GIAOHANGYMN.TruTK` / `KIEMTRA` now match the full canonical LOT length for full LOT scans, so layouts that move GEAR are not reduced to a 13-character prefix. A legacy short-key fallback remains for old inputs and can only identify the genealogy group, not a unique physical LOT; keep that fallback out of V2/V3 posting paths and verify the full-LOT scan journey before enabling readiness. The legacy `YMVNDOCQRCODE` 26-character branch is retained only for no-catalog V1 compatibility.

**Readiness is not yet granted.** Do not set `LegacyConsumersMigrated=1` and do not publish V2 until the remaining repository-wide fixed-offset audit, Windows build, QC tests, catalog-backed V2 tests, SQL Server integration tests, DB57-local configuration, and production UI scan/print round-trip have all passed. In particular, audit the other scan/stock/report paths (including other unlisted consumers, SQL report procedures, label templates, and DB57 callers; the named C# consumers above have been migrated but still require runtime tests) before setting the readiness flag.
- **Layout assignment trigger**: when `ManufacturedDate` is NULL, WIP/FG LOTs use the DATE written in the LOT (YYMMDD) instead of today, so a late-entered old LOT is not bound to a newer layout. RAW/PACK keep today.
- **DB57 export**: `MES.usp_FVN_LotNoLayout_ExportForDb57 @SiteCode` returns PUBLISHED and RETIRED layouts + segments with `MES.ufn_FVN_LotNoLayout_Checksum` (SHA2_256 over the canonical text). DB57 imports through `dbo.usp_PCTP_LotNoLayoutLocal_Import`, recomputes the checksum and refuses a changed definition or a mismatch. `dbo.usp_PCTP_LotNoLayoutLocal_Assert @LayoutId` makes a DB57 procedure fail on an unknown layout instead of guessing offsets. Nothing on DB57 reads MES.
- `MES.ufn_FVN_LotNo_IsWellFormed(@LayoutId,@LotNo)`: exact-length check (the inline reader still truncates silently). Used by the diagnostic; writers are unchanged.
- The ledger row is written last, after post-checks.


### Migration 170 - delivery session read model SourcePayload

Apply after 143. Adds `MES.FVN_DeliverySessionLine.SourcePayload` to the session read-model result so the delivery UI can restore order metadata (Cửa/Truyền/Xe/Hộp/Gear/Đơn vị) without adding duplicate columns to the canonical line table.

### Migration 171 - FVN merge-LOT label staging and report

Apply after 170. Replaces the unavailable Bravo `Usp_gheplotPrint` dependency with Site + machine-scoped FVN staging (`dbo.FVN_DeliveryGhepLotPrintTmp`), a typed line table and the procedures `dbo.usp_FVN_Delivery_StageGhepLotPrint` / `dbo.usp_FVN_Report_MergeLotLabel`. It does not recreate the old Bravo objects.

### Migration 172 - delivery scan LOT-key boundary guard

Apply after 169, 170 and 171. Repairs only the LOT predicate in `MES.usp_FVN_Delivery_ScanAndAllocate`; it does not change QR classification, C# parsing, FIFO ordering, reservations, Handling Unit claims, or stored LOT data.

- EXTERNAL RAW/PACK LOTs remain opaque and require exact value + exact stored length. A supplier LOT of 19 characters remains 19 characters.
- GENERATED LOTs are matched through the candidate MaterialLot's stored `LotLayoutId`. The stored LOT must have exactly the total segment width of that layout.
- Compatibility is retained for a scanned key that ends on a complete configured segment boundary and includes GEAR (including the legacy 13-character key), or the full LOT.
- The optional printed-label suffix is accepted only when it is exactly eight numeric characters (Counter(4)+Quantity(4)). Arbitrary extra characters, a partial segment, or a nonnumeric suffix no longer match.
- SQL uses `DATALENGTH()/2` for strict nvarchar length checks; this avoids SQL Server's trailing-space behavior and does not assume every LOT is 20 characters.

The migration requires the layout-aware scan predicate installed by 166 and writes its ledger row only after the procedure definition passes post-checks. For the current recovery state with migrations through 169 recorded, apply 170, then 171, then 172. Do not rerun 163, 164 or 166. The manual `pctp-mes-migration-chain` workflow still defaults to `stop_at=169`; set `stop_at=172` when dispatching it to include this migration.


### Migration 173 - IFS Production Line by Part sync and plan upload part-to-line gate

Apply after 075 and 097. Adds the read-only mirror `IFS.FVN_ProductionLinePart` (key `SiteCode, ProductionLineCode, PartNo`) fed by the new sync entity `PRODUCTION_LINE_PART` (`IFSAPP.PRODUCTION_LINE_PART`; staging: `SiteCode` = CONTRACT, `PartNo` = PART_NO, `AlternativeNo` = PRODUCTION_LINE) and applied by `IFS.usp_ApplyProductionLinePartBatch` (`IFS.usp_ApplySyncBatch` is not modified). Rows removed in IFS are flagged `IsPresentInIfs = 0`, never deleted. `MES.vw_FVN_ProductionLinePartStatus` shows the part count per line.

`MES.usp_FVN_ProductionPlan_ImportRow` is patched (same anchor technique as 075) so SQL refuses a plan line whose `ProductPartNo` is not assigned to the selected line: error 59201 when the line has no synchronized part list (fail closed; synchronize `PRODUCTION_LINE_PART` first), 59202 when the part is not on the line. The C# service and both upload screens check the same rule first and list every offending part code.

Verify in IFS that `IFSAPP.PRODUCTION_LINE_PART` exposes `CONTRACT`, `PART_NO` and `PRODUCTION_LINE` before the first sync; the screen's data source view is `PRODUCTION_LINE_DISTINCT_PART` (package `PRODUCTION_LINE_PART_API`). To include this migration in the manual `pctp-mes-migration-chain` workflow, set `stop_at=174` (the new default).

### Migration 174 - IFS map center card for Production Line by Part

Apply after 173. Adds the read-only view `MES.vw_FVN_ProductionLinePartMapHub` (same columns as the other map-hub views) used by stage card "12 MÃ HÀNG THEO CHUYỀN" in the IFS map center: Total = lines of the Site usable for plans (active IFS line + active LOT mapping), Mapped = lines with at least one synchronized part, Pending = lines whose plan upload is refused until `PRODUCTION_LINE_PART` is synchronized. No table is changed.

### Migration 175 - MES override layer for Production Line by Part (PC-TP only)

Apply after 173 and 174, in FVN_PCTP. `IFS.FVN_ProductionLinePart` stays a read-only IFS mirror; nothing is ever written back to IFS and synchronization never touches the new tables. Adds `MES.FVN_ProductionLinePartOverride` (ALLOW = part allowed on the line although IFS does not list it, BLOCK = part refused although IFS lists it; a reason is mandatory), the append-only `MES.FVN_ProductionLinePartOverrideAudit`, the view `MES.vw_FVN_ProductionLinePartEffective` (IFS rows + overrides, `IsEffective` is the answer), and the procedures `MES.usp_FVN_ProductionLinePartOverride_Set` / `_Remove`. `MES.usp_FVN_ProductionPlan_ImportRow` (patched by 173) now reads the effective view instead of the IFS mirror (SQL errors 59201 / 59202 are unchanged and still fail closed), and `MES.vw_FVN_ProductionLinePartStatus` / `MES.vw_FVN_ProductionLinePartMapHub` count effective parts. Registers function `MES.PRODUCTION_LINE_PART` (VIEW / CREATE, scope SITE), carried forward from `MES.PRODUCTION_LINE_SETUP`. UI: menu "④b Mã hàng theo chuyền" and the action in map center card 12 (`FormProductionLinePart`). To include it in the manual `pctp-mes-migration-chain` workflow, set `stop_at=175` (the new default).

### Migration 176 - Delivery scan follows the 3-layer part model

Apply after 175, in FVN_PCTP, **before** running the matching application build (the QR scan grid reads `MES.FVN_DeliveryScan.CustomerQrPayload`). `MES.usp_FVN_Delivery_ScanAndAllocate` is patched in place: the customer-label PartNo is also accepted when `MES.fn_FVN_DeliveryPartCheck` returns MATCH for the line factory part (Cross Reference -> Sales Part -> Inventory Part) or when it differs from the line CustomerPartNo only by '-' / spaces. Adds `MES.usp_FVN_Delivery_SetScanCustomerLabel`. If the application login is granted EXECUTE per procedure, grant it on the new one. To include it in the manual `pctp-mes-migration-chain` workflow, set `stop_at=176` (the new default).

### Migration 177 - MES override layer for IFS Sales Part and Sales Part Cross Reference (PC-TP only)

Apply after 176, in FVN_PCTP. `IFS.FVN_SalesPart` and `IFS.FVN_SalesPartCrossReference` stay read-only IFS mirrors; nothing is written back to IFS and synchronization never touches the new tables. Adds `MES.FVN_SalesPartOverride` (key Site + CatalogNo; ALLOW = use the Sales Part with the stated factory part, BLOCK = ignore the IFS row) and `MES.FVN_SalesPartCrossRefOverride` (key Site + CustomerNo + CatalogNo + CustomerPartNo; ALLOW = accept this customer code, BLOCK = ignore the IFS row), their append-only audit tables, the admin views `MES.vw_FVN_SalesPartEffective` / `MES.vw_FVN_SalesPartCrossReferenceEffective`, the runtime views `MES.vw_FVN_SalesPartRuntime` / `MES.vw_FVN_SalesPartCrossReferenceRuntime` (same columns as the mirrors, only usable rows) and the validated procedures `MES.usp_FVN_SalesPartOverride_Set/_Remove` and `MES.usp_FVN_SalesPartCrossRefOverride_Set/_Remove` (errors 59330-59349, reason mandatory).

`MES.fn_FVN_StockPartCandidates` (106 + 120) is patched in place to read the runtime views, so `MES.fn_FVN_DeliveryPartCheck` (delivery QR scan, migration 176) and `MES.usp_FVN_DeliveryPartKey_Resolve` follow the overrides; the migration fails (59351-59354) instead of guessing when the function text differs. Objects still reading the IFS mirrors: 097 status / resolve views, 098, 101, 103-105, 120 audit views, 122. A MES-only (CustomerNo, CatalogNo) pair cannot be stored in `dbo.FVN_LUUPHIEUGIAOHANG` while `FK_FVN_LUU_CrossRef` (migration 100) exists; the screen warns. Registers function `MES.SALES_PART_OVERRIDE` (VIEW / CREATE, scope SITE; VIEW and data scopes copied from `MES.IFS_MAP_CENTER`). UI: menu "⑧ Mã bán / Mã khách IFS", map center cards 09 and 10 (`FormSalesPartManagement`), button "KIỂM TRA MÃ TEM". Diagnostic: `Diagnostics/177_diagnose_customer_label_part.sql`. Grant EXECUTE on the four new procedures if the application login is granted per procedure.

### Migration 178 - Gear and production shift definitions from Bravo (B20Gear, B20Shift)

Apply after 177, in FVN_PCTP. `MES.FVN_ProductionShift` (033) is kept as the single shift table (plan upload, LOT scope check 160 and the shift lookups read it); its `StartTime` / `EndTime` become NULLable (both NULL, or both set and different) because Bravo `B20Shift` has no times. New procedures, all with `@DryRun = 1` by default for the imports: `MES.usp_FVN_ProductionShift_ImportBravo @SiteCode` (Site scoped; only name / active flag are synchronised, maintained times are never overwritten), `MES.usp_FVN_Gear_ImportBravo` (global `dbo.FVN_Gear`; skips non-integer codes, names over 20 characters and duplicate names), `MES.usp_FVN_ProductionShift_Save`, `MES.usp_FVN_Gear_Save`. Registers SEC functions `MES.PRODUCTION_SHIFT_SETUP` (Site scope) and `MES.GEAR_SETUP`, carrying forward the VIEW / CREATE grants of `MES.PRODUCTION_LINE_SETUP`. Screen: IFS map menu "④a Khai báo Ca sản xuất & Gear (đồng bộ Bravo)". The Bravo database name comes from appSettings `BravoDatabase` (default `B7R2_FCC`) and must be on the same SQL Server instance.
### Migration 179 - One customer code can map to several Sales Parts (1 mã khách : N mã bán) in PC-TP

Apply after 177, in FVN_PCTP. IFS Cross Reference refuses a second Sales Part for the same customer code, so PC-TP now allows it through the 177 override layer: `MES.usp_FVN_SalesPartCrossRefOverride_Set` no longer throws 59347 ("IFS maps the same customer code to a different Sales Part"); the new 59355 only refuses an ALLOW that IFS already gives (same customer + Sales Part + code ignoring `-` / spaces). New view `MES.vw_FVN_SalesPartCrossReferenceAdmin` = the 177 effective view + `CatalogCountForKey` (distinct effective Sales Parts for the same customer code); the 177 effective / runtime views and the delivery gate (`MES.fn_FVN_StockPartCandidates` -> `MES.fn_FVN_DeliveryPartCheck`) are unchanged, and already return one candidate factory part per Sales Part for the FCC label to choose from. IFS sync only MERGEs `IFS.*`, so overrides are never overwritten. Screen `FormSalesPartManagement`: STT column, "Số mã bán / mã khách" column, and "THÊM / CHẶN" on the Cross Reference tab keeps the customer + customer code of the focused row so a second Sales Part can be added. `FK_FVN_LUU_CrossRef` (migration 100) is unchanged: it still needs the (Customer, CatalogNo) pair to exist in IFS. Rollback: `Rollback/179_ROLLBACK.sql`.


### Migration 180 - ALLOW re-opens a customer code that PC-TP BLOCKed

Apply after 179, in FVN_PCTP. Only `MES.usp_FVN_SalesPartCrossRefOverride_Set` is altered. Before: choosing ALLOW on an IFS Cross Reference row that PC-TP had BLOCKed failed with 59346 ("IFS already lists this customer code ..."), so the row stayed `MES_BLOCK` and the delivery screen kept saying the customer code has no IFS Cross Reference / Sales Part. Now ALLOW on a row IFS lists (customer code compared ignoring `-` / spaces / case) deletes the PC-TP BLOCK (row returns to `SourceCode = IFS`) and writes an audit row (`REMOVE`, `BLOCK`, reason = new reason + old BLOCK reason); with no BLOCK it still throws 59346; 59355 is no longer thrown. ALLOW of a code IFS does not list (1 customer code : N Sales Parts, migration 179) and BLOCK are unchanged. Overrides stay in `MES.FVN_SalesPartCrossRefOverride`; IFS sync only MERGEs `IFS.*`, so a re-sync never overwrites a PC-TP row and never un-blocks a BLOCKed IFS row. Screen: the dialog hint explains "ALLOW re-opens a BLOCKed row" and the status line says "Đã mở lại mã khách". Rollback: `Rollback/180_ROLLBACK.sql`.

### Migration 181 - REPAIR: "Could not find stored procedure 'MES.usp_FVN_ProductionPlan_Firm'"

Apply after 180 (needs 033, 036 and the base generator `MES.usp_FVN_GenerateComponentDemand`), in FVN_PCTP. The "Chot ke hoach" button (`ProductionWorkflowRepository.Transition`, PLAN -> FIRM, ToStatus 20) calls `MES.usp_FVN_ProductionPlan_Firm`, which only migration 038 creates. 038 cannot install on a database that already has 034: it runs `CREATE PROCEDURE MES.usp_FVN_GenerateComponentDemandV2`, which 034 created first (error 2714, the 038 transaction rolls back), or the `'038'` registry row was inserted by hand / the DB was restored without the objects (039, 046 and 047 only check that row, so they still ran). Re-running 038 is therefore a no-op or fails again. 181 is object-based (not gated by the `'038'` row) and can run more than once: it creates-or-alters `MES.usp_FVN_GenerateComponentDemandV2` (idempotent wrapper over the 033 / 096 generator), `MES.usp_FVN_ProductionPlan_Firm` and `MES.tr_FVN_ProductionPlan_GenerateComponentDemand` with the 038 bodies, verifies them, then records `'181'`. Tables, the 036 transition engine and the application are unchanged. After it, a FIRM may still be refused for data reasons: 53407 (no effective IFS BOM for the product / plan date), 53408 (several effective BOM alternatives), 53409 (BOM without usable inventory components for the Site). Rollback: `Rollback/181_ROLLBACK.sql`.

### Migration 182 - REPAIR: "CHECK constraint CK_MES_Plan_Status" when pressing "Chot ke hoach"

Apply after 181 (needs 036), in FVN_PCTP. Migration 002 created `CK_MES_Plan_Status` as `Status IN ('IMPORTED','VALIDATED','RELEASED','CLOSED','CANCELLED')` and `CK_MES_Order_Status` as `Status IN ('CREATED','RELEASED','RUNNING','COMPLETED','CLOSED','CANCELLED')`, while the 036 workflow (`MES.usp_FVN_ProductionWorkflow_Transition`) writes `'FIRM'` on a plan and `'PAUSED'` on an order; nothing ever widened them, so FIRM (after 181 made the procedure exist) failed with "The UPDATE statement conflicted with the CHECK constraint CK_MES_Plan_Status" and the whole transaction, including the generated component demand, rolled back. 182 re-creates both constraints (same names, `WITH CHECK`, trusted) with the extra value; it only widens, changes no data, is idempotent and is not gated by the registry. Rollback: `Rollback/182_ROLLBACK.sql` (refuses while a plan is FIRM or an order is PAUSED).

### Migration 184 - Component request = BOM minus WIP stock, requested from PART

Apply after 183, in FVN_PCTP. Before: `NetRequiredQty` was `RequiredQty - PART stock` (033 / 096 / 034), so the Control Tower BOM grid showed "Ton kho PART" and "Can cap" = the whole BOM, which does not match what the production side must ask the PART warehouse for. Now `Need = RequiredQty - max(0, WIP stock - IssuedQty)` for `SupplyMode = 'BUY'` lines (issued goods already sit in WIP stock, so they are not subtracted twice; consumed goods are not requested again). Adds `WipAvailableQty` on `MES.FVN_ComponentDemandLine`, `MES.fn_FVN_ComponentDemandNet`, `MES.usp_FVN_ComponentDemand_RefreshNet`, trigger `MES.tr_FVN_ComponentDemandLine_NetAgainstWip` (new demand lines are netted against WIP at FIRM), and alters `MES.usp_FVN_ComponentDemand_ListV2` (refreshes, returns `WipStockQty`) and `MES.usp_FVN_ComponentRequest_Create` (refreshes against WIP right before the request is created). Existing open demands are recalculated by the migration. `MES.usp_FVN_ComponentIssue_Post` and the 183 allocation trigger are unchanged. Rollback: `Rollback/184_ROLLBACK.sql`.


### Migration 185 - Production order can start while component request is being fulfilled

Apply after 184, in FVN_PCTP. Removes the old MES.tr_FVN_ProductionOrder_RequireFulfilledDemand gate installed by 048. A FIRM plan can create its production order while the production-side component request is still open and the warehouse is progressively scanning cartons from 20-PART to 30-WIP. This does not relax stock issue validation: the issue procedure still checks demand, FIFO, source/destination areas, available quantity and idempotency. SQL Server 2016 RTM compatible.

### Migration 186 - Component carton QR issue, one handover slip, and production carton consumption

Apply after 185, in FVN_PCTP. Requires migrations 155, 156, 183, 184 and 185, plus canonical inventory, FIFO, rack/slot and production execution objects.

- Adds MES.FVN_HandlingUnitMaterialEvent as a carton trace subledger linked to the canonical MES.FVN_InventoryTransaction and production execution event. It is not a second inventory balance or quantity source.
- Adds MES.usp_FVN_ComponentIssue_ResolveHandlingUnit and MES.usp_FVN_ComponentIssue_PostHandlingUnit. Warehouse scans the exact FVN-HU: carton QR, confirms source PART rack/slot and destination WIP slot, and posts each carton line through the existing canonical PART → WIP issue procedure. SQL enforces the canonical FIFO key both when the warehouse posts a carton from PART to WIP and when production consumes a carton from WIP.
- Handover slip number is stable per ProductionPlanLineId (WIP-<plan line>). Every carton, LOT, issue round and top-up for that plan line appends to the same MES.FVN_ComponentIssue / MES.FVN_ComponentIssueLine slip. MES.usp_FVN_ComponentIssue_PrintHandoverSlip returns all LOT/carton rows, required quantity, cumulative issued quantity, remaining shortage, rack/slot, operator and time for print preview.
- Adds MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit. Production scans the same carton QR when material is actually used; the wrapper validates the exact HU remaining quantity at the selected 30-WIP slot, checks that the carton was handed over for the same production plan line, then calls the existing production consumption procedure. The result returns both carton remaining quantity at that slot and total WIP.
- Adds MES.vw_FVN_HandlingUnitWipBalance for per-carton remaining WIP and not-yet-issued PART quantity, plus MES.usp_FVN_HandlingUnit_GetMaterialBalance so the warehouse queue refreshes the same carton immediately after each posting. The event subledger is append-only; corrections must be new events.
- MES.usp_FVN_HandlingUnit_WipOpeningBalance is a one-time warehouse cutover attribution for cartons already physically in WIP before migration 186. It only attributes counted carton quantities to existing canonical WIP balance; it does not post a receipt, movement or production WIP-receiving scan.
- Diagnostic: Diagnostics/ComponentHandlingUnitWipReconciliation.sql. Run it after migration 186. Any NEEDS_CARTON_OPENING rows must be reconciled by the warehouse before production begins carton-level consumption; any BLOCK row is a data inconsistency and must be corrected before use.

The production screen opens a Demand Review session; the production controller can adjust each BUY line's approved quantity and must submit the review before a ComponentRequest is created. Submit re-nets current WIP and open requests under SQL locks. Direct calls to MES.usp_FVN_ComponentRequest_Create are blocked. The warehouse issue screen scans multiple cartons in one queue and prints/reprints the consolidated handover slip. There is no production-side WIP Receiving scan step. All new SQL remains SQL Server 2016 RTM compatible; no CREATE OR ALTER is used.

### Migration 187 - Production review gate and effective TRACKED / VIRTUAL policy

Apply after 186 in FVN_PCTP. FIRM continues to create the BOM Demand only; it does not create a ComponentRequest. The production execution screen opens a review session, shows outstanding BUY demand after WIP and open-request netting, allows approved quantities to be reduced with a required reason, and creates a request only after the controller submits. Submission recalculates shortage against current WIP/open requests and rejects quantities that now exceed the current shortage. Reduced quantities remain outstanding for a later review/top-up round. Direct MES.usp_FVN_ComponentRequest_Create is disabled in SQL and the service layer.

Also adds MES.FVN_ProductionPartTrackingPolicy, effective-dated by Site / optional ProductionLine / optional Operation / Part, with TRACKED or VIRTUAL mode and audit history. MES.fn_FVN_ProductionPartTrackingMode resolves the most specific effective policy. The configuration screen is opened beside Production Line Setup. Recursive BOM expansion and virtual consumption are the next migration phase; migration 187 does not yet change the current one-level BOM generator or the carton ledger event types. Diagnostic: Diagnostics/ComponentDemandReviewAndTrackingPolicy.sql. SQL Server 2016 compatible; no CREATE OR ALTER.


### Migration 188 - Explicit NO_TRACK mode and TRACKED fallback

Apply after 187 in FVN_PCTP. Expands `MES.FVN_ProductionPartTrackingPolicy.TrackingMode` to `TRACKED`, `VIRTUAL`, and `NO_TRACK`. These are three distinct behaviors: NO_TRACK is not virtual consumption and must never cause automatic/estimated consumption at the operation. The policy resolver now always returns a row: the most-specific effective policy, or `TRACKED` when no active policy matches. Deactivating a policy through `MES.usp_FVN_ProductionPartTrackingPolicy_Deactivate` preserves its audit history and immediately restores TRACKED fallback for that scope. The production tracking setup screen exposes NO_TRACK and the deactivate action.

A SQL guard refuses insertion/update of production ComponentRequest lines for a NO_TRACK part. This prevents the existing production Demand Review route from accidentally sending NO_TRACK replenishment to the warehouse. **This migration is a policy and safety-gate slice only:** it does not yet implement the warehouse-owned replenishment queue/direct carton issue for NO_TRACK. That next step must post real 20-PART inventory movements through the canonical inventory ledger and must not fabricate a quantity balance at the untracked operation. Do not treat NO_TRACK as complete until that warehouse flow is installed. SQL Server 2016 RTM compatible; no CREATE OR ALTER.

### Migration 190 - Order materials from the recursive demand, explicit MAKE criterion, generator hardening

Apply after 189 in FVN_PCTP. `usp_FVN_ProductionOrder_CreateFromPlan` now builds `FVN_ProductionOrderMaterial` from `FVN_ComponentDemandExpansion` (BUY_LEAF / MAKE_TRACKED / NO_TRACK_LEAF) instead of the single-level IFS BOM, so an A -> B(VIRTUAL) order carries LK1 (with `VirtualParentPartNo` and `VirtualOperationNo`) and no row for B. LK1 still goes PART -> WIP -> CONSUME_FROM_WIP; no `CONSUME_VIRTUAL` event type is added and B never gets WIP stock. A plan line without demand is refused (58941); demand generated before 189 falls back to one row per demand line.

A part is MAKE_TRACKED only with an active legacy `FVN_ProductionPartPolicy` row, or an effective BOM plus (a `BomTypeDb` flagged in the new `FVN_ProductionBomTypeConfig`, or an explicit TRACKED policy). The config table ships empty: fill it from `Diagnostics/ComponentDemandMakeClassification.sql` before relying on BOM-only classification. New guards: 58936 (leaf without IFS inventory part), 58937 (same part MAKE in one branch and BUY/NO_TRACK in another). Adds `MES.fn_FVN_ComponentDemandLineShortage` (single shortage formula, not yet wired into 183/184/187) and `MES.vw_FVN_ComponentDemandPolicyDrift` (open demand whose stored mode differs from today's policy; demand is intentionally not recomputed).

Rollback: `Rollback/190_ROLLBACK.sql`, then `Rollback/189_ROLLBACK.sql`; `Rollback/185_ROLLBACK.sql` added. Rollbacks for 186-188 are still missing. Contract test: `09_Tests/MES/02_MES_RecursiveBomDemand_ContractTest.sql`.

### Migration 191 - Demand review shows the VIRTUAL parent

Apply after 190 in FVN_PCTP. `MES.usp_FVN_ComponentDemandReview_Open` returns one extra trailing column, `VirtualParentPartNos` (distinct virtual parents, comma separated, NULL when consumed at product level or for demand generated before 189). Nothing else in the review changes. Rollback: `Rollback/191_ROLLBACK.sql`.


### Migration 194 - MAKE/BUY from IFS Accounting Group

Apply after 193 in FVN_PCTP. Adds `MES.FVN_ProductionAccountingGroupConfig` (AccountingGroup -> BUY/PART or MAKE/WIP|FG, seeded with the 7 IFS groups, editable) and `MES.vw_FVN_ComponentPartClassification`; `usp_FVN_GenerateComponentDemand` treats a part whose Accounting Group is configured MAKE as a semi-finished part (leaves the PART request list). Demand already generated is NOT recomputed: cancel and regenerate the plan line. Run `Diagnostics/ComponentPartClassification.sql` first. Rollback: `Rollback/194_ROLLBACK.sql`.

### Migration 199 - Fence dbo.FVN_STOCKTP.SLCONLAI

Apply in FVN_PCTP after 172 (independent of 173-198). Adds trigger `dbo.TR_FVN_STOCKTP_NoQuantityWrite`: changing `SLCONLAI` to a different non-zero value raises 59110; other columns (including `SLCONLAITMP`) are untouched. Controlled escape for data migration: `sp_set_session_context N'FVN_STOCKTP_QTY_UNLOCK', N'1'`. **Before applying**, resolve the two writers that use the bare name `STOCKTP` (see `INVENTORY_CANONICAL_CUTOVER_STATUS.md`). Verify on a copy with rows: `Diagnostics/199_VerifyStockTpQuantityFence.sql`. Rollback: `Rollback/199_ROLLBACK.sql`. Not executed.

### Migration 200 - Receiving register quantity from the ledger

Apply in FVN_PCTP after 015, 025 and 135. `ALTER VIEW dbo.vFVN_STOCKTP`: `SLNHAP` becomes the sum of `PROD_RECEIPT` / `NHAP_TP` ledger entries per `MaterialLotId` (rows without a `MaterialLotId` keep the table value). All other columns are unchanged. Run `Diagnostics/200_StockTpReceiptRegistryReconcile.sql` first. Rollback: `Rollback/200_ROLLBACK.sql`. Not executed.


### Migration 204 - MES stocktake for PART / WIP / FG

Apply after 025, 127, 129 and 135 in FVN_PCTP. Adds the stocktake document lifecycle `COUNTING → SUBMITTED → APPROVED → POSTED` (with REJECTED / CANCELLED paths), immutable snapshot/count evidence, audit events, and the summary view. Scope is resolved from Site + Area + optional Warehouse through active physical Slot → MES Location mappings; duplicate Slots mapped to the same LocationNo do not multiply canonical quantity. A0 virtual slots are excluded.

Approved non-zero variances post `ADJUST_IN` / `ADJUST_OUT` through `dbo.usp_FVN_PCTP_PostStockMovement`; the resulting InventoryTransactionId is stored on the line. The procedure uses one outer transaction so a failed line rolls back the complete posting. Negative adjustments are refused when the counted quantity would be below ReservedQty or when the canonical posting procedure cannot take the variance from available quantity. Approver must differ from every counter (four-eyes).

Important operational limitation: this first slice captures a snapshot but does not globally freeze other inventory movements. Run counts in a controlled count window and reconcile movement activity since SnapshotAtUtc before approval. The first UI counts LOTs already present in the canonical balance snapshot; unknown/unregistered LOT discovery and scan-based line creation are follow-up work. Do not interpret the snapshot as a physical movement lock.

Application code: `MesStocktakeRepository` and `FormMesStocktake`; menu entry is shown under the component/warehouse group and is gated by `WAREHOUSE.STOCK_VIEW`. Create requires `WAREHOUSE.STOCK_ADJUST.CREATE`; count/submit/cancel require `WAREHOUSE.STOCK_ADJUST.EDIT`; approval/post requires `WAREHOUSE.STOCK_ADJUST.APPROVE`; all operations enforce Area data scope in the form. Grant these permissions and PART/WIP/FG scopes before enabling the menu. SQL Server 2016 RTM compatible; no `CREATE OR ALTER`.


### Migration 205 - Stocktake hardening (drift guard, unexpected lines, four-eyes)

Apply in FVN_PCTP after 204. Adds `MES.vw_FVN_StocktakeLineDrift` (snapshot `ExpectedQty` vs current ledger balance), `MES.FVN_StocktakeLine.IsUnexpected`, event types `REBASED` / `LINE_ADDED`, and procedures `usp_FVN_Stocktake_Rebase` and `usp_FVN_Stocktake_AddLine`; re-creates `Submit`, `Reject` and `ApproveAndPost`.

- Drift guard: `Submit` (58432) and `ApproveAndPost` (58457) refuse when any line's ledger balance differs from its snapshot, because the posted adjustment is `Counted - Expected`. Resolve with Reject → Reopen → `Rebase` (resets only drifted lines, picks up stock that appeared, stamps a new snapshot time) → recount. This detects drift; it does not freeze movements. A movement landing between the drift check and posting inside `ApproveAndPost` is still possible; `usp_FVN_PCTP_PostStockMovement` validates availability for the ADJUST_OUT leg.
- Unexpected stock: `AddLine` records a counted line for a lot/location not in the snapshot (lot must already exist in `MES.FVN_MaterialLot`, location must belong to the stocktake's Area/Warehouse, reason is mandatory). Stock found at the wrong location is handled by adding the line at the right location and counting the wrong location down.
- Four-eyes: the approver/rejecter must not be the creator, the submitter, nor anyone who counted or added lines at any time (taken from `FVN_StocktakeEvent`, so overwriting `CountedBy` cannot bypass it).
- One open stocktake per Area/Warehouse overlap is enforced in `usp_FVN_Stocktake_Create` (migration 204 revision, app lock + open-status check).

Application: `FormMesStocktake` now checks the WAREHOUSE data scope for the selected stocktake (and hides "all warehouses" for warehouse-scoped users), and adds Reopen, Rebase, Add-line, History, Excel export, scan-to-locate and row highlighting (drift / below reserve / variance / unexpected). Tests: `StocktakeMigrationContractTests`.

Stocktake UI follow-up (application only, no migration): blind-count mode (design §7.3; expected/variance/reserve columns and variance colours hidden, switch-off only for users with `WAREHOUSE.STOCK_ADJUST.APPROVE` in the Area; this is a UI guard, not a server-side one), variance-only filter for review (design §7.4, disabled while blind), scan-to-locate no longer selects the first row matching a single token (needs LOT or PART match, Location only narrows, ambiguous scans select nothing), the grid keeps the focused line and scroll position after saving a count, and the counted-quantity box is cleared after each save so a previous quantity is never reused.


### Migration 206 - Stocktake controls (freeze, SQL permission, variance policy, Excel import)

Apply in FVN_PCTP after 205, in a quiet window (it creates a trigger on `MES.FVN_InventoryTransaction`). Not executed; run it on a copy first. Rollback: `Rollback/206_ROLLBACK.sql` (restores the 204/205 procedures, keeps data tables and columns). Design: `docs/WMS_STOCKTAKE_DESIGN.md` section 10. Diagnostic: `Diagnostics/206_StocktakeControlsVerify.sql`.

- **Freeze.** `Freeze` / `Unfreeze` block every MES ledger movement at the Locations of the stocktake's Area/Warehouse (error 58500) until reopened. `ApproveAndPost` holds the freeze row, which closes the drift-check/posting race noted in 205. Count, import, confirm-match, add-line, submit and approve now require an active freeze (policy `RequireFreeze`). Existing COUNTING stocktakes need "Đóng kho" once after this migration.
- **SQL-side permission.** All stocktake procedures re-check function/action and Area/Warehouse scope from `SEC` using `@ActorCode`. Submit and Cancel stay on EDIT. New functions `WAREHOUSE.STOCKTAKE_FREEZE`, `_UPLOAD`, `_POLICY` are granted to roles that already hold `STOCK_ADJUST.APPROVE` (freeze, confirm match) or `.EDIT` (upload); policy only to SYSTEM_ADMIN. To disable the SQL check in an emergency: `UPDATE MES.FVN_StocktakePolicy SET EnforceSqlPermission=0 WHERE SiteCode=N'<site>'`. `@ActorCode` is still client-supplied.
- **Variance policy.** `MES.FVN_StocktakePolicy` (seeded per active site: recount above 2%, different recounter, reason on every non-zero variance, freeze required). Existing counted lines that already exceed the threshold become "recount required" and a SUBMITTED stocktake with such lines must be rejected and reopened.
- **Operations.** Excel count import (`ImportCounts`, table-valued parameter), bulk confirm match (`ConfirmMatch`), bulk variance reasons (`SetVarianceReason`), count sheet print and Excel template in `FormMesStocktake`. Event types added: FROZEN, UNFROZEN, IMPORTED, CONFIRMED_MATCH, REASON_SET.

### Migration 207 - Stocktake: exempt added lines from recount (policy flag)

Apply in FVN_PCTP after 206. Adds `MES.FVN_StocktakePolicy.ExemptAddedLines bit NOT NULL DEFAULT 0` and re-creates `MES.fn_FVN_StocktakePolicy`, `MES.vw_FVN_StocktakeLineControl` and `MES.usp_FVN_Stocktake_SetPolicy` (new last parameter `@ExemptAddedLines bit = NULL`, NULL keeps the current value). Default 0 keeps the strict 206 behaviour: a line added with "Thêm dòng ngoài snapshot" has expected 0, is 100% off and must be recounted by another person. With the flag on, such lines (`IsUnexpected=1`) are not forced to recount; the variance reason is still mandatory at approval. The application does not need 207 (it needs 206). Rollback: `Rollback/207_ROLLBACK.sql`.

Deployment notes for the stocktake screens (no new migration):
- Apply 204 -> 205 -> 206 (and optionally 207) BEFORE deploying the new application build: `FormMesStocktake` now checks that migration 206 is installed and closes with a clear message otherwise (the `ListLines` query reads 206 columns/views).
- Permissions for `WAREHOUSE.STOCKTAKE_FREEZE`, `_UPLOAD`, `_POLICY` are loaded into the session at login: users must sign out and in again after the grants.
- Counters normally hold only `STOCK_ADJUST.EDIT` and cannot close the warehouse. Workflow: the approver (with `STOCKTAKE_FREEZE.CONFIRM`) closes the warehouse first, then counting, import, add-line, confirm-match and submit are allowed. The screen explains this instead of showing the raw SQL error 58504.
- New read-only screens (same permission and Area/Warehouse scope as the stocktake screen, `WAREHOUSE.STOCK_VIEW`): "MES Control Tower - Dòng chảy kiểm kê kho" and "Quản lý luồng dữ liệu kiểm kê". Variance, drift and missing-reason counts are shown only to users with `WAREHOUSE.STOCK_ADJUST.APPROVE` in the Area.
- Known limit (unchanged): SQL-side permission checks use `@ActorCode` sent by the client over one SQL login. See design doc section 10.

### Migration 208 - Stocktake review fixes

Apply after 207, before the application build that reads it (`MesStocktakeRepository.RequiredMigration` is now `208`: the screen calls `MES.usp_FVN_Stocktake_ListLines` and refuses to open without it). 207 stays optional for the application.
- **Freeze released automatically.** `ApproveAndPost` (POSTED) and `Cancel` (CANCELLED) release `MES.FVN_StocktakeFreeze` in the same transaction and log `UNFROZEN`. Before, a forgotten "Mở kho" left the trigger blocking every movement at those Locations (error 58500). The migration also releases freezes still held by already POSTED / CANCELLED stocktakes (`UnfrozenBy = 'MIGRATION 208'`); rollback does not re-freeze them.
- **ActorCode is trimmed** in ApproveAndPost, Reject, Reopen, Cancel, Create, Rebase, AddLine (the four-eyes comparison used the raw value).
- **Cancel of a SUBMITTED stocktake needs APPROVE** (like Reject); COUNTING / REJECTED keep EDIT.
- **Blind count in SQL.** Expected / Variance / current on-hand / drift / variance % are returned only to an ActorCode holding `STOCK_ADJUST.APPROVE` in the stocktake scope who asked for them; the counter's data set no longer contains them (drift is a 0/1 flag). Still subject to the ActorCode limit below.
- **Thresholds consistent:** percentage and quantity are both "exceeds" (`>`).
- Migration headers (206 and 208) check all nine `SEC.*` tables the stocktake functions read.
- Diagnostics: `Diagnostics/StocktakePolicyReview.sql` (per Site / Area effective policy, strict defaults flagged) and `Diagnostics/StocktakeFreezeTriggerCost.sql` (cost of the ledger fence while a freeze is active). Run both on a copy before go-live.
- Unchanged limit: SQL permission checks trust the `@ActorCode` sent by the client over a single SQL login.

### 214 - Component carton label integrity
Apply after 213, in FVN_PCTP. Only `MES.usp_FVN_ComponentPO_LabelData` is altered: `Seq` (Stt on the label) is counted over every LOT of the PO line, cancelled ones included, so cancelling a LOT never renumbers the labels already stuck on cartons; new columns `FirstPrintedAtUtc` (first INITIAL_PRINT, used for the stable print hour on reprints) and `LotStatus` are appended. App side: overflow warning before printing, "printed completely?" confirmation before the print is logged, and a warning when `usp_FVN_ComponentPO_LabelLog` logs fewer first prints than labels printed (another user printed the same labels). Rollback: `Rollback/214_ROLLBACK.sql`.

### 215 - Component label print claim + grants for 211
Apply after 214, in FVN_PCTP, before the application build that calls `usp_FVN_ComponentLabel_Reserve`. Two users printing the first copy of the same PO labels at the same time no longer both get the same labels: the app reserves the unprinted LOTs / pallets (15 min) before the preview; whoever reserves second gets only the rest (or a message that someone else is printing). REPRINT is unchanged. `LabelLog` / `PalletLabelLog` take an optional `@ClaimToken`. Also grants EXECUTE on `usp_FVN_ComponentPO_ImportV2` and the table type `FVN_ComponentPoImportLineV2` (missing since 211) to role `MES_Operator`; the last result set lists who really holds EXECUTE - the application login must be a member of that role or be granted directly.


### Migration 225 - exception-flow LOT -> MaterialLotId, replacement link, component LOT trace to delivery

Apply after 224 (requires 018, 034, 095, 129). Adds `FVN_PhieuTraHangCT.MaterialLotId` (+FK/index); AFTER INSERT/UPDATE triggers `tr_<table>_ResolveMaterialLot` on the return / defect / rework / compensation / QT-Chung tables fill `MaterialLotId` only when it is NULL, the LOT is a single token (no `,`) and `dbo.ufn_FVN_ResolveMaterialLotId(..., 1)` finds exactly one MES lot; a batched back-fill applies the same rule. Composite LOT strings stay NULL by design. Adds `MES.vw_FVN_LotReplacementLink` (original LOT -> replacement LOT, ticket level) and `MES.usp_FVN_ComponentLot_TraceToDelivery` (component LOT -> finished LOT -> delivery rows). Run `Diagnostics/225_ExceptionLotLinkCoverage.sql` before and after. Rollback: `Rollback/225_ROLLBACK.sql`. THROW range 59900-59909. Written from code reading, NOT executed on SQL Server. The unresolved-delivery hint now requires exact PartNo + LOT text; it does not use a 13-character prefix.


### Migration 226 - component LOT lineage and HandlingUnit split / merge

Apply after 225 (requires 224, 196, 192, 225). This is the canonical migration 226 file: `226_MES_ComponentLineageViewsAndTemSplitMerge.sql`.
- **Consumed NG timeline:** application reads `FVN_ComponentNgReturnLine` with `SourceType='CONSUMED_TRACED'` by a batch of `MaterialLotId`; it does not invent an inventory movement. Timeline node `COMPONENT_NG_AFTER_CONSUME` preserves `ProductionLotId` and `ConsumeEventId`.
- **Replacement lineage:** adds `vw_FVN_LotReplacementTicketLot`, normalized as one row per (ticket, PartNo, side, MaterialLotId), avoiding the ticket-level N×M join. Timeline shows one ticket-level node on original and replacement LOTs. Confidence is `EXACT` when either side has one LOT; otherwise `TICKET_LEVEL_AMBIGUOUS`. No per-LOT edge is fabricated.
- **Customer return LOT input:** each new/changed detail line accepts at most one LOT token. Existing composite historical rows are not rewritten; the UI and SQL trigger block newly entered comma-separated LOT strings.
- **HU split/merge:** creates immutable `FVN_HandlingUnitSplitMerge` / `Line` records and four append-only events `SPLIT_OUT`, `SPLIT_IN`, `MERGE_OUT`, `MERGE_IN`. A posting trigger checks SOURCE quantity = TARGET quantity. Split/merge is permitted only for sealed cartons wholly in PART with no issue, WIP, consumption, NG return or direct return. Merge requires identical Site + PartNo + MaterialLotId; source HUs become `VOID`. New labels use `FVN1|<InternalLotNo>|<TemNo>`.
- **Stock invariant:** split/merge does not call the inventory posting procedure and creates no `FVN_InventoryTransaction`; only the carton content projection changes. The source's `SPLIT_OUT` / `MERGE_OUT` quantity is deducted from its effective carton balance; target content is created with the transferred quantity and `SPLIT_IN` / `MERGE_IN` is lineage evidence, not a second quantity addition.
- **Issue order:** usp_FVN_ComponentHU_ListIssueCandidates sorts by canonical FifoAtUtc / LOT first, then partial cartons before full cartons within that LOT. `FormXuatLinhKienSanXuat` enforces this order and offers a split only for the final exact-quantity issue when the SQL candidate says `CanSplit=1`. The new target QR is queued for issue; the remainder stays under the source QR.
- **UI / service:** the component issue screen now exposes a merge action for multiple QR values; SQL rejects mixed LOTs even if the UI input is tampered with. The existing `ComponentPackSplit.cs` is only a PO pack-spec / pallet preview (migrations 061/063), not a runtime HU lineage service, so it was not reused as the stock/carton posting engine.
- **Diagnostics:** run `Diagnostics/226_ComponentHandlingUnitSplitMergeVerify.sql` after migration and after split/merge operations. Review source/target quantity conservation, event linkage, VOID source balance, and replacement ticket confidence.
- **Deployment status:** repository changes only. This migration has not been executed against the user's SQL Server, and the C# solution has not been built in this session. Apply on a database copy first and verify the ledger contains 226.

### Migration 227 - exact return-detail link for replacement delivery

Apply after 226 and before deploying the updated application. Adds nullable dbo.FVN_HangChoGiao.PhieuTraHangCTId with a composite FK to FVN_PhieuTraHangCT. The queue writer fills it only when the customer-return ticket has exactly one detail for the same factory PartNo; existing rows are backfilled under the same uniqueness rule. When multiple return lines share a PartNo, the key stays NULL and the timeline retains the grouped TICKET_LEVEL_AMBIGUOUS result.

Rebuilds MES.vw_FVN_LotReplacementLink and MES.vw_FVN_LotReplacementTicketLot so a non-NULL line key partitions the original/replacement sets by ReturnLineId; rows without a line key remain ticket-level. The timeline emits a line-exact node when the key exists and never invents N×M LOT edges. Diagnostics: run Diagnostics/227_ReplacementDeliveryReturnLineVerify.sql and rerun Diagnostics/226_ComponentHandlingUnitSplitMergeVerify.sql; inspect ReturnLineId / LinkScope in vw_FVN_LotReplacementTicketLot.


### Migration 238 - FIFO configuration permissions

Apply after 237 and before deploying the updated application. The screen moves to "Cấu hình hệ thống"; `SYSTEM.FIFO_CONFIG` is checked per action (VIEW / CREATE / EDIT / DELETE) plus SITE data scope. Existing ADMIN grants are carried forward; no scope is granted. Check the two result sets it prints. Rollback: `Rollback/238_ROLLBACK.sql`. THROW range 61690-61692. Not executed on SQL Server.

### Migration 239 - Delivery FIFO: auto LOT merge always FIFO, block + split when the oldest tag does not fit

Apply after 238. Replaces `dbo.usp_FVN_Delivery_TakeLot` (called by `usp_FVN_Delivery_TakeLotAndMerge`) and `dbo.usp_FVN_Delivery_ConfirmStockPlan` (used by `usp_FVN_Delivery_ConfirmStock`).

- **TakeLot** takes QR tags strictly oldest first (LOT date, shift = character 12, LOT key, QR STT - the same key as the scan-time validator), whether or not a FIFO rule is configured. Business decision: if the oldest remaining tag is larger than the quantity still needed (old tag 60, line needs 50) the line is blocked with error 61700 and the tag must be split (form IN TÁCH LOT) and scanned again; older tags are never skipped to complete the line with newer ones. Not enough QR in total still returns an empty set as before.
- **ConfirmStockPlan** decides `FIFO_EXCEPTION` per factory PartNo over the whole delivery at LOT level: an older LOT fully taken across lines is allowed; taking a newer LOT while an older LOT is not fully taken is an exception. Output columns unchanged. Still limited to parts with `EnforceFifo=1` in `dbo.FVN_ItemFifoConfig`.
- Not in this migration: the legacy YMVN branch (`Usp_Qrcode_Take_LotYMVN2405`, table `YMVN_DOCQRCODE` without `TGLUU`), the legacy `Usp_Qrcode_Take_Lot2405`, and the MES session path with a LOT already on the QR. Rollback: `Rollback/239_ROLLBACK.sql`. THROW 61700-61703. Not executed on SQL Server.

### Migration 240 - Delivery session scan: configured FIFO also for a named LOT / handling unit

Apply after 239. `MES.usp_FVN_Delivery_ScanAndAllocate` reserved exactly the LOT in the QR (or the FVN-HU tem thùng) without any FIFO check. The migration patches the procedure in place (anchor: the 58325 insufficient-stock check; stops with 61715 if the anchor is not found exactly once) so that, for parts with `EnforceFifo=1` in `dbo.FVN_ItemFifoConfig`, a scan that leaves an older available LOT (canonical `FifoAtUtc`) untouched is rejected with 61710 and the reservation rolls back. Parts without a rule are unchanged. Rollback: `Rollback/240_ROLLBACK.sql`. Not executed on SQL Server.

Legacy scripts changed in the same patch (run on the legacy DB, outside the migration chain): `Usp_Qrcode_Take_Lot2405.sql` (always FIFO, 51109 blocks when the oldest tag does not fit, same key as 239); `Usp_Qrcode_Take_LotYMVN2405.sql` (legacy branch refuses a slip with several lines of the same part, 51216, and writes STTBAN/GIO when the columns exist); new `PCTP_Ymvn_DocQr_ClaimColumns.sql` adds TGLUU/STTBAN/GIO to `YMVN_DOCQRCODE` so YMVN runs in CLAIM MODE (per-line allocation).

### Migration 241 - Component FIFO uses the LOT date (same key as finished-goods delivery)

Apply after 240. Components (PART issue, WIP consumption, direct warehouse issue, carton order for automatic and FVNG combine) switch from the receipt timestamp `FifoAtUtc` to (LOT date yyMMdd, LotNo, MaterialLotId). A LOT without a valid yyMMdd prefix falls back to the receipt date. Whether FIFO is enforced is unchanged (236/237). The component LOT date is the tem issue date (221), not the receipt date. Rollback: `Rollback/241_ROLLBACK.sql`. THROW 61720-61726. Not executed on SQL Server.

### Migration 242 - One FIFO key for finished goods (LOT date / shift)

Apply after 241 and **before** deploying the updated application (`DeliveryStockResolverFifo` calls `MES.ufn_FVN_FgLotFifoKey`). Confirm stock (`ConfirmStockPlan` FIFO_EXCEPTION), MES session scan (allocation order and the 240 gate) and FIFO_SP in `Usp_Qrcode_Update_Stock2405` use the key of 239: LOT date, shift (character 12), LOT key. `ImportDate` still orders slots inside one LOT. Re-running 202, 239 or 240-era scripts reverts the patched procedure: run 242 again after removing its ledger row. Rollback: `Rollback/242_ROLLBACK.sql`. THROW 61730-61735. Not executed on SQL Server.


### Migration 243 - IFS default putaway location per inventory part

Apply after migrations 084, 127 and 173, then deploy the updated IFS sync application. Adds the selectable entity `INVENTORY_PART_DEF_LOC` sourced from `IFSAPP.INVENTORY_PART_DEF_LOC`: `CONTRACT -> SiteCode`, `PART_NO -> PartNo`, `LOCATION_NO -> LocationNo`. It uses the existing IFS batch/staging pipeline and stores a source snapshot in `IFS.FVN_InventoryPartDefaultLocation`, keyed by `(SiteCode, PartNo)`.

Selecting this entity automatically includes `INVENTORY_LOCATION` and `WAREHOUSE`, so its location and warehouse masters are applied first. The read-only resolver `MES.vw_FVN_InventoryPartDefaultPutaway` returns the part's IFS default location, mapped PCTP warehouse, and the warehouse's actual `AreaCode`. It does not infer an area from the warehouse name and does not update `dbo.FVN_Warehouse.AreaCode`.

The migration prints a VN2W audit for `40-FG-DOMESTIC`, `50-PART-DOMESTI`, `60-FG-EXPORT`, and `70-PART-EXPORT`. `ResolutionStatus='READY'` means the location and PCTP warehouse mapping are active and an AreaCode is assigned; it does not decide the business category of the part. `IsFgArea=1` only when the mapped warehouse actually has `AreaCode='FG'`. Verify the AreaCode mapping as a separate master-data decision; migration 127 defines `PART` as the component warehouse area, `WIP` as production, and `FG` as finished goods. Do not relabel the two `PART` warehouses from their names alone. Rollback: `Rollback/243_ROLLBACK.sql`. SQL Server 2016 compatible. Not executed against SQL Server in this session.

### Migration 244 - IFS default location type (PICKING / MANUFACTURING)

Apply after 243, then deploy the updated IFS sync application. `IFSAPP.INVENTORY_PART_DEF_LOC` holds two kinds of default: `PICKING` and `MANUFACTURING` (`LOCATION_TYPE_DB`). 243 stored only `LOCATION_NO`; 244 adds `IFS.FVN_InventoryPartDefaultLocation.LocationType` (backfilled from `SourcePayloadJson`), changes the PK to `(SiteCode, PartNo, LocationType, LocationNo)`, and rebuilds `IFS.usp_ApplyInventoryPartDefaultLocationBatch` and `MES.vw_FVN_InventoryPartDefaultPutaway` (new columns `LocationType`, `IsPickingDefault`, `IsManufacturingDefault`). The staging key now includes `LOCATION_TYPE_DB|LOCATION_NO` (`IfsSyncService`), so a part with both defaults no longer counts as a staging conflict.

The view does **not** flag a finished-goods receipt destination. VN2W data: PICKING defaults sit at `10-MATERIAL`, `20-PART`, `30-WIP`, `50-PART-DOMESTI` (mostly purchased parts at `20-PART`), and none at `40-FG-DOMESTIC` / `60-FG-EXPORT`; 2248 of 2264 manufactured parts with a default have it as MANUFACTURING at `30-WIP`. The receipt warehouse after a shop order is a separate master-data decision. Rollback: `Rollback/244_ROLLBACK.sql` (refuses while a part has more than one row). Not executed on SQL Server in this session.

### Migration 245 - Production receipt location per part

Apply after 244. Production receives a manufactured part into its IFS `MANUFACTURING` default location (normally `30-WIP`); the "Nhập kho thành phẩm" screen then moves it to FG warehouse 40/50/60/70. `MES.vw_FVN_PartProductionReceiptDestination` answers the first step only (`ReceiptStatus`, location, PCTP warehouse); `PICKING` is informational. Do not use it to restrict FG slots. Re-runnable (replaces an earlier 245 definition). Rollback: `Rollback/245_ROLLBACK.sql`.

### Migration 246 - Map center card 13

Apply after 245, then deploy the application. `MES.vw_FVN_PartDefaultLocationMapHub` counts manufactured parts with `ReceiptStatus='READY'`. The card opens the IFS sync and a read-only per-part list. Rollback: `Rollback/246_ROLLBACK.sql`.

### Migration 247 - 30-WIP deduction check on finished-goods receipt

Apply after 217 and 245. Read-only view `MES.vw_FVN_FgReceiptWipDeductionCheck`: per MES finished LOT, PROD_RECEIPT into / issues out of / balance at the part's production receipt location (245, normally `30-WIP`) next to the NHAP_TP quantity. Current code never credits 30-WIP for a finished LOT (final `OperationComplete` posts no WIP output) and NHAP_TP receives straight into the FG slot, so the expected status is `WIP_BYPASSED`; `WIP_NOT_DEDUCTED` (LOT still on hand at 30-WIP after receipt) must stay empty. No guard, no stock change. Rollback: `Rollback/247_ROLLBACK.sql`. THROW 58010-58015. Not executed on SQL Server.

### Migration 248 - Final operation PROD_RECEIPT into 30-WIP; NHAP_TP = MOVE WIP -> FG

Apply after 217, 245 and 247, **together with** the application build that sends `StockMovementRequest.Types.ReceiveFromWip`. (1) `MES.usp_FVN_ProductionOperation_Complete`: the final operation of a finished-product LOT now requires an active WIP output Slot and posts `PROD_RECEIPT` (`OPERATION_WIP_OUTPUT`, StockState WIP); when the part has a READY MANUFACTURING default (245) the Slot must map to that Location (THROW 53446), otherwise any active WIP Slot is accepted. (2) NHAP_TP posts `MOVE` `NHAP_TP` from the WIP Slot to the FG Slot (WIP -> AVAILABLE), so 30-WIP is really deducted and matches IFS. Every view / trigger / procedure that read "FG receipt" as `PROD_RECEIPT` + `NHAP_TP` is altered to `MovementType IN ('PROD_RECEIPT','MOVE')` (marker `/*G248*/`; discovered from `sys.sql_modules`, modules that cannot be patched safely are listed as `MANUAL:` rows in the result set for manual change). Old direct receipts stay valid. The FG Slot must belong to the part's PICKING default location when that default is a READY FG location (40/50/60/70); parts without such a default keep the manual FG Slot choice. 247 `WipCredited` now counts only `OPERATION_WIP_OUTPUT`. LOTs completed before 248 have no WIP stock: the diagnostic at the end lists them; adjust their WIP balance before deploying the build or their NHAP_TP is refused ("không đủ tồn WIP"). THROW 58020-58025, 53446. Rollback: `Rollback/248_ROLLBACK.sql` (reverts only the final-operation change). Not executed on SQL Server.

### Migration 249 - Vùng thuộc Kho, Rack / Slot kế thừa, rack ảo A0 cho mỗi Kho thật

Apply after 248, then deploy the new `FormWarehouseRackArea` (menu ⑥). `MES.usp_FVN_Warehouse_SetAreaCode` (127) chỉ ghi `FVN_Warehouse.AreaCode`, còn mọi nơi đọc vùng lại đọc `FVN_InventoryAreaSlot` từng Slot, nên Kho FG vẫn hiện từng Slot "Chưa gán vùng". 249 cho `SetAreaCode` cascade xuống Rack / Slot (qua `usp_FVN_Warehouse_SetArea` 096, vẫn từ chối khi Kho có tồn), thêm `MES.usp_FVN_Warehouse_EnsureA0Rack` (rack `A0`, Slot 1, chỉ Kho thật), trigger `TR_FVN_Slot_InheritWarehouseAreaLocation` (Slot mới nhận vùng + Location của Kho) và view `MES.vw_FVN_WarehouseRackAreaStatus` (một dòng một Rack). Backfill mọi Kho đã có vùng; Kho không đổi được (có tồn) được báo bằng warning, không xóa gì. Kho A0 hệ thống `KHO_AO_*` giữ nguyên. Rollback: `Rollback/249_ROLLBACK.sql` (giữ dữ liệu đã tạo).






### Migration 250 - Production output distribution foundation

Apply after 248, 249, 097, 065 and 155. Adds an explicit destination-rule table, a per-final-operation distribution header and lines, and MES.usp_FVN_ProductionOutputDestinationRule_Save / MES.usp_FVN_ProductionOutput_CustomerCandidates / MES.usp_FVN_ProductionOutput_DestinationCandidates / MES.usp_FVN_ProductionOutputDistribution_Save. Customer candidates are read from the synchronized IFS SalesPart + SalesPartCrossReference mirrors. Candidates are listed from active rules; when multiple rules are returned, the user explicitly selects a RuleId. Save revalidates the exact Site/Part/Customer/Catalog rule, FG slot and pack spec; it never applies TOP 1 or guesses a destination. WipRemainderQty is computed server-side as GoodQty - SUM(allocated Qty). The FormDieuHanhSanXuat final-operation flow now opens a distribution dialog backed by ProductionExecutionService/Repository. This migration records allocation snapshots and enforces an output-allocation hold in the production WIP consumption guard: allocated-but-not-received quantity is excluded from ordinary WIP consumption. It does not post stock, create FG inventory, or replace NHAP_TP; printing, partial warehouse receiving / MOVE posting and IFS reconciliation are subsequent implementation steps. Rollback: Rollback/250_ROLLBACK.sql. SQL Server 2016 RTM / compatibility 130 target; not executed against SQL Server in this session.

### Migration 251 - Pallet voucher và carton HU theo từng dòng phân chia

Apply after 250 and 155. Adds one pallet voucher per output distribution line, pallet QR identities, and carton-package rows linked to canonical Handling Units. `MES.usp_FVN_ProductionOutput_PackageBuild` creates each carton through the existing 155 procedures (`HandlingUnit_Create`, `HandlingUnit_AddLot`, `HandlingUnit_Seal`), applies the configured QtyPerCarton / QtyPerPallet, and is idempotent by distribution line and package idempotency key. `MES.vw_FVN_ProductionOutputPackagePrint` is the print data source; `MES.usp_FVN_ProductionOutput_PalletVoucherResolve` resolves voucher/pallet QR for warehouse receiving. The production distribution dialog now saves the allocation, builds packages, and opens a print preview containing voucher, pallet and carton QR codes. This migration creates package/label identities only: it does not post inventory, receive stock or MOVE WIP to FG. Rollback: `Rollback/251_ROLLBACK.sql`; it refuses to drop generated package identities after cartons/pallets have been created. SQL Server 2016 RTM / compatibility 130 target; not executed against SQL Server in this session.

### Migration 252 - Quét QR và nhận từng phần từ WIP sang FG

Apply after 251. Adds `MES.FVN_ProductionOutputReceipt`, carton cumulative `ReceivedQty`, and claim/complete procedures. Warehouse scans the voucher or pallet QR together with the sealed carton HU QR and confirms an integer PCS quantity; SQL checks that both QRs belong together and the quantity does not exceed either carton or distribution-line remainder. The C# receiving service claims the receipt, invokes KhoCore `StockMovementService.Receive` with `RECEIVE_FROM_WIP`, then stores the returned `InventoryTransactionId` and completes the receipt in the same UnitOfWork transaction. The exact source WIP Slot and destination FG Slot are revalidated; no direct inventory table writes occur in this workflow. A repeated idempotency key returns the already-posted receipt without another MOVE. Rollback: `Rollback/252_ROLLBACK.sql`; it refuses to roll back after any receipt event exists because a posted MOVE is an inventory fact. SQL Server 2016 RTM / compatibility 130 target; not executed against SQL Server in this session.

### Migration 253 - Transactional outbox MOVE để đối soát IFS

Apply after 252. A trigger creates exactly one outbox event for each posted production-output MOVE receipt, with canonical InventoryTransactionId, Site/Part/LOT, quantity/UOM and source/destination IFS locations. The integration worker claims events with a lease, calls the supported IFS API, then acknowledges the external transaction ID or schedules bounded retries/dead-letter status. The reconciliation view exposes MES transaction and IFS acknowledgement state. This migration does not write to IFS mirror tables and does not include credentials or an IFS API worker; it provides the transactional handoff contract only. Missing location/UOM mappings fail closed. Rollback: `Rollback/253_ROLLBACK.sql`; it refuses to remove any outbox event. SQL Server 2016 RTM / compatibility 130 target; not executed against SQL Server in this session.

## Production output distribution and FG receiving — design standard

The approved business design for splitting each actual production receipt's OK quantity across multiple customer/warehouse destinations, generating a separate pallet/receipt voucher per distribution line, and retaining the unallocated remainder in WIP is documented in [`docs/MES_PRODUCTION_OUTPUT_DISTRIBUTION_AND_FG_RECEIVING.md`](../../../../docs/MES_PRODUCTION_OUTPUT_DISTRIBUTION_AND_FG_RECEIVING.md). This is a design reference, not evidence that the production UI, receiving workflow, or IFS posting integration has already been deployed. Implementation must reuse the canonical inventory ledger and reconcile with the existing final-operation WIP / NHAP_TP movement flow (migration 248).

### Migration 254 - Bổ sung phần còn thiếu của phân chia sản lượng

Apply after 253, **trước khi** chạy bản C# mới. Nội dung: kho mặc định theo Site (rule `PartNo IS NULL`, tự seed `40-FG` khi Site có đúng một slot FG đó); ưu tiên rule khách hàng → rule chung của Part → mặc định Site; xác nhận LOT đầu ra và đăng ký ProductionLotCode; trạng thái PRINTED và bàn giao (kho chỉ nhận phiếu đã bàn giao); trigger trên `MES.FVN_InventoryBalance` chặn mọi luồng lấy WIP đã phân chia. Phần gửi IFS: xem migration 255. Rollback: `Rollback/254_ROLLBACK.sql`. Chưa chạy trên SQL Server.

### Migration 255 - Bỏ ngỏ việc gửi sang IFS

Apply after 254. Chưa có API IFS nên tắt trigger outbox của 253; nhận kho WIP → FG không còn phụ thuộc phần này. IFS chỉ được đọc (dữ liệu đã đồng bộ về). Tồn trên IFS không tự cập nhật theo MES. Bật lại: chạy lại 253. Rollback: `Rollback/255_ROLLBACK.sql`. Chưa chạy trên SQL Server.

### Migration 258 - Tự xác định kho nhận theo khách hàng

Chạy sau 257. Khách có Country là Việt Nam → Location `40-FG*`, nước khác → `60-FG*`; kho chung → `40-FG*`. Rule thủ công đã có vẫn được ưu tiên. Rollback: `Rollback/258_ROLLBACK.sql`. Chưa chạy trên SQL Server.

### Migration 257 - Hủy/đổi đích phiếu và kiểu in tem

Chạy sau 256, cùng đợt với bản C# mới. Hủy cả lần phân chia khi kho chưa nhận gì; kiểu tem FULL / CARTON / SINGLE. Rollback: `Rollback/257_ROLLBACK.sql`. Chưa chạy trên SQL Server.

### Migration 256 - Định tuyến khách hàng không lùi về kho mặc định, mẫu phiếu/tem

Apply after 255, **cùng đợt** với bản C# mới. Nội dung: khách hàng đã chọn chỉ dùng rule của chính khách đó (rule theo Part, sau đó rule mọi Part `PartNo IS NULL`); không còn lùi về rule chung của Part hay kho mặc định Site (thay thứ tự ưu tiên của 254). Không chọn khách: rule chung của Part, rồi mặc định Site. Seed mặc định VN2W = `40-FG-DOMESTIC` khi Site chưa có dòng mặc định và Location đó là đúng một slot FG. View in thêm tên hàng, ca, ngày SX; danh sách thùng thêm thông tin phiếu. Cuối script in hai danh sách kiểm tra: Site chưa có kho mặc định, và dòng khách hàng đã lưu sai rule còn chờ nhận. **Trước khi cho người dùng thao tác:** cấu hình rule cho từng khách hàng đang giao, nếu không các dòng của khách đó bị chặn. Rollback: `Rollback/256_ROLLBACK.sql`. Chưa chạy trên SQL Server.

### Migration 259 - One optional store slot on operation completion

Apply after 248 and before deploying the updated application. The input slot is taken from the previous operation. An empty store slot resolves to the WIP slot of the part's READY MANUFACTURING default location (final operation), otherwise the WIP A0 slot. The final query lists default locations that still have no mapped WIP slot. Rollback: `Rollback/259_ROLLBACK.sql`. THROW 61800-61805. Not executed on SQL Server.

### Migration 268 - FG receive confirmation for customer-order PART issues

Apply after 267, in a maintenance window with nobody scanning CORQ issues. Issue now posts PART (AVAILABLE) -> FG slot (BLOCKED = in transit); `MES.usp_FVN_CustomerOrderPartIssue_Receive` confirms receipt per issue line (partial and repeated allowed) with a same-slot MOVE BLOCKED -> AVAILABLE. Delivery reads AVAILABLE/FG only, so goods not yet received cannot be shipped. Issue lines that exist when 268 is applied are back-filled as RECEIVED (they were already AVAILABLE) with no ledger movement. Adds `ReceivedQty` / `ReceiveStatus` on the issue line, `MES.FVN_CustomerOrderPartReceiveLine`, `MES.vw_FVN_CustomerOrderPartReceiveWorklist`, `InTransitQty` / `ReceivedQty` on the reconciliation view, and RBAC `MES.CORQ_RECEIVE`. Not included yet: returning goods from FG to PART and reopening the request, and the receive screen. THROW 62800-62817. Not executed on SQL Server; confirm on a copy that the ledger accepts a same-slot MOVE with a state change.

### Migration 269 - Return goods in transit from FG to PART, reopen the request

Apply after 268, in the same maintenance window rule as 268 (nobody scanning CORQ issues). `MES.usp_FVN_CustomerOrderPartIssue_Return` moves the **unreceived** part of an issue line (BLOCKED at the FG slot, `OutstandingQty` in the receive worklist) back to its PART slot (AVAILABLE), writes `MES.FVN_CustomerOrderPartReturnLine`, queues a reverse IFS MOVE (`Direction='RETURN'` on the outbox) and reopens the request (`REQUESTED` / `PARTIAL` from the net issued quantity). A line's issued quantity is now `Quantity - ReturnedQty` everywhere it was `Quantity` (issue, cancel, queue, delivery link, reconciliation, receive). Goods already received into FG (AVAILABLE) are not returned by this migration. New RBAC code `MES.CORQ_RETURN` (grants copied from `MES.CORQ_RECEIVE`; assign roles in the RBAC screen). New screen **Nhận hàng PART → FG theo đơn khách** (menu Thành phẩm) for receive and return. Rollback: `Rollback/269_ROLLBACK.sql` (refuses once a return exists). THROW 62900-62930. Not executed on SQL Server; confirm on a copy that the ledger accepts MOVE BLOCKED -> AVAILABLE across two locations.

### Migration 272 - Source policy FG_DIRECT (tách "giao từ tồn FG" khỏi NO_RULE)

Apply after 262. Creates `MES.FVN_CustomerOrderPartSourcePolicy` and `MES.usp_FVN_CustomerOrderPartSourcePolicy_Save/_List`. Patches `MES.usp_FVN_CustomerOrderPartRequest_Import` (exactly two fragments, THROW 62279 if the live text differs): an order line with no active PART -> FG rule whose production part is marked `FG_DIRECT` gets `ResultCode='FG_DIRECT'` (informational, no request, not an action code) instead of `NO_RULE`. An active PART -> FG rule always wins; marking `FG_DIRECT` is refused while an active rule exists (62278). UI: buttons "Giao từ tồn FG" / "Bỏ giao từ FG" on the rule screen. Rollback: `Rollback/272_ROLLBACK.sql` (restore the 262 procedure body first). Not executed on SQL Server.

### Migration 273 - Hold open requests whose order line is no longer resolvable

Apply after 269 and 272. Re-importing an order used to cancel only requests whose source line disappeared or was delivered; a line changed to a code with no rule (`NO_RULE`, `CODE_NOT_FOUND`, also `MULTIPLE_STOCK_PART`, `QTY_CONVERSION`, `INVALID_ROW`, `FG_DIRECT`) left the `REQUESTED` / `PARTIAL` request issuable with stale data. Import now **holds** such a request (`ImportHoldCode` / `ImportHoldMessage` / `ImportHoldAtUtc` on `MES.FVN_CustomerOrderPartRequest`); `_Issue` refuses it (THROW 62730, idempotent replay still answered); the request list shows the hold (orange row); the check history message names the held request. The hold clears itself when the line becomes `UNCHANGED` / `UPDATED` / `CHANGE_BLOCKED` on a later import. Requests are held, not cancelled, because cancelled requests are never recreated by import and a temporary `CODE_NOT_FOUND` (IFS sync gap) would otherwise cancel them in bulk; cancel manually from the request list when the line is really gone. Patches `_Import`, `_Issue`, `_Queue` in place (exactly one fragment each, THROW 62732 otherwise). Rollback: `Rollback/273_ROLLBACK.sql`. THROW 62730-62735. Not executed on SQL Server.

### Diagnostic - CORQ delivery readiness (no migration)
`05_MES/Diagnostics/CorqDeliveryReadiness.sql` is read-only. For every LOT issued by CORQ it shows net issued / received, FG ledger AVAILABLE vs `FVN_SlotLot` at FG slots (the two delivery paths read different places), the delivery scan search key (a 16-character component LOT is cut to its first 13 characters by `LotCodeHelper.GetSearchKey`), other LOTs of the same part sharing that 13-character key, and parts that mix PART-origin and manufactured FG LOTs in FG (the FIFO key of migration 242 is built for FG LOT numbers).

### Migration 274 - FulfilmentStatus (delivered-in-full) on the CORQ reconciliation view

Apply after 269 (273 recommended). Adds the last column `FulfilmentStatus` to `MES.vw_FVN_CustomerOrderPartRequestReconciliation` (`NOT_ISSUED`, `IN_TRANSIT`, `PARTLY_RECEIVED`, `AT_FG`, `PARTLY_DELIVERED`, `DELIVERED`, `CANCELLED`); no table or stored column changes and the request status (`REQUESTED` / `PARTIAL` / `ISSUED` / `CANCELLED`) is untouched. `DELIVERED` means `DeliveredQty >= RequestedQty`, where `DeliveredQty` is still the LOT + FG-location attribution of posted deliveries, not a hard request key. All earlier columns keep their names and order. The CORQ screen shows it as "Tiến độ" (it reads `SELECT *`, so the screen also works before 274 and then shows a hint). Rollback: `Rollback/274_ROLLBACK.sql`. THROW 63300-63302. Not executed on SQL Server.

### CORQ screen: `IFS_OUTBOX_ENABLED` (PCTP App.config, default `false`)

While there is no IFS API, the CORQ screens hide the IFS tab, columns and the requeue button. The SQL procedures still write MOVE events to `MES.FVN_CustomerOrderPartIfsMoveOutbox` (status `PENDING`, no effect on stock); `PCTP.IfsOutboxWorker` must not be run. Set the flag to `true` only after the worker has a real endpoint.

### Migration 284 - Data lifecycle controls (không di chuyển / xóa dữ liệu)

Apply after 281. `MES.FVN_DataRetentionPolicy` (ngưỡng HOT/WARM theo ngày, `MinRetentionYears=20`, `ArchiveMode='NONE'`, `PurgeAllowed=0`), `MES.FVN_DataHold` (giữ theo LOT / mã hàng / khách / đơn / Site), `MES.FVN_DataLifecycleAudit` (chỉ thêm), procedure `usp_FVN_DataHold_Place/_Release` và `usp_FVN_DataRetentionPolicy_SetZones`. Không có procedure bật `PurgeAllowed`. RBAC mới: `SYSTEM.DATA_HISTORY`, `SYSTEM.DATA_LIFECYCLE`. THROW 63710-63729. Rollback: `Rollback/284_ROLLBACK.sql` (từ chối khi còn hold ACTIVE). Chưa chạy thử trên SQL Server.

### Migration 285 - Unified history search + chỉ mục lịch sử

Apply after 284. `MES.usp_FVN_History_Search` gộp sổ cái `FVN_InventoryTransaction` và `FVN_DeliveryScan` theo Site / mã hàng / LOT / QR / thời gian, trả Zone (HOT/WARM/COLD) và OnHold; luôn có giới hạn thời gian hoặc khóa mạnh, tối đa 5000 dòng. Tạo 4 chỉ mục (`IX_FVN_InvTxn_Site_Time`, `IX_FVN_DeliveryScan_Lot_Time`, `IX_FVN_DeliveryScan_QrHash`, `IX_FVN_DeliveryScan_Time`) khi bảng còn nhỏ. THROW 63730-63739. Rollback: `Rollback/285_ROLLBACK.sql`. Chưa chạy thử trên SQL Server.

### Migration 286 - History: material execution events, genealogy, LOT trace

Apply after 285. `MES.usp_FVN_History_Search` (ALTER, thay thân 285) gộp thêm `MATERIAL_EVENT` (ISSUE/CONSUME/RETURN/SCRAP) và `GENEALOGY` (thành phẩm LOT ← linh kiện LOT), thêm cột `RelatedLotNo`; Data hold theo LOT khớp cả LOT liên quan. `MES.usp_FVN_History_LotTrace` truy vết `DOWN`/`UP` tối đa 10 tầng, 5000 dòng, không vòng lặp. Chỉ mục mới `IX_FVN_MaterialExecEvent_Time`. THROW 63737-63742. Rollback: `Rollback/286_ROLLBACK.sql` (chạy lại phần ALTER của 285 trước). Chưa chạy thử trên SQL Server.

### Migration 287 - History search: delivery scan carries SiteCode

Apply after 286. `MES.usp_FVN_History_Search` (ALTER, giữ nguyên schema kết quả): nguồn `DELIVERY_SCAN` lấy `SiteCode` từ `MES.FVN_DeliverySession` và lọc theo `@SiteCode`. Trước đây dòng quét giao có `SiteCode = NULL` nên tra cứu theo Site trộn dữ liệu Site khác và Data hold theo Site không bao giờ khớp (OnHold luôn 0). THROW 63743-63744. Rollback: `Rollback/287_ROLLBACK.sql`. Chưa chạy thử trên SQL Server.

### Migration 288 - History search: production lots and operation executions
Apply after 287 (`Rollback/288_ROLLBACK.sql`). `MES.usp_FVN_History_Search` (ALTER, thay thân 287) gộp thêm `PRODUCTION` (`MES.FVN_ProductionLot`, mốc `ProducedAtUtc`) và `OPERATION` (`MES.FVN_ProductionOperationExecution`, mốc `CompletedAtUtc`), cùng bộ lọc Site / mã hàng / LOT / thời gian và Data hold như các nguồn khác; dòng `LEDGER` có `Detail` = `FromLocation → ToLocation`. Thêm hai lớp chính sách `PRODUCTION_LOT`, `PRODUCTION_OPERATION` (90/730 ngày, không archive/purge) và hai chỉ mục theo thời gian (tạo chỉ mục trên bảng sản xuất: chạy ngoài giờ). Schema kết quả không đổi. Loại giao dịch sổ cái được phân loại đúng 10 giá trị của `CK_MES_InvTxn_Type` (`PROD_RECEIPT` = Sản xuất). Chưa chạy trên SQL Server.

### Migration 289 - Delivery split-lot label print (tách LOT / in lại tem gốc)
Apply after 288. Adds `dbo.FVN_DeliveryTachLotPrintTmp` (staging per Site + machine + STT), `dbo.FVN_DeliveryTachLotLog` (append-only), table type `dbo.FVN_TachLotPrintLineType`, `dbo.usp_FVN_Delivery_StageTachLotPrint` (validates the whole batch, replaces the rows of the Site + machine in one transaction) and `dbo.usp_FVN_Report_SplitLotLabel` (read-only, same 11 columns as `usp_FVN_Report_MergeLotLabel`). Replaces `Usp_BarCodeView_ThongKe_Tmp5` / shared `TMPLOTTACH`. No stock is written: child labels keep the original LOT and differ only in the 4-digit quantity suffix. THROW 61900-61915, 61920. Rollback: `Rollback/289_ROLLBACK.sql`. Not executed on SQL Server.


### Migration 291 - Kế hoạch ghép FG, in phần đủ khi thiếu hàng, tem thùng sau khi tách
Apply after 290 (`Rollback/291_ROLLBACK.sql`). `usp_FVN_Delivery_FgCombinePlan` trả Cần / Đủ / Thiếu / số thùng dự kiến tách cho lưới KIỂM TRA GHÉP LOT; `usp_FVN_Delivery_RecordFgLotCombine` (thay 290) không ném lỗi khi thiếu thùng HU: dòng đủ được ghi nhận và in, dòng thiếu trả `ResultStatus='SHORT'`. Lấy thùng lẻ (< MinCloseQty) trước. Thêm `usp_FVN_FgLotCombine_CartonQrs` (thùng cần dán tem mới sau tách), `_MarkPrinted`, `_ReleaseSession`. Hàng tồn cũ chưa có thùng HU: kho tạo thùng trước (quyết định đã chốt). Chưa chạy trên SQL Server.

### Migration 292 - Hủy phiên giao hàng nhả chứng từ ghép FG

Apply after 291. Patches `MES.usp_FVN_Delivery_CancelSession` so cancelling or releasing a stale DeliverySession also releases its OPEN FG LOT-combine documents in the same transaction. Existing split cartons remain unchanged. THROW 61990-61996. Rollback: `Rollback/292_ROLLBACK.sql`. SQL Server 2016 compatible; not executed on SQL Server.

### Migration 293 - Nền tảng HU lifecycle và nhật ký in tem

Apply after 292, after running `Diagnostics/293_PRECHECK_READONLY.sql`. Adds HU operation header/lines, lifecycle state/event and the initial HU label-print journal. Existing HU rows are marked `LEGACY_UNCLASSIFIED`; no stock, receipt, issue, delivery or content table is changed. Rollback: `Rollback/293_ROLLBACK.sql` (guarded; refuses if non-legacy lifecycle/operation history exists). THROW 59300-593xx. Not executed on the target SQL Server.

### Migration 294 - API in lần đầu / in lại HU

Apply after 293 and `Diagnostics/294_PRECHECK_READONLY.sql`. Adds HU print request, completion and QR history procedures over the shared journal. Reprint keeps the same HU/QR and requires a reason plus old-label disposition. No automatic HU creation, stock posting or QR change. Forward-only in this branch; no rollback script. THROW 59400-594xx. Not executed on the target SQL Server.

### Migration 295 - Đăng ký định danh HU cho tem linh kiện trước khi in

Apply after 293, 294, 222, 224 and 063; review `Diagnostics/295_PRECHECK_READONLY.sql`. Adds an identity-only HU shell for a component carton QR before first print; no HU content, MaterialLot link or inventory transaction is created. Component receipt synchronization accepts that shell and adds content only when receipt posts. Component print worklists/claims consult the shared print journal. Existing FVN1/FVN2 QR formats remain unchanged. Forward-only in this branch; no rollback script. THROW 59500-595xx. Not executed on the target SQL Server.

### Migration 296 - Nhật ký in tem dùng chung cho mọi loại định danh

Apply after 251, 293, 294, 295, 063, 065, 233, 290 and 291; 295 also requires 222 and 224. Run `Diagnostics/296_PRECHECK_READONLY.sql` first and resolve all received/cancelled component lots without HU, invalid QR, printed FG cartons without HU, and FG-combine print-count rows without a timestamp. It generalizes the one print journal to typed identities: HU, component pallet, ProductionOrder label, FG output pallet, component LOT-combine and FG LOT-combine. Existing QR payloads are preserved; FG combine stores its existing printed QR as an immutable alias. It imports existing component/ProductionOrder histories and printed FG output package state, marking legacy provenance and approximate timestamps. For unreceived, non-cancelled component labels with valid QR, it may register an identity-only HU shell; it never creates stock or HU content. It adds exact-QR history indexing, original/reprint guards, operator-attested legacy combine import, and shared QR history lookup. After migration, run `Diagnostics/296_POSTCHECK_READONLY.sql`. **Forward-only**: no destructive rollback, because copied audit history must not be deleted. THROW 59600-596xx. Not executed on the target SQL Server.

### Migration 297 - Quy tắc lifecycle và chuyển đổi HU (lịch sử)
Migration 297 từng mở rộng schema cho phép nhiều dòng LOT trên một HU để hỗ trợ nghiên cứu SPLIT/MERGE. Đây là trạng thái schema lịch sử, không phải quy tắc vận hành cuối cùng. Kiến trúc canonical được khóa lại ở migration 302: **mỗi HU chỉ có đúng một PartNo và một MaterialLot**. Không sửa ngược migration đã triển khai.

### Migration 298 - Phân loại HU cũ và guard chuyển đổi kiểu cũ
Giữ các API/audit phân loại lịch sử để truy vết. Dữ liệu không đủ bằng chứng không được tự phân loại; trạng thái LEGACY_UNCLASSIFIED chỉ được xử lý bằng đối soát có kiểm soát hoặc xóa khi xác định là dữ liệu thử nghiệm thuộc phạm vi được duyệt.

### Migration 299 - Physical status projection và bảo vệ ghi sổ SPLIT/MERGE
Đồng bộ trạng thái vật lý theo lifecycle; chặn mở lại HU terminal/hold; Operation_Post yêu cầu tem đầu ra mới nhất PRINTED (THROW 59954) và dùng session flag FVN_HU_OPERATION_POST khi ghi sổ. Không ghi tồn kho. Không chạy lại khi ledger 299 đã tồn tại.

### Migration 300 - Đóng vận hành HU Phase 1 (đã áp dụng một phần)
Migration 300 có nhiều batch và có thể để lại trạng thái một phần nếu batch sau lỗi. Khi đã có ledger 300 hoặc Phase1Control, **không chạy lại 300**. Không kích hoạt Phase 1 trong khi còn lỗi API/schema hoặc dữ liệu chưa được đối soát.

### Migration 301 - Forward repair cũ (không dùng cho hướng kiến trúc mới)
Migration 301 được tạo trước khi thống nhất bỏ backfill dữ liệu thử nghiệm. **Không chạy 301** trên nhánh triển khai hiện tại. Không dùng 301 để thay thế 300 hoặc 302.

### Migration 302 - Canonical HU repair, không backfill dữ liệu cũ
Chỉ áp dụng cho DB có ledger 300, Phase1Control đúng một dòng ở trạng thái PREPARING, các API nền và command guard cần thiết còn hiện diện. Chạy `Diagnostics/302_FORWARD_REPAIR_PRECHECK_READONLY.sql` trước; nếu trạng thái khớp, không có HU nhiều dòng content và Preflight có `@AllowPartial`, mới chạy `302_MES_HandlingUnitCanonicalRepair.sql`; sau đó chạy `Diagnostics/302_FORWARD_REPAIR_POSTCHECK_READONLY.sql`.

302 hoàn thiện receipt-line ↔ HU ↔ LabelPrint schema/append-only allocation, helper nhận linh kiện có ReceiptLineId, Delivery_Confirm forward `@AllowPartial`, Operation_Post label-print gate và command flag. Tạo unique index khóa **một content row / một LOT / một PartNo trên mỗi HU**. Không gọi API nghiệp vụ, không ghi/xóa InventoryTransaction hoặc InventoryBalance, không backfill HU/receipt cũ, không tạo API backfill legacy tem, không phân loại LEGACY_UNCLASSIFIED, không đổi QR, không kích hoạt cutover. Các receipt line cũ chưa mapping và HU thử nghiệm chưa chuẩn được xử lý ở bước data-cleanup riêng sau khi có báo cáo phụ thuộc và đối soát.

Ghi chú sửa lỗi lần chạy đầu: commit `90974e61074509344550043ddd8c3be05858f1aa` sửa lỗi compile của SQL Server 2016 trong 302: tách batch thêm cột khỏi batch tạo FK/index, và chuyển các khóa idempotency nối chuỗi thành biến trước khi gọi `usp_FVN_HandlingUnit_Transition`. Sau lần chạy 302 bị lỗi, **không chạy lại ngay**: chạy lại `Diagnostics/302_FORWARD_REPAIR_PRECHECK_READONLY.sql` để xác nhận ledger 302 chưa có và kiểm tra các object/cột có thể đã tồn tại một phần. Nếu ledger 302 đã có thì tuyệt đối không chạy lại; gửi kết quả để thiết kế forward repair. Nếu ledger chưa có và precheck không báo cấu trúc object hiện hữu sai/không tương thích, dùng bản 302 mới nhất trên nhánh này.

302 là forward-only, SQL Server 2016 RTM compatible, không dùng CREATE OR ALTER. Chưa chạy trên SQL Server; cần backup đã xác minh và chạy bằng batch-aware executor dừng ngay khi có lỗi. Không chạy 301, không chạy lại 299/300.

### Migration 304 - FG combine plan from order demand and FIFO stock

Apply after 291. Replaces `MES.usp_FVN_FgCombine_Targets` only: the LOT-combine plan is now built from the delivery session's order demand (`RequiredQty` minus quantity already allocated) split across free FG cartons in FIFO LOT order, so "KIỂM TRA GHÉP LOT" works at the preparation step, before any QR is scanned. Lines with an active combine document keep showing "Đã ghi nhận"; a combine line without enough free stock shows THIẾU (pseudo LOT `(THIẾU TỒN)`) and cannot be printed. `usp_FVN_Delivery_FgCombinePlan` and `usp_FVN_Delivery_RecordFgLotCombine` are unchanged. THROW 62300-62302. Rollback: `Rollback/304_ROLLBACK.sql`. Not executed on SQL Server.

### Migration 306a - khôi phục `vw_FVN_HandlingUnitWipBalance`
Chạy **trước 307** (tên file nằm giữa 306 và 307 trong `Run-MigrationChain.ps1`; ledger `306a`). Migration 300 ALTER lại view này từ bản cũ và làm mất 6 cột `EffectivePackedQty`, `SplitOutQty`, `SplitInQty`, `MergeOutQty`, `MergeInQty`, `DirectReturnedQty` (cùng xử lý sự kiện `DIRECT_ISSUE`/`DIRECT_RETURN` và trạng thái `VOID`) mà `usp_FVN_ComponentIssue_PostHandlingUnit`, `usp_FVN_ComponentHU_ListIssueCandidates`, `vw_FVN_ComponentTemStatus` và các thủ tục `ComponentHU_*` vẫn đọc; 300 không báo lỗi vì ALTER VIEW không kiểm tra đối tượng phụ thuộc, nên 307 (ALTER lại PostHandlingUnit) là nơi lỗi `Msg 207 Invalid column name 'EffectivePackedQty'` lộ ra. 306a đặt lại đúng định nghĩa của 226 (tập cha của bản 300), rồi làm mới 18 đối tượng phụ thuộc; chỉ lỗi do chính các cột này mới dừng migration. Sau khi áp dụng chạy `Diagnostics/306a_POSTCHECK_READONLY.sql`. Chưa chạy trên SQL Server.

### Migration 308 - HU nhiều LOT: lõi (WP2), mặc định TẮT

Apply after 307. Thêm cờ `MULTILOT_HU_MODE` (`BLOCK` mặc định | `ALLOW`); đổi `UQ_FVN_HandlingUnitContent_OneLot` thành `UQ_FVN_HandlingUnitContent_HuLot (HandlingUnitId, MaterialLotId)`; `tr_FVN_HUContent_Guard` chỉ cho >1 dòng nội dung khi `ALLOW`; `usp_FVN_HandlingUnitOperation_AddLine` đọc đúng dòng LOT; thêm `usp_FVN_HandlingUnitOperation_AddOutputLot`; sổ reader `FVN_HandlingUnitMultiLotReader` + `usp_FVN_HandlingUnit_MultiLotReaderSet` / `usp_FVN_HandlingUnit_SetMultiLotMode` (ALLOW chỉ khi Phase 1 ACTIVE và không còn reader GUARDED/REVIEW). Hành vi không đổi ở BLOCK. THROW 60800-60899. Rollback: `Rollback/308_ROLLBACK.sql` (từ chối nếu đã có HU nhiều LOT). Chưa chạy thử trên SQL Server.

### Migration 311 - Thùng thành phẩm nhiều LOT: tra cứu và dữ liệu in lại tem

Apply after 308. `usp_FVN_FgHU_Get` và `usp_FVN_FgHU_LabelData` trả MỘT dòng mỗi thùng (trước đây một dòng mỗi LOT theo `vw_FVN_FgCartonBalance`, làm màn hình đọc sai SL và in lại sai tem thùng ghép). Thùng một LOT giữ nguyên; thùng nhiều LOT có chuỗi `LOT-SL,LOT-SL` (FIFO) và cột `LotCount`, `LotChain`. Không đổi view / dữ liệu / sổ reader. THROW 61100-61104. Rollback: `Rollback/311_ROLLBACK.sql`. Chưa chạy thử trên SQL Server.

### Migration 312 - WP5: giao thành phẩm qua chứng từ HU chung (chưa chạy trên SQL Server)

Apply after 311. Thêm `usp_FVN_Delivery_FgCombinePicks` (chi tiết thùng WHOLE / SPLIT / SHORT của kế hoạch ghép, chỉ đọc), bảng `FVN_DeliveryLineHuMerge` + `usp_FVN_Delivery_RecordHuMerge` (dòng giao nào đã ghép bằng chứng từ MERGE nào), `usp_FVN_Delivery_ScanMultiLotHandlingUnit` (quét giao HU nhiều LOT: SL = tổng các LOT, giữ chỗ từng LOT) và ba vá tại chỗ có điểm neo bắt buộc, thiếu điểm neo thì migration dừng: `usp_FVN_FgCombine_Targets` (bỏ dòng đã ghép khỏi nhu cầu), `usp_FVN_Delivery_ScanAndAllocate` (chuyển HU nhiều LOT sang thủ tục mới) và trigger `tr_FVN_DeliveryAllocation_HULifecycle` (60071 / 60072 so với TỔNG nội dung HU). `vw_FVN_FgCartonBalance.IsFree` thêm điều kiện thùng một LOT. Cổng FIFO của 240 không áp cho HU nhiều LOT. THROW 62500-62519. Rollback: `Rollback/312_ROLLBACK.sql` (từ chối nếu đã có liên kết ghép hoặc lượt quét giao HU nhiều LOT).

### Migration 317 - WP5: cổng FIFO cho giao HU nhiều LOT (chưa chạy trên SQL Server)

Apply after 312, 314, 316. Vá tại chỗ `usp_FVN_Delivery_ScanMultiLotHandlingUnit` (điểm neo bắt buộc, thiếu thì dừng): trước khi đánh dấu lượt quét ALLOCATED, nếu mã có `dbo.FVN_ItemFifoConfig.EnforceFifo=1` và còn LOT cũ hơn LOT lớn nhất trong HU chưa lấy hết thì `THROW 61710` (cùng điều kiện và mã lỗi với cổng 240). Không đổi tồn / giữ chỗ / cờ. THROW 63200-63219. Rollback: `Rollback/317_ROLLBACK.sql`.

### Migrations 318-322 - thứ tự áp dụng và đánh số lại

Thứ tự áp dụng: **318 → 319 → 320 → 321 → 322 → 323** (liền mạch). Số cũ → số mới, áp dụng trước khi có DB nào chạy quá 319: tem linh kiện chỉ sau nhận hàng 322→**320**; tem gốc HU sau mỗi lần nhận 323→**321**; timeline phiên giao hàng (chỉ đọc) 324→**322**; rà soát bỏ NO_TRACK 325→**323**. Hai file 320/321 đời đầu đã bị thay thế và xóa. Khóa in `M323-CR-PRINT-` của migration 321 nay là `M321-CR-PRINT-`.
- 318: chính sách NO_TRACK hiển thị + chặn tiếng Việt. 319: bàn giao sản xuất trước khi sinh thùng/tem (cần 251, 254).
- 320 (cần 063, 295, 303), 321 (cần 303, 320), 322 (cần 143): forward-only, xem `Rollback/32x_ROLLBACK.sql` và `Diagnostics/32x_*_READONLY.sql`.
- Nếu một DB đã ghi nhận phiên bản cũ 320-325 trong `MES.FVN_SchemaMigration`, đối chiếu tên trước khi chạy tiếp: cùng số nhưng khác nội dung với bảng trên.

### Migration 323 - Rà soát nhu cầu bỏ linh kiện NO_TRACK (chưa chạy trên SQL Server)

Apply after 187, 191, 198, 318. Sửa `usp_FVN_ComponentDemandReview_Open` (tự gọi `usp_FVN_ComponentDemand_ApplyNoTrackPolicy @Apply=1`, không đưa dòng NO_TRACK vào snapshot, đưa dòng NO_TRACK của phiên đang mở về 0 kèm audit `ADJUST_QTY`, kết quả không liệt kê dòng NO_TRACK) và `usp_FVN_ComponentDemandReview_Submit` (bỏ dòng NO_TRACK khỏi phiếu gửi). Trigger 58820 không đổi. THROW 63250-63259. Rollback: `Rollback/323_ROLLBACK.sql`.

### Migration 393 - Carton-only output packages without synthetic pallet

Apply after 392 (which requires 391). It keeps old FULL/SINGLE pallet packaging and already-created pallet rows intact. New CARTON lines store `QtyPerPallet = NULL`, allocate only CARTON LabelIds, create sealed BOX Handling Units through the canonical HU procedures, and link each carton directly to its distribution line. The voucher row remains package/receipt metadata with `PackageMode='CARTON'`, but has no voucher QR/LabelId and no `FVN_ProductionOutputPallet` row. The print and receiving read models expose direct carton QR; warehouse receiving uses the same KhoCore MOVE transaction and receipt completion. It also normalizes the synthetic QtyPerPallet marker written by 391 to NULL without deleting any legacy pallet/package data. Prerequisites: 392 ledger entry and the 251/386 production output objects. DDL/procedure changes execute in SQL batches without a single encompassing transaction; if a batch fails, inspect object definitions and migration ledger before resuming. There is no automatic rollback because existing receipt/package facts must remain; use a reviewed forward repair. Apply on an isolated SQL Server after reviewing `MES.FVN_SchemaMigration`; do not run against production without the normal migration deployment gate. SQL Server 2016 RTM / compatibility 130; not executed in this session.

### Migration chain 386 → 391 → 392 → 393 (production output pallet optional)

Apply in numeric order with the intervening prerequisites present: `386`, `387`, `388`, `389`, `390`, `391`, `392`, `393`. Migration 391 requires ledger version `390`; migration 392 requires `381`, `384`, `385`, `387`, `388`, and `391`; migration 393 requires `392` and the production-output objects from `251`/`386`. Do not jump directly from 386 to 391 on a database whose ledger has not recorded 390, and do not force `-Reapply` for 391–393.

- **391 — optional pallet specification:** makes `FVN_ProductionPackSpec.QtyPerPallet` nullable and allows destination rules with no pallet quantity. FULL/SINGLE remain invalid without a pallet quantity. For CARTON, 391 temporarily writes the distribution line quantity into `QtyPerPallet` so the pre-393 package path can continue; this value is a compatibility marker, not a pallet specification. It does not rewrite existing package rows. Rollback is `Rollback/391_ROLLBACK.sql`; review its preconditions and do not roll it back after later migrations or package creation.
- **392 — component PO packaging cutover:** component PO label planning resolves active/effective `MES.FVN_PackagingSpec` rows with category `COMPONENT`; `UnitsPerCarton` is required and pallet settings are optional. Before running, reconcile/backfill active rows from `MES.FVN_ComponentPackSpec` using 385. 392 fails closed if an active source row has no matching unified spec and does not fall back to the old table. It records package-spec code/version in the issued QR snapshot; it does not delete or rewrite the old table or already issued PO/HU data.
- **393 — output CARTON-only:** removes the temporary 391 marker from CARTON distribution lines, requires CARTON voucher `QtyPerPallet`, QR and LabelId to remain NULL, and creates no pallet row for new CARTON-only packages. Existing FULL/SINGLE and historical pallet rows remain supported. 393 is forward-only in this chain; it has no automatic rollback. If a batch fails, inspect the migration ledger and live definitions before resuming.

The filename-based runners sort migrations numerically; gaps are allowed and do not imply a missing migration. `Tools/Apply-MesMigrations.ps1` now skips versions already present in `MES.FVN_SchemaMigration`. `SQL/FVN_PCTP/Tools/Run-MigrationChain.ps1` also uses numeric/suffix order and skips ledgered single-file versions; duplicate-version groups are intentionally not auto-skipped and are reported for review. Use a test copy and inspect the dry-run plan before execution.

### Read-only checks for 392/393

- `Diagnostics/392_PackagingSpec_Reconciliation_READONLY.sql` compares each `FVN_ComponentPackSpec` row with its 385-converted `FVN_PackagingSpec` row. It performs no writes; review unmatched/field-difference results before a cutover decision.
- `Diagnostics/393_CartonOnly_Postcheck_READONLY.sql` checks live procedure/view definitions plus CARTON voucher, line, pallet and carton invariants after 393. It is diagnostic only and must not be treated as migration repair.

### Migration 394 — repair CARTON direct-line schema after a partial 393 run

Apply after migration 392 when 393 failed before completing its schema batch, or after 393 when its ledger entry exists but live schema/modules are incomplete. 394 requires the output base tables and the MES ledger; it does not require 393 to be ledgered, because a compile failure in 393 can leave it unrecorded. It is idempotent and records version 394 only after schema and module repair.

The migration puts schema DDL in separate batches before dependent modules compile. It guards `Voucher.PackageMode`, `Carton.DistributionLineId`, nullable `Carton.PalletId`, the parent CHECK, FK and filtered indexes. Before running, inspect legacy constraints/indexes and data that could block dropping `UQ_FVN_OutputCarton_No`, changing `PalletId`, validating the direct-line FK, or creating filtered unique indexes. Run on an isolated test DB and inspect `MES.FVN_SchemaMigration`; the unrelated `dbo.FVN_SchemaMigrations` baseline does not establish MES migration status.

394 redefines the PackageBuild/print/receipt/slot/claim/worklist/status objects after schema repair. CARTON mode is derived from `DistributionLine.LabelMode`; carton joins use `Carton.DistributionLineId`; pallet joins remain for legacy packages. `@PalletQr` and the `PalletQr` result adapter are retained. It does not change KhoCore MOVE or ReceiptComplete transaction behavior. It does not rewrite package/receipt data. Review live definitions and the post-check after execution; no automatic rollback is provided.

### Migration chain 386 → 391 → 392 → 393 → 394 (production output pallet optional)

Apply migrations in numeric order with intervening prerequisites present: `386`, `387`, `388`, `389`, `390`, `391`, `392`, `393`, then `394` when required to repair an incomplete 393 deployment. 391 requires ledger 390; 392 requires 381, 384, 385, 387, 388 and 391; 393 requires 392 and production-output objects from 251/386; 394 requires 392 and the output base tables. For a clean test deployment, first run and verify 393, then run 394 as the idempotent module/schema repair. For a partially applied 393, inspect the MES ledger and schema before choosing 394; do not rerun 393 if its ledger version is present. Never infer MES status from the dbo baseline ledger.

### Migration 395 — Component PO issue-plan snapshot alignment

Apply after 392 when `PHÁT HÀNH TEM HU` fails because `usp_FVN_ComponentPO_IssueLabels` calls the 392-updated `usp_FVN_ComponentPoLine_LabelPlanCore` with an old caller temp table. Migration 392's core now inserts `PackageSpecCode`/`PackageSpecVersion` into `#Plan`, but the issue caller from 381/383 still declared only PurchaseOrderLineId, Seq, TemOrdinal, LotNo and Qty. 395 updates that caller definition idempotently so the temp table carries the two FVN_PackagingSpec snapshot values. It adds no persistent PackageSpec columns and does not replace spec identity with LabelMode; component PO labels use the COMPONENT/CARTON label contract. If the live procedure definition differs from the known old temp-table shape, 395 fails closed for manual review. It is forward-only; the migration ledger records version 395 after the procedure update.

After 395, verify `MES.FVN_SchemaMigration` version 395, then retry issue/print on an isolated DB with an active effective COMPONENT `FVN_PackagingSpec` row. The 16/A4 supplier set is the component CARTON HU set; pallet carton counts in the packaging spec remain optional and do not create a component pallet label in this flow.

### Migration 396 — Component PO FVN v3 QR pre-issue HU width

Apply after 395. The 381 Component PO issuer stores FVN v3 QR payloads in `ComponentLot` and `HandlingUnit` columns widened to `nvarchar(850)`, while the pre-issue HU helper from 338 still accepted only 120 characters and copied into `nvarchar(500)`. A ComponentLot trigger invokes that helper during issue, so the obsolete check can roll back label issuance before the 16/A4 print flow receives any rows. Migration 396 updates the helper's local width and guard to 850, matching `FvnLabelCodec.MaxQrLength`, and hashes the applock resource so payloads longer than the SQL applock resource limit do not truncate. It is idempotent, requires ledger versions 338, 381 and 395, fails closed if the live helper differs from its known shape, and records 396 after the procedure update. It changes no QR format or stored label data and does not alter receiving/KhoCore transaction paths.

On a test DB, verify MES ledger 396, then use `PHÁT HÀNH TEM HU` and the supplier 16/A4 print action for a released PO with an active effective COMPONENT `FVN_PackagingSpec`. Confirm generated LOT/HU rows have non-empty QR payloads within 850 characters, then print/reprint. If issue still fails, capture the first SQL error and helper/trigger definitions; do not manually insert LOT/HU rows or raise the limit beyond the codec contract.

### Migration 397 — adopt the pre-issue HU during Component PO issuance

Apply after 396. `IssueLabels` inserts `FVN_ComponentLot`, whose AFTER INSERT trigger runs `EnsurePreIssueHU` and creates the HU/content/lifecycle. The old issuer then attempted a second HU insert with the same FVN v3 QR, violating `UQ_FVN_HandlingUnit_Qr`. 397 updates `IssueLabels` to find and adopt that HU by exact QR under update/hold locks, attach its planned `LabelId`, validate the existing HU content, and skip a duplicate lifecycle event. It requires ledger 395 and 396, is idempotent, and fails closed if the live procedure shape differs from the expected 395 definition. Failed IssueLabels transactions roll back both trigger and caller work; after applying 397, retry through the normal IssueMissing/PlanLabels flow, which recomputes the outstanding plan. Do not delete the unique QR constraint or manually create HU/LOT rows.

### Migration 398 — compact Component PO QR with legacy FVN v3 read support

Apply after 397 and before deploying the app build that emits compact QRs. The new form is `FVN3C|LabelId|Site|PartNo|LotNo|Qty|Uom`, emitted only for one-LOT COMPONENT/CARTON labels carrying a packaging-spec snapshot and only when all tokens fit the compact ASCII grammar. `PackageSpecCode`/version and the repeated JSON property names are omitted from the QR; the spec snapshot remains in the existing SQL plan/HU fields. The parser and SQL validator continue to accept stored `FVN|<Base64URL(JSON)>` payloads.

398 updates `ufn_FVN_QrV3Check` and `ufn_FVN_QrV3Json`; the latter normalizes compact payloads to the existing JSON shape so IssueLabels and other SQL semantic checks continue unchanged. The existing `UQ_FVN_HandlingUnit_Qr` remains in place; `LabelId` remains embedded in every compact QR and the SQL check requires it to match the supplied identity. No QR/label data is rewritten. Verify new PO QR lengths (target <=120 for the representative one-LOT PO), `LabelId`/LOT/Qty/Uom against the printed fields, old JSON QR scans, and issue retry. `@PalletQr`/`PalletQr` and KhoCore/ReceiptComplete paths are not changed.

### Migration 399 — pair each IssueLabels QR with its plan LabelId

Apply after 398. The multi-line `IssueLabels` cursor previously selected its expected LabelId from `FVN_LabelIdentity` and then performed a separate TVP lookup for `QrPayload`; both variables could retain a prior cursor row if a lookup returned no row. 399 resets both per iteration and joins the TVP directly to `FVN_LabelIdentity` using the current plan idempotency key, Site, category and type. It also exposes `HandlingUnit.LabelId` from `ComponentPO_LabelList` so C# print preparation checks both the ComponentLot and HU LabelIds against the QR. The migration fails closed if live procedures differ from known shapes. The C# pre-issue table builder verifies each QR decodes to its own snapshot LabelId and rejects duplicate IDs before sending the TVP. Apply 399 after 397/398, verify its ledger entry, then retry the normal IssueMissing/16-A4 path. If a row still fails the validator, capture the failing PlanKey/expected LabelId and QR prefix/embedded LabelId for diagnosis; do not alter the unique QR constraint.
### Migration 400 — repair live compact QR validator after 68011

The DB postcheck returned `(MatchingIdResult=0, DifferentIdResult=0, NormalizedJson=NULL)` after the original 400 had altered both functions. The parser boundaries, UUID length, QtyText and binary LabelId comparison were valid for the probe. The validator's compact token `PATINDEX` pattern included hyphen inside a bracket expression. Migration 400 now removes allowed hyphens from LabelId/Site/Part/LOT/UOM before applying the invalid-character pattern. This keeps the remaining whitelist check explicit and prevents hyphen range parsing from rejecting UUID and Part/LOT tokens. The JSON normalizer uses the same validator, so it now proceeds to build JSON after the compact probe passes.

400 is forward-only and idempotent. It requires ledger 398 and 399, reapplies both functions, returns the three probe values, throws 68105 unless they are `1`, `0`, and non-NULL JSON, and only then conditionally inserts the 400 ledger row. No QR/HU data, `UQ_FVN_HandlingUnit_Qr`, stock path, KhoCore/ReceiptComplete, or `@PalletQr`/`PalletQr` is modified.

To recover a DB where ledger 400 already exists, select and run only the two `ALTER FUNCTION` batches and the following postcheck batch in the migration file (from the first `ALTER FUNCTION` through the `THROW 68105` postcheck). Do not rerun the final ledger insert batch. The full migration file is also safe to rerun: the ledger insert is guarded by `IF NOT EXISTS` and does not duplicate version 400. Run against `FVN_PCTP` with a batch-aware executor.

After the rerun, the postcheck result set must show matching ID `1`, different ID `0`, and non-NULL `NormalizedJson`:

```sql
DECLARE @Qr nvarchar(120)=N'FVN3C|00000000-0000-0000-0000-000000000001|HN|P-1|L-1|1|PCS';
SELECT MES.ufn_FVN_QrV3Check(@Qr,'00000000-0000-0000-0000-000000000001') AS MatchingIdResult,
       MES.ufn_FVN_QrV3Check(@Qr,'00000000-0000-0000-0000-000000000002') AS DifferentIdResult,
       MES.ufn_FVN_QrV3Json(@Qr) AS NormalizedJson;
```

### Migration 401 — Site/category HU v3 JSON template catalog

Apply after 400. 401 creates `MES.FVN_HuLabelTemplate` as a versioned catalog scoped by Site and `COMPONENT`/`WIP`/`FG`, with Draft/Active/Inactive state, effective dates and one active default per Site/category. JSON is checked with `ISJSON`; edits to non-Draft rows must be saved as a new version. The migration requires the MES ledger, 400 and both live v3 QR UDFs. It does not seed sample business templates and does not modify `MES.FVN_PackagingSpec`, the 880 existing COMPONENT packaging specifications, the static label renderer/layout store, HU/QR data, `@PalletQr`/`PalletQr`, or KhoCore/ReceiptComplete.

Run the whole file with the repository's batch-aware migration runner. The ledger insert is guarded, so rerunning after a successful 401 is idempotent. Inspect the migration's postcheck and the `401` ledger row. If the catalog has no rows, that is an unseeded catalog, not a failed migration; only add templates approved for that Site/category. The UI is available from the FVN v3 QR inspector (`Quản lý mẫu HU v3…`) and packaging-spec screen (`Mẫu tem HU v3…`). Active catalog rows are versioned JSON definitions and do not automatically replace the existing production print renderer.

Quick read-only checks on `FVN_PCTP` (replace `VN2W` with the target Site):

```sql
DECLARE @Site nvarchar(30)=N'VN2W';
SELECT C.LabelCategory,COUNT_BIG(P.PackagingSpecId) AS SpecCount,
       SUM(CASE WHEN P.IsActive=1 AND P.EffectiveFromUtc<=SYSUTCDATETIME() AND (P.EffectiveToUtc IS NULL OR P.EffectiveToUtc>SYSUTCDATETIME()) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ActiveEffectiveCount
FROM (VALUES('COMPONENT'),('WIP'),('FG')) C(LabelCategory)
LEFT JOIN MES.FVN_PackagingSpec P ON P.SiteCode=@Site AND P.LabelCategory=C.LabelCategory
GROUP BY C.LabelCategory ORDER BY C.LabelCategory;

SELECT C.LabelCategory,COUNT_BIG(T.TemplateId) AS TemplateCount,
       SUM(CASE WHEN T.TemplateStatus='ACTIVE' THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ActiveCount,
       SUM(CASE WHEN T.TemplateStatus='ACTIVE' AND T.IsDefault=1 THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ActiveDefaultCount
FROM (VALUES('COMPONENT'),('WIP'),('FG')) C(LabelCategory)
LEFT JOIN MES.FVN_HuLabelTemplate T ON T.SiteCode=@Site AND T.LabelCategory=C.LabelCategory
GROUP BY C.LabelCategory ORDER BY C.LabelCategory;

SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('395','396','397','398','399','400','401') ORDER BY TRY_CONVERT(int,MigrationVersion);
```

### Migration 402 — block MANUAL plan demand from shared request/review

Apply after 401 and require migrations 183, 184, 187 and 337. The dependency chain is 183 → 184 → 187 for request/review schema, 336 → 337 for ProductPartSource, and 400 → 401 → 402 → 404 for the guard sequence. If 337 ProductPartSource schema drift is present, take a verified backup, run 403, verify the column/default/check metadata, then apply 402 and 404. Migration 402 adds SQL-side triggers on FVN_ComponentRequest and FVN_ComponentDemandReview to reject inserts/updates linked to a ProductPartSource='MANUAL' plan line. Migration 404 first fails closed if such legacy rows already exist, then blocks changing a plan line to MANUAL when common request/review rows are attached. The application service also rejects MANUAL demand detail, review and reclassification before invoking the common IFS workflow. MANUAL BOM preview and its separate demand snapshot remain readable in the Manual BOM screen. No inventory, HU, receipt or IFS behavior changes.

Migration 402 checks those ledger prerequisites separately from schema drift. If it reports 183/184/187 missing, apply the missing numbered migrations through the batch-aware runner in dependency order; do not bypass the guard or rerun already-ledgered migrations. If the ledger exists but an exact object/column check fails, investigate schema drift instead of renaming the guard target.

Apply with the batch-aware runner. Verify ledger 402, then on an isolated DB confirm an IFS plan can still open and submit a request review, while MANUAL plan request/review attempts fail with the explicit guard message. Do not test by inserting stock or request rows directly into production.

### Migration 403 — repair ProductPartSource drift from 337

Use only when migration 337 is ledgered but `MES.FVN_ProductionPlanLine.ProductPartSource` or its named default/check constraint is missing. Take and verify a database backup first. Run 403 through the batch-aware runner, inspect its success result and schema metadata, then run 402 and 404 in order. 403 does not touch migration ledger, does not modify 337, and does not repair other 337 procedures/triggers/tables. If the column exists with a different type, length, nullability, default policy, or conflicting check definition, 403 fails closed for manual investigation. No index on ProductPartSource is defined by 337.

### Migration 404 — block MANUAL source transition with common demand

Requires 402 and the 337/183/187 schema it already guards. After a verified backup, run through the batch-aware runner. It first fails closed when a common request/review is already attached to a MANUAL plan line; reconcile those rows instead of deleting or rewriting them. It then blocks updates that change `ProductPartSource` while common request/review rows remain attached. It does not change existing demand or inventory rows and does not modify migration 337. Verify ledger 404 and test IFS requests remain usable, MANUAL request/review remain rejected, and changing an IFS plan with request/review to MANUAL is rejected.

### Migration 409 — Production Control Tower department and line filters

Apply after 047 and before deploying the application build that passes `@DepartmentCode` and `@ProductionLineCode` to `MES.usp_FVN_ProductionFlow_Dashboard`. Migration 409 alters only that read-only procedure, adding optional parameters whose NULL/empty values preserve the existing dashboard result. Department classification comes from the active `MES.FVN_ProductionLotCodeMap` row joined by `ProductionPlanLine.SiteCode + ProductionLineCode`; this same row supplies `DepartmentCode`. The mapping masters are `dbo.FVN_ProductionDepartment` and `dbo.FVN_ProductionLine`; `MES.FVN_ProductionDepartmentRelation` remains an authorization-related visibility rule, not the source of a line's owner department. No table, stock, workflow, or migration-history rows are backfilled. Apply through the batch-aware runner; verify 409 ledger and compare NULL/empty parameter results with the pre-409 dashboard on a disposable DB. Do not apply to a real DB without the normal reviewed deployment process.

### Migration 335B — Slot-aware stocktake freeze fence

Apply after migrations 206 and 334. Migration 206 originally fences inventory movements by (SiteCode, LocationNo). Migration 334 makes the canonical balance and transaction ledger Slot-granular, but the old trigger still ignored FromSlotId / ToSlotId; therefore a freeze for one physical warehouse could block another physical Slot sharing the same IFS Location. Migration 335B adds MES.vw_FVN_StocktakeFrozenSlot and replaces the ledger trigger so a positive SlotId is checked against the exact frozen Slot. Legacy/unallocated SlotId 0 or NULL remains fail-closed for a Location covered by any frozen Slot. It does not automatically unfreeze existing records or change stock quantities.

Before applying, take a verified backup and inspect active rows in MES.FVN_StocktakeFreeze. Apply with the batch-aware runner, then verify ledger 335B and the returned active-freeze detail (StocktakeId, Site, Area, Warehouse, Location, Slot and status). If a freeze is genuinely abandoned, use the controlled MES.usp_FVN_Stocktake_Unfreeze flow with an authorized actor and reason; do not delete freeze rows manually. Test on a restored copy with two physical Slots sharing one Location: freeze one warehouse/Slot, confirm its movements and SlotId 0 are blocked, and confirm a movement in the other positive Slot is not blocked. The trigger continues to block movements into/out of the frozen Slot until unfreeze or that stocktake's own APPROVED posting.
## Migration number collision repair (2026-12-28)

The original package contained duplicate numeric prefixes 335, 412 and 413. The migration ledger stores the full migration code, so both members of each pair now have distinct suffixes. The old unsuffixed ledger values are retained as historical evidence only; the suffixed scripts are the canonical identifiers for future deployments. Do not rerun a script when its suffixed ledger row already exists.

- **335A — Production output LOT supplement and continued numbering.** Renamed from the first 335 file. Apply after 257, 319 and 334. Migration 336 now explicitly requires ledger `335A`. This data-bearing supplement is forward-only; there is no automatic rollback because production output/LOT facts may already depend on it.
- **335B — Slot-aware stocktake freeze fence.** Renamed from the second 335 file. Apply after 206 and 334. Verify ledger `335B`. Rollback: `Rollback/335B_ROLLBACK.sql`; it restores the conservative Location-level trigger from 206 and keeps existing freeze rows (so rollback may block more Slots, never fewer).
- **412A — CORQ-issued HU delivery claim guard.** Renamed from the first 412 file. Apply after 411. Migration 422 also requires `412A`. Rollback: `Rollback/412A_ROLLBACK.sql`.
- **412B — HU split/merge source and DRAFT-output guards.** Renamed from the second 412 file. Apply after 411. It creates only the four guard triggers and records `412B`; it does not change HU status. Rollback: `Rollback/412B_ROLLBACK.sql`.
- **413A — Delivery legacy-session gap guard.** Renamed from the first 413 file. Apply after both 412A and 412B. Migrations 415 and 420 now require `413A`. Rollback: `Rollback/413A_ROLLBACK.sql`.
- **413B — Handling Unit label LOT-chain decimal rendering.** Renamed from the second 413 file. Apply after 378 and verify the `MES.vw_FVN_HandlingUnitLabel` definition before/after. Rollback: `Rollback/413B_ROLLBACK.sql`.

For a database that previously recorded only an ambiguous unsuffixed value (`335`, `412` or `413`), do not infer which historical file ran from the ledger alone. Review the actual object definitions on a restored clone, then apply only the corresponding suffixed migration when its effects are not already present. The suffixed identifiers are canonical; production deployment remains gated on clone preflight and object verification.

## 448 - Console linh kiện NG

Chạy sau 193, 300, 377, **cùng lúc** với bản ứng dụng mới (`ScrapConsumed` thêm `@IdempotencyKey`). Tự sinh mã phiếu, 4 thủ tục lookup, guard double-submit/giao bù. Rollback: `Rollback/448_ROLLBACK.sql`. Chưa chạy trên SQL Server.
