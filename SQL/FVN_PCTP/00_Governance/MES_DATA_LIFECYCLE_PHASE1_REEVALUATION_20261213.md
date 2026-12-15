# MES Data Lifecycle - Phase 1 re-evaluation (2026-12-13)

**Status:** review of Phase 1 ("audit structure, FK, index, size") against branch `fix/customer-label-scan-routing` at commit `4c1ca2b3`.
Authorizes no archive DDL, no data movement, no cleanup. Added only read-only diagnostics.

## 1. Verdict

Phase 1 is **not closed**. The table-level audit is done and was reviewed (`MES_DATA_LIFECYCLE_SCHEMA_AUDIT_20261212.md`). What is still open is the part that decides whether an archive can be built safely, plus three facts the 2026-12-12 documents no longer match.

| Gate A item | State | Evidence |
|---|---|---|
| DB / file / size / index / filegroup / FK-graph audit | Done, reviewed | `DataLifecycle_SchemaAudit.sql` output, schema-audit addendum |
| Orphan counts for the 5 untrusted FKs | **Script exists, no output returned** | `DataLifecycle_GateA_Checks.sql` section 2 |
| Backups (FULL recovery, 264 MB log), last CHECKDB, maintenance jobs | **Script exists, no output returned** | `DataLifecycle_GateA_Checks.sql` sections 4-8 |
| Ledger gaps 071, 072, 169, 246 (+130, 131 with no script) | **Script exists, no output returned**; 169 is the one that matters | `DataLifecycle_GateA_Checks.sql` section 3 |
| Ledger versus the current branch | **Was missing** - added `DataLifecycle_LedgerReconcile.sql` | section 3 below |
| Callers outside the FK graph: views, procedures, functions, triggers, synonyms, dynamic SQL, cross-database names | **Was missing** - added `DataLifecycle_DependencyAudit.sql` | the audit addendum listed this as required item 3 and 4 |
| Entity-by-entity archive matrix | Not started; needs the dependency output first | required item 5 |

## 2. Three things that changed since the 2026-12-12 documents

1. **The branch is far ahead of the audited database.** The audit saw a ledger whose highest numeric version was 280. The branch now has migrations up to 303 (296 migration files, excluding diagnostics). Most of 281-303 were written after the audit. Whether any of them are deployed is unknown until `DataLifecycle_LedgerReconcile.sql` is run.
2. **Application code already depends on migrations the audited database did not have.** `DataLifecycleRepository` calls `MES.usp_FVN_DataGrowth_Capture` (281), `usp_FVN_DataHold_Place/Release` and `usp_FVN_DataRetentionPolicy_SetZones` (284), `usp_FVN_History_Search` (285) and `usp_FVN_History_LotTrace` (286). A build of this branch run against a database at ledger 280 fails at runtime on those screens.
3. **The phase table is out of date.** Phases 4 and 6 are shown as "not done", but the branch already contains: 281 growth snapshot, 282/283 IFS stage retention (disabled by default, dry-run by default, needs an approver), 284 retention policy + data hold + audit trail, 285-288 unified history search, and the `FormDataLifecycleAdmin` / `FormUnifiedHistory` screens. All are non-destructive. Phase 3 (retention policy approval) is still not done, so nothing here may purge business data.

Also found while building the reconcile list: two version numbers are used by two different files each - **142** (`142_MES_TypedDeliveryCustomerProfile.sql`, `142_ProfileMapping_Worksheet.sql`) and **218** (`218_MES_FgFlowAllOrderSources.sql`, `218_MES_GiaoDbCustomerOwnership.sql`). A ledger row cannot tell which of the two ran. 142 looks like a worksheet, not a migration; 218 needs a decision (rename one, or record both with distinct versions).

## 3. What to run, in this order (all read-only)

1. `DataLifecycle_LedgerReconcile.sql` - which branch migrations the ledger does not show, split into "after the ledger maximum" (not deployed) and "below it" (a gap).
2. `DataLifecycle_GateA_Checks.sql` - orphan counts, 169 postconditions, backup age, CHECKDB, jobs.
3. `DataLifecycle_DependencyAudit.sql` - what else reads or writes the candidate tables, triggers, cascades, unindexed FKs, identity headroom, LOB columns, CDC / temporal / replication, schema-bound views.

Keep every result set. Do not apply any migration "to catch up" from these results; each of 281-303 has its own prerequisites and some refuse to run twice.

## 4. What the dependency audit will decide

- **Triggers** on the ledger, LOT and delivery tables fire on any archive INSERT or DELETE (for example the delivery-allocation trigger that issues FG combine documents); each one must be classified before a copy-based move.
- **Cascade deletes** (`InboundFkWithDeleteAction`) change what a delete of an archived parent removes.
- **Unindexed foreign keys** on tables with at least 1,000 rows make parent-row deletes scan the child table.
- **Name mentions without a dependency row** are the dynamic-SQL candidates; the reconciled WARM design cannot rename or move a table until each one is cleared.
- **Identity headroom** and **LOB columns** size the 20-year problem; the only large table today is IFS staging.

## 5. What this review does not change

One database; HOT / WARM / COLD as a logical classification for the ledger, LOT identity and anything with inbound foreign keys; no partitioning on SQL Server 2016 RTM; `MES.FVN_InventoryBalance` remains the only quantity authority; no IFS stage purge until an owner approves the policy. The two open engineering risks named in the direction review stay open: the unsupported engine / OS, and backups and restore tests (FULL recovery with no evidence of log backups).
