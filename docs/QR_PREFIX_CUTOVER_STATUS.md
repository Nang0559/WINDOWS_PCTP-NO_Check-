# QR Prefix Registry - implementation and cutover status

Branch: `feature/unified-carton-lifecycle`

## Scope and authority

This file is an implementation/cutover status report only. The approved target contract for new labels is `docs/architecture/UNIFIED_LABEL_STANDARD.md` (QR Hybrid/FVN3). The current code/database may still emit legacy/canonical pre-Hybrid formats described below; this is a deployment fact, not a competing architecture decision. FVN3 is not considered production-enabled until its parser, writer, printer, API and acceptance gates are implemented and verified.

## Current implementation status (legacy formats)

The currently deployed/implemented MES carton/tag shapes remain:

- Component: `FVN|LOT|STT`
- Finished good: `FVNFG|LOT|STT`
- Semi-finished: `FVNWIP|LOT|STT`

Legacy aliases remain readable while physical labels are still in circulation. No new prefix is enabled by this work.

## Six work items

| # | Work item | Status | Evidence / remaining gate |
|---|---|---|---|
| 1 | Remove QR prefix ownership from C# consumers | In progress / main consumers migrated | Component receiving, warehouse voucher rules, delivery scan router, pallet labels, production execution, component split/combine and named UI prompts now delegate to `QrKindRegistry`. `QrPrefixRegistryGuardTests` guards the reviewed consumer set. A full-repository scan/build is still required before declaring complete. |
| 2 | Generate UI hints from registry | Implemented for reviewed screens | Component issue validator, receiving scan, component split, component demand issue and manual combine now use registry-generated format hints. |
| 3 | Resolve FVNG / GH / FVN2 grammar boundaries | Implemented in C# registry; SQL alias added | `FVNG|` is a separate legacy `ComponentMergedLabel` kind (migration 354), never a LOT/STT tem. `GH-` remains a merged LOT value. `FVN2|` remains reserved for pallet and process-label grammars; both shapes have separate parser methods. |
| 4 | Route every SQL QR writer through one allocator | In progress; cutover blocker | Live audit returned 11 modules: 3 lifecycle triggers, 2 delivery scan procedures, manual FG combine, FG split, component split, HU create, component receipt helper and operation CreateOutput. The three triggers and delivery/manual-combine paths appear to be readers/guards, not proven QR issuers. `ComponentLot_SyncTemHandlingUnit` and `HandlingUnitOperation_CreateOutput` call the allocator. `HandlingUnit_Create` had been extended by 353 to emit canonical QR directly through `usp_FVN_Tem_NextTemNo`/`ufn_FVN_BuildTemQr` when a LOT and enabled prefix were supplied. `FgHU_SplitMulti` and `ComponentTem_Split` were confirmed gaps from the live definitions supplied for review. Forward migration 369 now routes both split writers through `usp_FVN_HandlingUnit_AllocateQr`, retains GUID fallback without consuming STT while canonical emission is off, and carries source `MergedLotCode` (including `GH-`) to child HUs. The migration is committed but has not been executed against a database; validate its exact-definition guards on a non-production copy and rerun the live writer audit. The subsequent live definition of `HandlingUnit_Create` showed a third confirmed gap: it directly called `usp_FVN_Tem_NextTemNo` and `ufn_FVN_BuildTemQr`, and only mapped FG/WIP lots. Forward migration 370 now routes it through the shared allocator for FG, WIP and COMPONENT lots, while retaining the GUID fallback and existing transaction requirement. Migration 370 is committed but has not been executed against a database; validate its exact-definition guards on a non-production copy and rerun the live writer audit. SQL Agent audit returned no matching jobs. |
| 5 | Enable canonical emission in COMPONENT → WIP → FG order | Not run | Keep `@Apply=0` until C# and SQL readers are deployed, SQL writer audit is clean, and the legacy component transform path is blocked or proven unused. Run preflight and a print/scan/reconcile cycle per kind. No production switch was changed. |
| 6 | Document QR family boundaries | Implemented | `TEM_STANDARD.md` now separates box/master labels, customer labels, FVN2, FVNG, GH- and the two LOT identity domains. |

## Important safety correction

C# `QrKindRegistry.EmitPrefix` must not silently emit a canonical FG/WIP prefix while its switch is off. Unlike component, FG's old `FVN-HU:<GUID>` is not a compatible `LOT|STT` shape, and WIP has no compatible old alias. The registry now throws when those kinds are not enabled rather than silently printing a new canonical prefix.

## Safe execution sequence

1. Deploy the C# reader changes to every workstation.
2. Run `OPS_AUDIT_HU_QR_WRITERS.sql` on the live `FVN_PCTP` DB and classify each result as reader, comment-only, or writer. Current expanded audit results showed no SQL Agent job matches; delivery scan/manual-combine and lifecycle trigger candidates were reviewed as consumers, indirect callers, or lifecycle guards rather than independent issuers.
3. Review and execute migrations `369_MES_SplitHuQrAllocator.sql`, `370_MES_HandlingUnitCreateSharedQrAllocator.sql`, and `371_MES_ComponentHuAndLotQrAllocator.sql` on a non-production copy first. Their guards require the live procedure definitions to match the reviewed shapes; a mismatch intentionally stops the migration.
4. Re-run the live writer audit and validate all split/merge and component LOT issue contracts, including disabled-switch legacy behavior, STT uniqueness, `MergedLotCode` inheritance, merged LOT handling, idempotent replay, and quantity balances.
5. Set `LEGACY_HU_TRANSFORM_MODE=BLOCK` before enabling COMPONENT, unless the owner has verified that all legacy split/merge callers are unused and documented that exception.
6. Run `OPS_ENABLE_NEW_TEM_PREFIX.sql` separately for COMPONENT, WIP and FG in that order, initially with `@Apply=0`. Only set `@Apply=1` after every preflight row is clean.
7. For each kind, print one controlled sample, scan it through every relevant reader, verify stored QR and counter uniqueness, then proceed to the next kind.
8. Set and communicate an operational date for stopping legacy-prefix issuance only after rollout acceptance. Stop reading legacy aliases only after physical old labels have left circulation and reconciliation proves this.

## Validation status

Migrations 369/370/371 and this status update were committed to the feature branch. None of these migrations has been executed against any database in this session. No SQL runtime validation or GitHub Actions test run is claimed. Run the solution build and `PCTP.QC.Tests` before merge; run SQL preflight/audit on a non-production copy first.
