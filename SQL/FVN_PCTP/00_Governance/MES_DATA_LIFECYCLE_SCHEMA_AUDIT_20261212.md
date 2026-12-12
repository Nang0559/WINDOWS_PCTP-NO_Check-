# MES Data Lifecycle — Schema Audit Addendum (2026-12-12)

**Status:** Read-only schema audit reviewed. Gate A is partially complete. This addendum supersedes the earlier statement that the schema-audit output was still outstanding. It does **not** authorize archive DDL, data movement, or cleanup.

**Source:** User-provided output from `DataLifecycle_SchemaAudit.sql`, database `FVN_PCTP`, completed `2026-12-12 23:20:27 +07:00`.
**Execution result:** `READ_ONLY: no schema/data changes were made.`

## 1. Database and physical layout

- SQL Server 2016 RTM-GDR, version `13.0.1742.0`, Standard Edition, compatibility level 130.
- Recovery model FULL; page verification CHECKSUM; READ_COMMITTED_SNAPSHOT is OFF.
- Data file: 520 MB; log file: 264 MB.
- The placement result contains 298 table/index allocation rows. Every reported row is on filegroup `PRIMARY`.
- No partition function or partition scheme is assigned to the reported objects; no partitioned table/index was found.

**Decision:** Do not add partitioning or filegroups for lifecycle purposes now. The measured MES business data is small, and partitioning would add complexity without a demonstrated performance or capacity benefit.

## 2. Largest measured tables

| Object | Approx. rows | Reserved |
|---|---:|---:|
| `IFS.FVN_SyncStageRow` | 82,334 | 307.27 MB |
| `IFS.FVN_InventoryPart` | 3,779 | 30.71 MB |
| `IFS.FVN_BomComponent` | 6,216 | 29.83 MB |
| `IFS.FVN_PartCatalog` | 4,914 | 19.63 MB |
| `IFS.FVN_SalesPart` | 2,065 | 13.02 MB |
| `dbo.FVN_SlotLot` | 8,773 | 5.66 MB |
| `IFS.FVN_BomHeader` | 3,586 | 5.20 MB |
| `IFS.FVN_InventoryPartDefaultLocation` | 3,766 | 5.09 MB |
| `IFS.FVN_BomAlternative` | 3,588 | 4.95 MB |
| `IFS.FVN_SalesPartCrossReferenceAlias` | 2,014 | 3.77 MB |
| `IFS.FVN_SalesPartCrossReference` | 1,961 | 3.52 MB |
| `IFS.FVN_ProductionLinePart` | 2,349 | 3.45 MB |

The largest measured object is IFS staging, not MES transactional history. IFS master-data mirrors (InventoryPart, BOM, SalesPart, locations, aliases) are active reference/synchronization data and must not be treated as historical MES archive candidates merely because they are sizeable.

The MES objects remain small in this snapshot: `MES.FVN_ComponentLot` 2,278 rows / 1.86 MB; `MES.FVN_DeliverySessionLine` 448 / 0.72 MB; `MES.FVN_MaterialLot` 635 / 0.66 MB; `MES.FVN_InventoryTransaction` 49 / 0.28 MB; `MES.FVN_InventoryBalance` 14 / 0.21 MB. The profile snapshot separately reports 49 delivery sessions, 41 with a close timestamp and 8 without one.

## 3. Foreign-key graph

The audit reports:

- 452 foreign-key constraints.
- 0 disabled constraints.
- 5 enabled but untrusted constraints (`is_not_trusted = 1`).
- 659 indexes, none disabled; 495 are unique indexes.
- The graph crosses `dbo`, `MES`, `IFS` and `SEC`; this is not a self-contained MES-only schema.

### 3.1 Five untrusted foreign keys

| Child table | Constraint | Referenced table |
|---|---|---|
| `dbo.FVN_ProductionLine` | `FK_FVN_ProductionLine_Site` | `dbo.FVN_PCTPSite` |
| `MES.FVN_MaterialLot` | `FK_FVN_MaterialLot_IFSSupplier` | `IFS.FVN_Supplier` |
| `MES.FVN_ProductionLotCodeMap` | `FK_FVN_ProductionLotCodeMap_IfsLine` | `IFS.FVN_ProductionLine` |
| `MES.FVN_ProductionLotCodeMap` | `FK_FVN_ProductionLotCodeMap_SiteDeptLine` | `dbo.FVN_ProductionDepartment` |
| `MES.FVN_ProductionPlanLine` | `FK_FVN_PlanLine_Shift` | `MES.FVN_ProductionShift` |

Untrusted does not prove that orphan rows exist; it means SQL Server is not treating the constraint as fully validated. Before any archive operation involving these entities, run explicit orphan checks and reconcile the data. Only after the checks pass should a separate reviewed change validate constraints with `WITH CHECK CHECK CONSTRAINT`. This addendum does not perform that operation.

### 3.2 Canonical identity and ledger anchors

The direct inbound FK counts are significant:

- `MES.FVN_MaterialLot`: 47 referencing FK constraints.
- `MES.FVN_InventoryTransaction`: 28 referencing FK constraints.
- `MES.FVN_InventoryBalance`: 1 referencing FK (`MES.FVN_MaterialReservation`).
- `MES.FVN_DeliverySession`: 5 child relationships.
- `MES.FVN_DeliverySessionLine`: 2 child relationships.
- `MES.FVN_HandlingUnit`: 9 child relationships.
- `MES.FVN_ProductionLot`: 10 child relationships.
- `MES.FVN_ProductionOrder`: 7 child relationships.

