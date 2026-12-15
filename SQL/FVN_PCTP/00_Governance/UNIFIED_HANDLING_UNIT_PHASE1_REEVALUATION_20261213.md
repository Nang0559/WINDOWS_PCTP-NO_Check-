# Unified Handling Unit - Phase 1 re-evaluation against the agreed roadmap (2026-12-13)

**Status:** static review of branch `fix/customer-label-scan-routing` at commit `4c1ca2b3`. Nothing was executed on SQL Server. Authorizes no migration run.
**Compared:** the roadmap "Giai doan 1 - Kien truc va du lieu chung" with `UNIFIED_HANDLING_UNIT_LIFECYCLE_PHASE1_DESIGN.md`, `HANDLING_UNIT_PHASE1_EXECUTION_PLAN.md` and migrations 293-303.

## 1. Verdict

Phase 1 delivers the lifecycle, the audit trail, the label journal and the legacy-data protection that the roadmap asked for. It does **not** deliver the one item the rest of the roadmap depends on - several LOTs in one HU - and its own documents have drifted from the branch. It is not ready to be called complete.

| Roadmap Phase 1 item | State on the branch | Assessment |
|---|---|---|
| Reconcile the existing HU schema | Done in the design doc (sections 2.1-2.4) | Matches the audit |
| Relationship for several LOTs in one HU | **Deliberately deferred.** `UQ_FVN_HandlingUnitContent_OneLot` kept; migration 297 trigger rejects any HU with more than one content row | **Contradicts the roadmap.** See section 2 |
| Lifecycle and events | `FVN_HandlingUnitLifecycle` + events, transition matrix, `RETIRED` for split/merge sources, `HOLD`, `VOID`, `SHIPPED` (293, 297, 299, 300) | Matches the roadmap states; `SEALED` stays physical only, as agreed |
| Preserve old tem data | Legacy HUs seeded `LEGACY_UNCLASSIFIED`; evidence view + approver-gated reclassification (298, 300); `FVN1`/`FVNF` QR kept as aliases | Matches. Receipt history with several lines is deliberately not auto-mapped |
| SQL Server 2016 compatible migrations | No `CREATE OR ALTER`; prechecks / postchecks exist for 293-303 | Matches. Never executed on SQL Server |
| "No UI change" in Phase 1 | C# changed: shared label service, reprint-history screen, receiving form prints a label after receipt | Scope went beyond the roadmap; more to accept |

## 2. The central gap: multi-LOT HU

The roadmap asks for "a combined carton may hold LOT1=50 and LOT2=30: one carton, one QR, one HU, two content lines", and Phase 3 for "merge LOT content into a new HU with several LOTs". The design document says the opposite: one HU = one PartNo + one MaterialLot, multi-LOT "is not an automatic Phase 3 deliverable" and needs "a new business decision". The execution plan repeats it. Nobody recorded that decision with the business owner.

This is not a style difference; it decides what delivery LOT-merging is:

- **Keep one LOT per HU** (current code): a "merge" is a combine document over single-LOT cartons plus a combined label (what 290/291 already do). Cartons stay separate objects; the combined label identifies the bundle. Pre-delivery merging, FIFO and re-splitting the last carton all work. No physical carton ever holds two LOTs.
- **Allow several LOTs per HU** (roadmap): a merge produces one new carton with one QR. Needs a content-table redesign and every reader/writer upgraded first.

Decision needed from the business owner, in writing, before Phase 3. Until then the design document should say "pending decision", not "approved operating model".

What is available now to take the decision on facts: `HandlingUnitContent_ReaderWriterInventory_READONLY.sql` lists from the live database every module that reads or writes `FVN_HandlingUnitContent`, directly or through views and procedures. By text search, 22 SQL files in the repository mention the table and no C# file names it, so application readers go through those procedures and views. That inventory is the stated precondition in design section 3.

## 3. Findings that need a patch or a decision

1. **Migrations 301 and 302 have the same stated purpose** ("forward repair for the partially-applied 299/300 closure") and neither mentions the other. 301 contains a legacy-tem backfill procedure; 302 says it performs no backfill and adds the one-LOT enforcement check. They are alternatives, not a sequence. Running both, or the wrong one, is a risk on a database whose ledger already shows 300 but whose objects are partial. Decide which one is canonical and add a guard to the other (a `THROW` when the other is in the ledger), and say so in both headers. This was not patched here because it is unknown which of them already ran on the target database.
2. **Documents are stale.** The design document still says "migration 301 is not present" and "repository contains 293-300"; the branch has 301, 302 and 303 (plus a 303 read-only precheck). Update section status and the ledger statement after the decision in item 1.
3. **Receipt split reuses a QR for a different quantity.** The execution plan says that on a partial receipt the source HU keeps the supplier-tem QR and the not-yet-received quantity, while the received quantity gets a new `FVN-HU:` HU. The agreed rule is that an original QR that took part in a split must not keep representing another quantity. This case may be an intended exception (the supplier tem is physically on the remaining carton), but it must be confirmed and written down as an exception.
4. **Whole-HU rule for WIP issue, consumption and NG return.** 297/300 require these to process the whole HU and to split first for a partial quantity. That matches the strict tem rule but changes daily work: every partial issue becomes a split with a new tem. Confirm with the warehouse and production before activation.
5. **Validation is open.** The design document records two red checks that are outside the label files: the FIFO engine scenario (oldest label 60 against a request of 10, the procedure correctly refuses to skip it) and the canonical-stock guard (91 new `FVN_SlotLot` references against 1 removed). Neither has a recorded green re-run. Any new work that writes `FVN_SlotLot` (for example the planned 20-PART to FG issue) will hit the same guard.
6. **Phase 1 acceptance checklist is still open** in the design document: ledger reconciliation, PRECHECK/APPLY/POSTCHECK on a disposable copy, named approval of `LEGACY_UNCLASSIFIED` classifications, end-to-end test with a real printer. `MES.usp_FVN_HandlingUnit_Phase1Activate` must not be called before these.

## 4. Order of work

1. Business decision on multi-LOT (section 2) and confirmation of items 3 and 4.
2. Run `DataLifecycle_LedgerReconcile.sql` and `HandlingUnitContent_ReaderWriterInventory_READONLY.sql`, then the 302 precheck and `300_PARTIAL_STATE_DIAGNOSTIC_READONLY.sql`; choose between 301 and 302 from their output.
3. Patch the chosen repair migration header and add the mutual guard; update the design document.
4. Re-run CI and record the result for the two red checks; only then rehearse PRECHECK/APPLY/POSTCHECK on the disposable copy.

## 5. Effect on pending work

- **Pre-delivery LOT merge (migration drafted as 293, now renumbered):** compatible with the one-LOT invariant because it is document-based over single-LOT cartons. It must be renumbered above 303 and re-read against 297-300, which changed split behaviour (source HU becomes `RETIRED`, outputs get new QR).
- **20-PART to FG issue:** independent of the multi-LOT decision; blocked only by the `FVN_SlotLot` guard in item 5.
