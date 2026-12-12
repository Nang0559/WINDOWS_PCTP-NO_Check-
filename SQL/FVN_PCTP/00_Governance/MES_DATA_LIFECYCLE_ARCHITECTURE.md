# MES Data Lifecycle — Architecture and Implementation Plan

**Status:** Architecture baseline drafted from the read-only profile dated 2026-12-12. No archive migration is authorized by this document.
**Database:** `FVN_PCTP`
**Engine baseline:** SQL Server 2016 RTM-GDR (13.0.1742.0), compatibility level 130.
**Deployment rule:** One database; no annual database split; no `CREATE OR ALTER`; no destructive archive step before dependency and reconciliation gates pass.

## 1. Objective

Keep operational MES data fast while preserving complete LOT, inventory, production, delivery, QR, QC and audit traceability. Users search through one logical history surface and do not need to know whether a record is HOT, WARM or COLD.

The tiers are lifecycle states inside the same `FVN_PCTP` database. They are not separate databases and do not create a second quantity authority.

## 2. Logical tiers

| Tier | Logical scope | Entry condition | Operational rule |
|---|---|---|---|
| HOT | Current inventory balances; LOTs with available/reserved quantity; open orders/plans; OPEN/PREPARING delivery sessions; in-progress production, receipt, issue and QC requests | Record is still required by an active business workflow, has stock/reservation, or is referenced by an active workflow | Read/write path for normal operations |
| WARM | Completed inventory movements; depleted LOT lifecycle history; completed production, delivery, QC and NG records | Terminal business state, no remaining quantity/reservation, no active child workflow, and all dependent rows can be moved as one consistent aggregate | Read-mostly; corrections are compensating/audited actions, not edits to immutable ledger rows |
| COLD | Older WARM history: inventory ledger, LOT genealogy, delivery documents, QR/label/QC evidence, reconciliation and closed reports | WARM retention elapsed; archive package reconciled; no unresolved audit/legal hold; archive integrity check passed | Read-only long-term history |
| UNIFIED HISTORY | Search/read surface over HOT + WARM + COLD | Always available | One filter/permission model; tier is hidden unless an authorized support role asks for it |

Age alone never makes a record archivable. A row is not eligible while it participates in an active order, plan, delivery session, reservation, nonzero balance, unresolved QC/NG/rework, open reconciliation or legal/audit hold.

## 3. Canonical inventory rules

1. `MES.FVN_InventoryBalance` remains the only current quantity authority. It stays HOT and is never copied into WARM/COLD as a second balance.
2. `MES.FVN_InventoryTransaction` remains the immutable movement ledger. A completed movement may move to a history tier only after its business aggregate and all references are accounted for. Never update/delete a posted movement to perform an archive.
3. `MES.FVN_MaterialLot` remains the stable LOT identity anchor because inventory transactions, genealogy and business documents may reference its key. A LOT with nonzero available/reserved quantity is HOT. A depleted LOT is logically WARM/COLD by lifecycle status, but its identity key must remain resolvable; do not delete or strand the identity row merely to move its history.
4. LOT genealogy, production events and material execution references must remain traversable across tiers. Any archive operation must move a complete dependency set or preserve a stable key/reference to the archived aggregate.
5. Reversals are compensating inventory transactions. They do not rewrite archived ledger history.

## 4. Delivery and workflow aggregate rules

- `FVN_DeliverySession` in OPEN or PREPARING is HOT. A missing `ClosedAtUtc` is not proof of completion and must block automatic archive.
- CONFIRMED, CLOSED or CANCELLED sessions are only candidates after their delivery lines, scans, allocations, rejection evidence, handling-unit claims and posted inventory transaction references are reconciled.
- Session header and children are one archive aggregate. Never move only the header or only the scans/lines.
- Production order/plan, execution, genealogy, QC and NG/rework follow the same rule: terminal status plus no active dependent workflow, then aggregate-level archive.
- Existing QR archive tables (for example `dbo.FVN_DeliveryQrArchive`) are evidence stores, not permission to delete other QR or delivery history without a complete source-to-archive reconciliation.

