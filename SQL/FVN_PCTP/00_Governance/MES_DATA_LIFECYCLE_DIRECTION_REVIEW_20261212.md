# MES Data Lifecycle - Direction Review (2026-12-12)

**Status:** review of `MES_DATA_LIFECYCLE_ARCHITECTURE.md`, `MES_DATA_LIFECYCLE_SCHEMA_AUDIT_20261212.md` and `DATA_LIFECYCLE_20_YEAR_DESIGN.md` at commit `185e1b92`. It authorizes no archive DDL and no data movement.

## 1. Verdict

The direction is right on the decisions that matter, and wrong or incomplete in three places.

**Right (keep):** one database `FVN_PCTP`; no annual databases; profile and audit before touching data; `MES.FVN_InventoryBalance` stays the only quantity authority, `MES.FVN_InventoryTransaction` stays an immutable ledger, `MES.FVN_MaterialLot` stays the identity anchor; IFS staging has its own technical lifecycle; age alone never makes a row archivable; nothing is purged without a reconciled archive and an approved policy.

**Wrong or incomplete:**

1. **Two designs contradict each other.** The architecture document moves history into `MES_WARM` / `MES_COLD` schemas. The 20-year design keeps the tables in place and uses filegroups and partitioning. The audit proves the first cannot be applied to the core ledger: `FVN_MaterialLot` has 47 inbound foreign keys, `FVN_InventoryTransaction` 28, the graph has 452 foreign keys across `dbo`, `MES`, `IFS` and `SEC`, and 12 references still point at legacy tables. A foreign key cannot point at a row that was moved to another table. Decision: **HOT / WARM / COLD is a logical classification (status + predicate), not a physical copy, for the ledger, LOT identity and anything with inbound foreign keys.** Physical separation is only considered for aggregates without inbound foreign keys, after a dependency check, and after the engine upgrade.
2. **The engine is the largest 20-year risk and is not in the tier plan.** SQL Server 2016 left extended support on 2026-07-14 (the 20-year design says 15 July; Microsoft's lifecycle page says 14 July). The instance is `13.0.1742.0` RTM: Standard-edition partitioning, compression and similar features arrived with SP1, so none of them is available here. Windows Server 2016 leaves extended support in January 2027. A 20-year plan on this stack without a supported engine and OS is not a plan. Plan the SQL Server 2022 Standard side-by-side evaluation (supported to January 2033), keep compatibility level 130 at first, and treat everything that needs the new engine (partitioning, compression, Query Store tuning) as blocked until then.
3. **Volume does not justify tiering yet, and the one table that does grow is not business history.** Measured on 2026-12-12: the database is 520 MB; `MES.FVN_InventoryTransaction` has 49 rows. `IFS.FVN_SyncStageRow` holds 301.89 MB written between 2026-11-18 and 2026-12-12 (about 24 days), i.e. roughly 12 MB per day. If that rate stays constant it is about 4.5 GB per year and about 90 GB over 20 years, almost all of it full-snapshot JSON that IFS can regenerate. That is a straight-line extrapolation, not a forecast, but it shows where 20-year size will come from. The ledger cannot be extrapolated from 49 rows: as an order-of-magnitude assumption of 1 KB per row including indexes, 20 million ledger rows would be about 20 GB, which a single well-indexed table on Standard handles.

## 2. What matters more than tiering

These are cheaper than any archive design and they protect the next 20 years of operation:

- **Backups and restore.** The database is in FULL recovery with a 264 MB log. If no log backups run, the log grows until the disk is full and there is no point-in-time recovery. Restore tests are part of the plan, not an extra. `DataLifecycle_GateA_Checks.sql` section 6 reports it.
- **Integrity.** Last known good `CHECKDB` (section 7) and an Agent job list (section 8).
- **READ_COMMITTED_SNAPSHOT is OFF** (readers block on writers). Evaluate on a restored copy before enabling.
- **Five untrusted foreign keys** and **ledger gaps** (071, 072, 169, 246; 130 and 131 have no script). Section 2 counts orphan rows; section 3 checks postconditions. 169 matters: it is the LOT-layout hardening, and a missing ledger row must not be read as "applied".
- **Growth baseline.** Without measurements taken over months, every later partition or archive decision is a guess. Migration 281 adds the capture procedure.

## 3. Work order after this review

| Part | Deliverable | Destructive |
|---|---|---|
| 1 | This review and `DataLifecycle_GateA_Checks.sql` (read-only) | No |
| 2 | Migration 281: monthly data growth snapshot, trend and 20-year linear projection | No |
| 3 | Migration 282: IFS stage retention policy, disabled by default, dry-run by default, audited | Only after an owner approves the policy and runs it with `@DryRun = 0` |
| 4 | Engine and OS upgrade evaluation (side-by-side restore, application test) | No |
| 5 | After the upgrade and a growth baseline: partition only append-only tables that have no inbound foreign keys; compression; archive of aggregates only if measurements justify it | Schema change |
| 6 | Unified history read procedures, only if a physical archive ever exists | No |

Not authorized by this review: moving ledger or LOT rows to another schema, partitioning the ledger, deleting IFS sync errors or batch rows, archiving `BLOCKED` LOTs by status.
