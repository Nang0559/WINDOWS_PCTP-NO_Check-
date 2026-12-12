# PCTP MES — Data Lifecycle & 20-Year Retention Design

**Baseline source:** commit \`3357c1d99ee518af905275422d29b91e65a65c20\`  
**Target branch:** \`fix/customer-label-scan-routing\`  
**Decision:** retain all data in the \`FVN_PCTP\` database; separate operational and historical storage zones using SQL Server filegroups and, where justified, table partitioning.  
**Status:** architecture proposal and read-only audit package only. No production schema or data is changed by this design.

## 1. Goals and invariants

1. Retain business, inventory, production, quality, delivery, LOT and genealogy history for at least 20 years (subject to the company's legal/quality retention schedule).
2. Keep operational queries focused on current data without making historical records inaccessible.
3. Preserve the canonical inventory model:
   - \`MES.FVN_InventoryBalance\` remains the only current quantity authority.
   - \`MES.FVN_InventoryTransaction\` remains the immutable movement ledger.
   - \`MES.FVN_MaterialLot\` remains the LOT identity/master.
   - Genealogy and delivery evidence remain traceable by their stable keys.
4. No fiscal close or archive job may silently delete business evidence.
5. No destructive cleanup until row counts, relationships, reconciliation, restore tests and application read paths have been verified.
6. All new SQL must remain SQL Server 2016-compatible unless a separately approved minimum engine version is formally adopted. Do not introduce \`CREATE OR ALTER\`, \`STRING_AGG\`, or later-only syntax into the existing migration stream.

## 2. Engine decision and deployment gate

The repository README currently declares SQL Server 2016 RTM (13.0.1742.0), compatibility level 130 as the baseline. The owner has confirmed that the server can be upgraded.

SQL Server 2016 SP1 introduced partitioning support across editions, but SP1 is only the technical feature floor and is not a sensible long-term target. Microsoft lists SQL Server 2016 extended support as ending on 15 July 2026. Since this design is being prepared after that date, do not plan a new 20-year MES platform around SQL Server 2016 unless the organization has an approved Extended Security Updates arrangement.

**Preferred upgrade target for the currently reported Windows Server 2016 host:** evaluate SQL Server 2022 Standard side-by-side first. Microsoft documents SQL Server 2022 as supported on Windows Server 2016 and later; SQL Server 2022 extended support currently runs to 11 January 2033. SQL Server 2025 is not supported on Windows Server 2016, so that target requires an operating-system upgrade as well. This is a compatibility recommendation, not an approval to upgrade production without testing.

Before any production upgrade or partition DDL:
- confirm the installed Windows Server edition/build and SQL Server edition/build from the read-only audit;
- restore a recent production backup to a test environment and test all migration scripts, stored procedures, WinForms data access, SQL drivers/providers, reports, jobs, backup/restore and IFS integration;
- run application compatibility assessment and compare query plans/performance under the intended database compatibility level;
- take and test a full backup and define rollback/side-by-side cutover;
- retain database compatibility level 130 initially unless a separate application compatibility review approves raising it.

Do not infer partitioning availability from a client tool or database compatibility level. It is an engine/edition capability and must be verified after upgrade. Keep the new MES SQL code conservative and SQL Server 2016-compatible where practical; the upgrade should unlock supported engine features without introducing unnecessary syntax churn.

## 3. Storage zones in one database

Use filegroups within \`FVN_PCTP\`, not a second archive database:

| Zone | Proposed filegroup | Contents | Access pattern |
|---|---|---|---|
| Operational | \`FG_MES_HOT\` | Current operational partitions and active indexes | Frequent read/write |
| Historical | \`FG_MES_ARCHIVE\` | Closed older partitions of selected append-heavy history tables | Mostly read |
| Metadata | \`PRIMARY\` initially | Master data, fiscal controls, small config tables | Frequent read/write |

A filegroup is a logical storage boundary. It improves physical I/O isolation only when its files are placed on storage with an appropriate independent I/O profile. If both filegroups are on the same disk/LUN, the separation is organizational and operational, not a guaranteed speed improvement.

Do not hardcode MDF/NDF paths in migrations. Filegroup and file provisioning must be an environment-specific DBA deployment step. After backup/restore testing, historical filegroups may be considered for read-only status, but only after all required indexes, LOB data and dependent objects are accounted for.

## 4. What should and should not be partitioned

### First candidate: append-heavy transaction/event history

Subject to the audit results, evaluate:
- \`MES.FVN_InventoryTransaction\` — business time candidate: \`TransactionAtUtc\`.
- \`MES.FVN_MaterialExecutionEvent\` — business time candidate: \`EventAtUtc\`.
- \`MES.FVN_DeliveryScan\` / \`MES.FVN_DeliveryAllocation\` — use the actual immutable event/created timestamp confirmed by catalog audit.
- \`dbo.FVN_StockHistory\`, \`dbo.FVN_InspectionLog\`, delivery/QR evidence tables — only after their actual schema, row volume, access paths and FK dependencies are measured.

Monthly partitions are the initial default for very high-volume event tables; quarterly partitions may be better for smaller tables. Do not choose a granularity until row growth and maintenance cost are known. Maintain future empty partitions and use a controlled sliding-window process.

### Keep non-partitioned initially

- \`MES.FVN_InventoryBalance\`: current state, small relative to ledger, no 20-year event history.
- \`MES.FVN_MaterialLot\`: stable identity/master referenced by many records.
- Part/site/customer/warehouse/slot master tables and configuration.
- Active orders, open delivery sessions, active CORQ requests and other in-flight work.

### Important key and foreign-key constraints

The original inventory ledger design has a surrogate transaction identity, an idempotency unique key, and a self-reference for reversals. Other later tables may reference its transaction ID. SQL Server partitioning changes index-alignment constraints; partition switching has stricter requirements than ordinary partition elimination.

Therefore:
- do not alter the existing primary key, unique idempotency key, or FK graph in the first partition migration;
- first inventory every inbound/outbound FK and index;
- do not promise fast partition SWITCH as an initial capability;
- if a selected table cannot be safely partitioned without breaking its stable key contract, keep it non-partitioned and use an archive-table or filegroup strategy designed specifically for its constraints;
- do not add a date column to a unique key merely to satisfy partition alignment without reviewing every FK and idempotency caller.

The initial objective is partition pruning and storage placement, not partition switching at any cost.

## 5. Fiscal close is a control workflow, not an archive operation

Proposed control tables (names are provisional until the schema audit is reviewed):
- \`MES.FVN_FiscalCalendar\`: fiscal calendar per Site, start/end dates and timezone policy.
- \`MES.FVN_FiscalPeriod\`: period/year, status (OPEN, CLOSING, CLOSED, REOPENED), close owner and timestamps.
- \`MES.FVN_FiscalCloseRun\`: close execution, checkpoints, counts, reconciliation results and approval.
- \`MES.FVN_FiscalCloseException\`: unresolved documents, open sessions, unposted scans, unacknowledged integrations and other blockers.
- \`MES.FVN_FiscalPeriodAudit\`: immutable transition/audit trail.

Close sequence:
1. Acquire a site/period application lock; prevent concurrent close.
2. Check open production orders, open material/component requests, incomplete delivery sessions, unposted inventory movements, unresolved NG/QC, pending IFS outbox items and reconciliation exceptions.
3. Reconcile opening balance + receipts + production receipts + returns + transfers in − issues − scrap − transfers out against closing balance, by Site/Part/LOT/Location/StockState.
4. Snapshot signed close totals and exception list; require approval.
5. Mark period CLOSED and reject backdated posting into that period.
6. Corrections are posted as authorized reversals/adjustments in an open period with original transaction reference; never update/delete historical ledger rows.
7. Reopen is a privileged, audited workflow, not a direct status update.

Fiscal close does not automatically move, compress, detach or delete data.

## 6. Retention and archive policy

Provisional policy model:
- \`MES.FVN_DataRetentionPolicy\`: object/data class, minimum retention years, eligibility rule, archive target, legal-hold behavior, enabled flag, policy version.
- \`MES.FVN_ArchiveRun\`: batch status, cutoff, operator, start/end, row counts, checksums, reconciliation and error.
- \`MES.FVN_ArchiveRunObject\`: per-table/per-partition execution evidence.
- \`MES.FVN_DataHold\`: legal/quality/customer hold with scope, reason, owner and expiry/review date.
- \`MES.FVN_DataLifecycleAudit\`: immutable archive/restore/cleanup audit.

Do not create these tables until the audit determines whether equivalent policy/audit tables already exist.

Rules:
- 20-year retention is a minimum for governed business evidence, not an instruction to delete at year 20. Actual deletion requires an approved retention schedule, no legal/quality/customer hold, completed archive verification and a separately authorized purge.
- Keep LOT identity and genealogy resolvable for the full retention period.
- Never archive or purge a LOT's only identity/master row while dependent evidence exists.
- Keep current balance operational; do not recalculate it from a partial historical subset.
- Temporary staging, transient import payloads and technical logs may have shorter class-specific retention only after proving they are reproducible and not the sole source of business evidence.
- Archive batches must be resumable and idempotent, run in bounded chunks, use low-impact scheduling, and record exact source range and row counts.
- Validate row counts, aggregate quantities, key coverage and cryptographic hashes where appropriate before considering source cleanup.
- Preserve referential integrity across the hot/archive boundary. Do not disable constraints as a shortcut.

## 7. Unified history query contract

The UI should expose one history experience by Site, Part, LOT, QR/HandlingUnit, customer/order, document and date range. Users should not select a storage zone manually.

Implement read models/procedures that:
- accept a bounded date range or a strong business key (LOT, QR, document);
- query hot and historical partitions/tables as needed;
- return a common schema and stable identifiers;
- avoid \`SELECT *\` and unbounded 20-year scans;
- support asynchronous export for large result sets;
- return a clear indicator when a result includes historical storage.

Do not create a blanket view over every historical table without measuring the query plan. For partitioned single-table history, the existing object can remain the unified source. For archive-table designs, add explicit union read models and migrate every relevant repository/procedure deliberately.

## 8. Performance controls required alongside partitioning

- Index each history table around real filters: Site + business date + stable ID; LOT/Part lookup paths need separate indexes.
- Ensure date predicates are SARGable; avoid wrapping the partition key in \`CONVERT\`, \`CAST\`, \`YEAR()\` or \`DATEDIFF()\` in WHERE clauses.
- Keep statistics current and monitor plan regressions.
- Measure Query Store availability/configuration for the installed SQL Server edition/version; enable only after DBA review.
- Review tempdb, transaction log growth, autogrowth, backup duration and index maintenance windows.
- Use bounded archive/maintenance batches; do not hold one transaction over years of data.
- Partitioning is not a substitute for appropriate indexes or query predicates and does not guarantee speedup for queries that scan all years.

## 9. Safe implementation phases

| Phase | Deliverable | Destructive? | Gate |
|---|---|---:|---|
| 0 | Read-only schema/engine/size/FK/index audit | No | Capture all result sets |
| 1 | Query workload + growth baseline; identify top slow/large tables | No | Baseline measurements |
| 2 | Fiscal calendar/period + close preview and exception reports | No initially | Reconciliation design approved |
| 3 | Filegroup provisioning and partition proof-of-concept on restored copy | No production data move | Restore + load + query plan tests |
| 4 | Partition selected append-only tables in a tested maintenance window | Schema operation | Key/FK/index validation |
| 5 | Archive/retention policy, holds, resumable archive runner | No purge | Row/aggregate/hash parity |
| 6 | Unified historical read APIs and UI | No | All application readers audited |
| 7 | Controlled cleanup of eligible technical data | Yes, limited | Backup/restore and approval |
| 8 | Business-data purge after 20 years only if policy permits | Yes | Legal/quality approval and full evidence |

## 10. Immediate audit required

Run \`SQL/FVN_PCTP/05_MES/Diagnostics/DataLifecycle_SchemaAudit.sql\` on a restored copy or approved read-only production session and preserve every result set.

The audit reports:
- actual SQL Server build/edition and database settings;
- database files/filegroups and sizes;
- approximate table row counts and allocated sizes;
- every date/time column and nullability;
- all foreign keys and their column mappings;
- all index key/include columns and placement;
- current partitioning;
- presence and size of known high-interest MES history tables;
- migration ledger status.

It does not scan business rows, alter schema, update data, or perform cleanup.

## 11. Current source-level findings (not runtime measurements)

From the schema migrations reviewed at the baseline commit:
- \`MES.FVN_InventoryTransaction\` is the canonical immutable stock ledger and includes \`TransactionAtUtc\`, \`InventoryTransactionId\`, \`IdempotencyKey\`, and a reversal self-reference in the original schema.
- \`MES.FVN_InventoryBalance\` is the current balance projection and must remain current.
- \`MES.FVN_MaterialLot\` is a referenced LOT identity table.
- Production genealogy/event, delivery session/scan/allocation, stock history and inspection evidence are additional long-lived history candidates.
- Existing migration 005 adds FIFO, LOT timeline, reference and genealogy indexes, but no general 20-year data lifecycle policy is present in the reviewed files.
- The migration package README still advertises SQL Server 2016 RTM as the minimum baseline. The optional partition feature therefore requires an explicit post-upgrade verification gate; it must not silently change the supported baseline for all existing deployments.

No row counts, growth rates, live query plans, FK audit results or partition suitability can be asserted from source code alone.


## 12. Live schema audit findings — 2026-12-12

**Evidence:** read-only execution of `DataLifecycle_SchemaAudit.sql` against `FVN_PCTP`; results supplied for review. These are a point-in-time snapshot, not a growth baseline.

### 12.1 Engine and storage facts

- Engine: SQL Server `13.0.1742.0`, ProductLevel `RTM`, Standard Edition (64-bit), compatibility 130.
- Recovery model `FULL`; page verification `CHECKSUM`; READ_COMMITTED_SNAPSHOT is OFF; auto-create and auto-update statistics are ON; async auto-update is OFF.
- Only one ROWS file was reported, in `PRIMARY` (about 520 MB), plus one log file (about 264 MB). No `FG_MES_HOT`, `FG_MES_ARCHIVE`, partition scheme or partition function was reported.
- The index-placement/partition inventory reports the user table indexes on `PRIMARY`; the table/index inventory shows one current partition per clustered heap/index. No table is currently partitioned.

**Decision:** do not author production partition DDL against this SQL Server 2016 RTM Standard instance. First complete the side-by-side SQL Server 2022 Standard upgrade evaluation already described in section 2. Keep compatibility 130 during initial validation. Filegroup provisioning remains a DBA deployment task after storage capacity, disk layout, backup/restore and monitoring have been approved.

### 12.2 Observed data volumes

The largest object is `IFS.FVN_SyncStageRow` at approximately 78,328 rows / 301.89 MB reserved. It is followed by IFS reference snapshots such as `FVN_InventoryPart` (3,779 rows / 30.71 MB), `FVN_BomComponent` (6,216 / 29.83 MB), `FVN_PartCatalog` (4,914 / 19.63 MB) and `FVN_SalesPart` (2,065 / 13.02 MB).

Core MES counts are currently small: `FVN_InventoryTransaction` 49 rows, `FVN_InventoryBalance` 14, `FVN_MaterialLot` 635, `FVN_MaterialExecutionEvent` 0, `FVN_DeliverySession` 49, `FVN_DeliverySessionLine` 448, `FVN_DeliveryScan` 0, `FVN_DeliveryAllocation` 0 and `FVN_FinishedLotGenealogy` 0. These values are not evidence that the system will remain small; they show that there is not yet a production-scale volume baseline from which to select monthly or quarterly partitions.

### 12.3 Confirmed date columns and semantic candidates

- `MES.FVN_InventoryTransaction.TransactionAtUtc` is `datetime2(7)`, NOT NULL; `CreatedAtUtc` is also NOT NULL. Use `TransactionAtUtc` as the business-time candidate, not the row creation timestamp.
- `MES.FVN_MaterialExecutionEvent.EventAtUtc` is `datetime2(7)`, NOT NULL; `CreatedAtUtc` is also NOT NULL. It is a valid event-time candidate but the table currently has no rows.
- `MES.FVN_DeliveryScan.ScannedAtUtc` is the scan-time candidate. `MES.FVN_DeliveryAllocation` has `CreatedAtUtc` and `PostedAtUtc`; its business lifecycle and nullability must be validated before choosing a partition key.
- `MES.FVN_DeliverySession` has `SessionDate`, `CreatedAtUtc` and `ClosedAtUtc`; `DeliverySessionLine` has `DueAt` and `CreatedAtUtc`. Session/line tables are workflow roots, not first-wave archive candidates.
- `dbo.FVN_StockHistory.Date` and `dbo.FVN_InspectionLog.CheckedAt` exist, but both tables currently report zero rows. Confirm their continued business ownership and whether any application writes still target them before lifecycle design.
- `IFS.FVN_SyncStageRow.StagedAtUtc` and `IFS.FVN_SyncBatch.StartedAtUtc/CompletedAtUtc` support a separate staging lifecycle.

The catalog audit establishes column types/nullability but not data quality, date distribution, backfill completeness or application query usage. A separate read-only profiling step is required before any key is accepted for partitioning.

### 12.4 FK and index constraints confirmed by catalog

- `MES.FVN_InventoryTransaction` has clustered PK `InventoryTransactionId`, unique `IdempotencyKey`, LOT timeline index beginning `SiteCode, PartNo, MaterialLotId, TransactionAtUtc, InventoryTransactionId`, and a reference lookup index. It also has a self-FK for `ReversalOfTransactionId`.
- Inbound references include material execution events, material receipt lines, production operation executions (input and output), operation transfers, stocktake events/lines, component voucher postings, delivery allocations and handling-unit material events.
- `MES.FVN_MaterialExecutionEvent` has a unique transaction key and inbound references from component NG return details, finished-lot genealogy and handling-unit material events.
- `MES.FVN_DeliveryScan` is referenced by delivery allocations and handling-unit delivery claims; it itself references session, session line and MaterialLot. Delivery allocation references the scan, session/line, MaterialLot and inventory transaction.
- `MES.FVN_MaterialLot` is referenced by inventory balance/transactions, delivery scans/allocations, handling units, genealogy, production LOT registration and other evidence. It must remain a stable identity/master table.

**Decision:** no partitioning of `FVN_InventoryTransaction`, `FVN_MaterialExecutionEvent`, `FVN_DeliveryScan` or `FVN_DeliveryAllocation` until a dependency-aware design proves all PK/unique/FK contracts and application lookup paths remain valid. Do not disable or drop FKs to enable partitioning.

### 12.5 Existing objects and migration ledger

- The audit reports `MES.FVN_LegacyObjectArchive` and `MES.FVN_LegacyRetireAck` already exist. Reuse/assess these for legacy retirement evidence; do not create parallel legacy archive/acknowledgement tables.
- No exact `FVN_DataRetentionPolicy`, `FVN_ArchiveRun`, `FVN_DataHold` or fiscal-period table was present in the supplied object inventory. This is not proof that no differently named equivalent exists; search migrations and application code before creating lifecycle controls.
- The ledger is `MES.FVN_SchemaMigration`; it reports through migration `276` in the supplied snapshot. The audit itself completed read-only. The migration ledger's existence does not imply that a lifecycle migration has been applied.

### 12.6 Revised implementation order

1. **No DDL yet:** preserve this audit as the baseline snapshot.
2. Add a read-only data profile for candidate timestamps: NULL counts, min/max, yearly/monthly distribution, future/outlier dates, duplicate/idempotency checks and row counts by Site. Include IFS stage rows by batch state and age.
3. Measure workload and growth over a representative operating period; identify whether stage data can be regenerated and set a class-specific retention period approved by IFS/MES owners.
4. Evaluate SQL Server 2022 Standard side-by-side and test restore, application, provider, jobs, IFS integration and compatibility 130.
5. Provision HOT/ARCHIVE filegroups only after storage and backup design approval. Start with filegroup placement for new eligible objects; do not rebuild the ledger just to claim partitioning.
6. Prototype partitioning on a restored copy. Inventory every FK and unique index, test transaction posting/reversal, FIFO, LOT trace, delivery scan/allocation and historical query paths. If safe partition alignment requires changing stable identifiers or removing business FKs, reject that partition design.
7. Introduce fiscal close and retention/hold controls only after confirming there are no equivalent objects or workflows.
8. Implement archive and purge as separate, auditable, resumable operations. No business-row purge is part of the first lifecycle migration.

**Current gate:** schema audit reviewed; growth/workload profiling and engine-upgrade evaluation remain open. No production migration is authorized by this document.


## 13. Data profiling diagnostic

The next read-only step is:

\`SQL/FVN_PCTP/05_MES/Diagnostics/DataLifecycle_DataProfile.sql\`

Run it after the schema audit, in \`FVN_PCTP\`, and capture every result set. It is a diagnostic, not a migration. It does not create permanent objects, modify data, delete staging rows, or change retention settings.

It profiles only the explicit candidate list:
- date-column NULL counts, minimum/maximum values, future timestamps, pre-2000 values and yearly distribution;
- inventory transaction volume by Site/MovementType and Site/Part, quantity totals and basic key/time anomalies;
- LOT counts by Site/Type/Status and manufactured/expiry date consistency;
- IFS sync batch state/mode, start/completion ages and selected entities;
- stage rows by batch state, entity and age, including invalid JSON/hash signals and duplicate generic source keys;
- IFS sync errors by entity/error code and batch state;
- current inventory balance counts/quantities as a high-level signal only.

The balance-vs-ledger section is explicitly **not** a full stock reconciliation. It does not infer movement signs, opening balances or location transfer semantics. A formal reconciliation must use the canonical posting rules and opening-balance evidence.

The profile performs aggregate scans of the listed candidate tables. Although the latest audit snapshot is small, run it in a low-traffic window if table volumes have since increased. It sets a five-second lock timeout and low deadlock priority; if it cannot acquire required locks, resolve the operational contention and rerun rather than weakening application locking.

### Interpretation rules

- A batch in \`RUNNING\` or \`STAGED\` is not eligible for staging cleanup.
- \`APPLIED\` does not alone prove that the stage payload can be deleted: confirm the target snapshot is complete, the batch is accepted, errors are resolved, and replay/reconciliation requirements are met.
- \`FAILED\` rows and sync errors must remain available until an IFS/MES owner has reviewed and acknowledged the failure.
- Retention for raw payload rows and sync error/audit evidence must be defined separately.
- Duplicate-key output is an investigation list, not an instruction to delete duplicates.
- Future/pre-2000 dates are exception candidates; do not normalize or update them automatically.
- Inventory balance totals are a current-state snapshot, not a substitute for ledger reconciliation.

No staging retention period is approved by this profile. The owner must define the support/audit period after reviewing actual batch age, replay needs, error investigations and IFS source reproducibility.