Examples of MaterialLot dependants include component issue/receipt, component LOT combination/transfer, delivery allocation/scan, handling-unit content/events, inventory balance/transaction, reservations, production LOT/genealogy, stocktake, and legacy traceability tables.

Examples of InventoryTransaction dependants include delivery command ledger, component issue/receipt, customer-order PART issue/receive/return, delivery allocation, handling-unit events, production operation execution/transfer, stocktake events/lines, voucher postings, material receipt lines, and reversal links.

**Decision:** Keep `MES.FVN_MaterialLot` as a stable identity anchor and keep `MES.FVN_InventoryBalance` as the only current quantity authority in HOT. Do not physically move or split `MES.FVN_InventoryTransaction` yet: its 28 inbound FK relationships require an explicit reference-preservation design first. A logical WARM classification does not imply that the parent rows can simply be moved to another table/schema.

### 3.3 Remaining legacy FK dependencies

The audit still reports 12 FK relationships to three legacy tables:

- `dbo.FVN_LUUPHIEUGIAOHANG`: 6 references.
- `dbo.FVN_DeliveryCommandLedger`: 4 references.
- `dbo.FVN_SlotLot`: 2 references.

`dbo.FVN_SlotLot` contains 8,773 rows in the table-size result. In particular, the delivery-pick detail and quarantine-release audit constraints still reference it. The referenced legacy objects cannot be dropped or relocated solely because they are not canonical quantity sources or because another legacy table currently has zero rows.

## 4. Migration ledger reconciliation

The audit reports 278 rows in `MES.FVN_SchemaMigration`, with the latest numeric migration at 280. The ledger contains alpha-suffixed versions such as `192A`, `209A` and `209B`; therefore, gaps in the numeric sequence must be reconciled rather than automatically treated as failed deployments.

The target database ledger does not show versions `071`, `072`, `169` or `246`, although matching migration files exist on the reviewed branch:

- `071_IFS_SelectiveApplyGuardFvnCompatibility.sql`
- `072_IFS_SelectiveApplyGuardSemicolonFix.sql`
- `169_MES_LotLayoutHardeningRetireGateSeedDb57.sql`
- `246_IFS_PartDefaultLocationMapHub.sql`

The ledger also does not show `130` or `131`; no matching `130_*` or `131_*` migration file was found in the current MES migration directory listing.

This is a deployment/ledger reconciliation item. In particular, the absence of `169` conflicts with the earlier operational expectation that LOT-layout hardening had been applied. Do **not** rerun any of these scripts blindly. First compare each script's postconditions with the live object definitions and data, then record a controlled disposition. The scripts are not lifecycle migrations and are not part of this archive work.

## 5. Preliminary lifecycle classification

| Entity group | Preliminary tier | Reason / restriction |
|---|---|---|
| `MES.FVN_InventoryBalance` | HOT | Sole current quantity authority; never archive as a second balance. |
| `MES.FVN_MaterialLot` | HOT identity anchor | 47 inbound FK relationships; preserve stable key resolution. |
| `MES.FVN_InventoryTransaction` | HOT pending redesign; logical WARM history candidate | 28 inbound FK relationships; cannot move parent rows without preserving all references. |
| Open/incomplete delivery sessions and all active children | HOT | 8 sessions have NULL close timestamp in the profile; null is not terminal. |
| Closed delivery-session aggregates | WARM candidate after reconciliation | Must include session, lines, scans, allocations, rejection evidence, HU claims and transaction references. |
| Completed production/component/NG/QC aggregates | WARM candidate after terminal-state and dependency checks | Parent/child workflow relationships must be moved consistently. |
| Old reconciled WARM aggregates | COLD candidate after approved retention | Retention and legal/audit holds are not yet approved. |
| `IFS.FVN_SyncStageRow` | Separate technical staging lifecycle | 82,334 rows / 307.27 MB; no cleanup until batch-state and retention policy are approved. |
| IFS master-data mirrors | Active reference data | Not MES history; refresh/snapshot lifecycle must be designed separately. |
| Legacy delivery/slot references | KEEP until dependency retirement | 12 FK relationships remain to three legacy tables. |

This classification is preliminary. It does not mark any row as eligible for movement.

## 6. Gate A status and next work

**Completed from this audit:** database/file profile, table-size inventory, table-level FK graph, index inventory, filegroup/partition placement, expected-table existence checks, and migration-ledger snapshot.

**Still required before archive DDL:**

1. Investigate the five untrusted FKs with read-only orphan queries; do not disable or drop them.
2. Reconcile migration ledger versions 071, 072, 169 and 246 against live postconditions and branch scripts. Do not rerun them blindly.
3. Capture module dependencies and callers not covered by the table FK graph: views, procedures, functions, triggers, synonyms, dynamic SQL references and application repositories.
4. Confirm all inbound and outbound references for each proposed aggregate, including cross-schema and any cross-database references.
5. Produce an entity-by-entity archive matrix with source table, parent/child set, terminal predicate, zero-balance/reservation rule, identity-anchor rule, and reconciliation query.

Only after those steps should Gate B (business retention and terminal-state approval) be finalized. Gate C may then add non-destructive archive metadata and explicit WARM/COLD structures. No row movement, deletion, partitioning, or IFS-stage cleanup is authorized by this audit.

## 7. Current decision

Remain on one `FVN_PCTP` database and keep MES business records in their current operational tables for now. The audit strengthens the case against premature partitioning or archive movement: MES volumes are small, the FK graph is broad, five constraints are untrusted, and several legacy references remain. Continue with read-only dependency and migration reconciliation first.