## 5. IFS synchronization staging is a separate technical lifecycle

IFS staging is not MES business history and must not be swept into the same WARM/COLD rules.

- Keep `IFS.FVN_SyncBatch` as the durable batch audit/control record.
- Keep failed batch evidence and `IFS.FVN_SyncError` until the failure is resolved and the required audit period has elapsed.
- Staged payload rows belonging to active/RUNNING/STAGED batches are never eligible for cleanup.
- Successfully APPLIED stage payloads may be candidates for a separately configured retention/cleanup policy only after verifying apply completion, source hash, entity counts and audit requirements.
- Do not delete the 82,334 profiled stage rows or any failed-batch rows as part of the MES history archive implementation.

## 6. Unified History contract

Expose stable, site-scoped read contracts rather than teaching each UI about physical tier tables.

Initial logical contracts to implement after schema/dependency review:

- Inventory movement history by Site + Part + LOT + date range + source document.
- LOT timeline/genealogy by MaterialLotId and stable LotNo.
- Delivery history by DeliverySessionId, customer, customer part, QR/handling unit and shipment reference.
- Production/QC/NG history by production order, execution, LOT and disposition.
- Reconciliation/report history by report or close-period identity.

Each result should retain original business IDs, source document IDs, event time, actor, quantity/UOM where applicable, site scope and audit metadata. Use `UNION ALL` over HOT/WARM/COLD only where the source schemas and column contracts are identical and the query is selective/indexed. Avoid one giant unfiltered view over every payload column. The UI should use paged query procedures with required site scope and bounded date/search filters.

Permissions must be enforced in the query layer for every tier. A user must not gain access to another site simply because a row has moved to an archive schema.

## 7. Physical layout decision

The initial implementation stays in the same database:

- `MES`: HOT operational tables and stable identity/master anchors.
- `MES_WARM`: completed history tables after archive contracts are approved.
- `MES_COLD`: long-retention history tables after the WARM-to-COLD transition is approved.
- `MES` read procedures/views: stable UNIFIED HISTORY interface.

Schemas are logical boundaries first. Separate filegroups, partitioning and compression are deferred until measured size/IO justifies them. SQL Server 2016 foreign-key and partition-switch restrictions make premature partitioning a risk, especially for LOT and delivery aggregates.

Do not create archive tables by `SELECT INTO` at runtime. Define explicit DDL, keys, indexes, constraints and source mappings in versioned migrations. Preserve SQL Server 2016 RTM syntax.

## 8. Retention policy — configurable proposal, not yet approved

No retention duration was supplied by the business owner. Therefore no duration is hard-coded and no cleanup job is enabled by this document.

The policy registry must eventually carry, per entity:
- minimum HOT age (where applicable);
- minimum WARM retention before COLD;
- terminal-state predicate;
- zero-balance / zero-reservation requirement;
- dependency/child completeness predicate;
- audit/legal hold predicate;
- archive verification method;
- approval owner and policy version.

Suggested starting values for business review only: retain completed operational history in WARM for 24 months before COLD; keep batch audit metadata longer than raw successful staging payloads; retain failed/unresolved sync evidence until disposition. These are proposals, not executable policy.

## 9. Archive transaction safety contract

Every HOT-to-WARM or WARM-to-COLD operation must:

1. select a bounded, deterministic batch under appropriate locks;
2. validate terminal status, zero remaining balance/reservation and absence of active dependencies;
3. copy the complete aggregate while preserving original IDs and timestamps;
4. verify source/destination row counts, key uniqueness, quantity totals, payload hashes and child/reference counts;
5. write an immutable archive-run audit record with policy version, actor, timestamps and reconciliation result;
6. expose the destination through UNIFIED HISTORY and verify it is queryable;
7. only then retire the source copy in the same controlled transaction, or use a staged two-phase protocol with an explicit duplicate/visibility guard if the transaction is too large;
8. support dry-run, bounded execution, restartability and an explicit rollback/recovery plan.

No archive procedure may silently skip invalid rows, ignore FK errors, or mark a run successful when reconciliation is incomplete.

## 10. Read-only profile snapshot — 2026-12-12

Observed from the user-provided `DataLifecycle_DataProfile.sql` output:

| Object | Profile |
|---|---:|
| `MES.FVN_InventoryTransaction` | 49 rows |
| `MES.FVN_MaterialLot` | 635 rows: 13 AVAILABLE, 622 BLOCKED |
| `MES.FVN_InventoryBalance` | 14 rows; VN2W; 8 parts; 13 LOTs; on-hand 58,110; reserved 0 |
| `MES.FVN_DeliverySession` | 49 rows; 41 have ClosedAtUtc; 8 have NULL ClosedAtUtc |
| `MES.FVN_DeliverySessionLine` | 448 rows |
| `IFS.FVN_SyncBatch` | 25 batches |
| `IFS.FVN_SyncStageRow` | 82,334 rows |
| IFS sync errors | 9 rows, including a 2026-12-12 failed apply attempt; later batch 26 is APPLIED |

Additional profile observations: the 49 inventory transactions have no missing site/part/LOT/business-time/created-time values, no future/pre-2000 business timestamps, no nonpositive quantity rows and no empty idempotency keys. The balance profile showed no over-reserved or negative rows.

Interpretation:
- Current MES history volume is too small to justify partitioning or physical archive movement now.
- The 8 delivery sessions without `ClosedAtUtc` must remain HOT pending business-state review.
- LOT status BLOCKED is not equivalent to depleted or archive-ready; block reason and workflow ownership must be checked.
- IFS stage volume is the main measured data-volume candidate, but it has a distinct technical retention policy and is not part of the first MES archive cutover.
- The profile is read-only and is not proof that the full FK/dependency graph is safe for archive.

## 11. Implementation gates and order

**Gate A — Schema/dependency evidence (required before archive DDL):**
- Capture all result sets from `DataLifecycle_SchemaAudit.sql` on the target database.
- Confirm exact PK/FK/index definitions, all inbound references, actual archive tables, views/procedures and application callers.
- Confirm migration ledger state on the target database.
- Classify each candidate table KEEP HOT / WARM / COLD / IDENTITY ANCHOR / TECHNICAL STAGING.

**Gate B — Policy approval:**
- Approve retention durations and terminal-state predicates per business entity.
- Confirm handling for BLOCKED LOTs, incomplete delivery sessions, failed IFS batches and audit/legal holds.

**Gate C — Non-destructive archive foundation:**
- Add lifecycle policy/run metadata and archive reconciliation diagnostics.
- Add explicit WARM/COLD structures only for entity aggregates whose dependencies are proven.
- No row movement or deletion in this gate.

**Gate D — Unified History:**
- Add site-scoped paged query procedures and stable repository contracts.
- Test cross-tier results, permissions, paging, LOT genealogy and QR/document traceability.

**Gate E — Controlled migration:**
- Dry-run eligibility report; small bounded archive batches; copy/reconcile/read-back; only then source retirement.
- Test restart, rollback/recovery, concurrent posting and duplicate visibility on a disposable SQL Server 2016 database.
- Enable scheduled retention only after acceptance.

## 12. Current decision

As of the 2026-12-12 profile, remain in **HOT-only operational storage** for MES business rows. Do not create annual databases, do not partition the small MES tables, do not move the 8 incomplete delivery sessions, do not archive BLOCKED LOTs based only on status, and do not purge IFS stage/error evidence.

The next safe implementation input is the complete output of `DataLifecycle_SchemaAudit.sql`. Until that dependency map is reviewed, archive DDL and data movement are intentionally blocked.
