# QR Prefix Registry - implementation and cutover status

Branch: `feature/unified-carton-lifecycle`

## Decision

The canonical MES carton/tag shapes remain:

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
| 4 | Route every SQL QR writer through one allocator | In progress; cutover blocker | Live audit returned 11 modules: 3 lifecycle triggers, 2 delivery scan procedures, manual FG combine, FG split, component split, HU create, component receipt helper and operation CreateOutput. The three triggers and delivery/manual-combine paths appear to be readers/guards, not proven QR issuers. `ComponentLot_SyncTemHandlingUnit` and `HandlingUnitOperation_CreateOutput` call the allocator. `HandlingUnit_Create` was extended by 353 to call it when a LOT and enabled prefix are supplied. `FgHU_SplitMulti` is a confirmed gap: 362 calls `usp_FVN_Tem_NextTemNo` + `ufn_FVN_BuildTemQr` directly and falls back to GUID QR. `ComponentTem_Split` needs its live definition before classification. SQL Agent audit returned no matching jobs. Use `OPS_EXPORT_HU_QR_MODULE_DEFINITIONS.sql` to retrieve full live definitions before writing the forward repair. |
| 5 | Enable canonical emission in COMPONENT → WIP → FG order | Not run | Keep `@Apply=0` until C# and SQL readers are deployed, SQL writer audit is clean, and the legacy component transform path is blocked or proven unused. Run preflight and a print/scan/reconcile cycle per kind. No production switch was changed. |
| 6 | Document QR family boundaries | Implemented | `TEM_STANDARD.md` now separates box/master labels, customer labels, FVN2, FVNG, GH- and the two LOT identity domains. |

## Important safety correction

C# `QrKindRegistry.EmitPrefix` must not silently emit a canonical FG/WIP prefix while its switch is off. Unlike component, FG's old `FVN-HU:<GUID>` is not a compatible `LOT|STT` shape, and WIP has no compatible old alias. The registry now throws when those kinds are not enabled rather than silently printing a new canonical prefix.

## Safe execution sequence

1. Deploy the C# reader changes to every workstation.
2. Run `OPS_AUDIT_HU_QR_WRITERS.sql` on the live `FVN_PCTP` DB and classify each result as reader, comment-only, or writer. Current audit results: no SQL Agent job matches; 3 lifecycle triggers and delivery/manual-combine procedures are likely readers/guards; `FgHU_SplitMulti` is a confirmed allocator gap; `ComponentTem_Split` still needs full-definition review.
3. Run `OPS_EXPORT_HU_QR_MODULE_DEFINITIONS.sql` and export the full definitions for `usp_FVN_ComponentTem_Split` and `usp_FVN_FgHU_SplitMulti` (plus other flagged modules if their definitions differ from the feature branch).
4. Replace every live writer that creates a new HU QR with the shared allocator. Re-run the audit and validate the affected procedure contracts.
5. Set `LEGACY_HU_TRANSFORM_MODE=BLOCK` before enabling COMPONENT, unless the owner has verified that all legacy split/merge callers are unused and documented that exception.
6. Run `OPS_ENABLE_NEW_TEM_PREFIX.sql` separately for COMPONENT, WIP and FG in that order, initially with `@Apply=0`. Only set `@Apply=1` after every preflight row is clean.
7. For each kind, print one controlled sample, scan it through every relevant reader, verify stored QR and counter uniqueness, then proceed to the next kind.
8. Set and communicate an operational date for stopping legacy-prefix issuance only after rollout acceptance. Stop reading legacy aliases only after physical old labels have left circulation and reconciliation proves this.

## Validation status

Changes were committed to the feature branch. The SQL scripts have not been executed against the production database, and no GitHub Actions test run was available for these commits in the current session. Run the solution build and `PCTP.QC.Tests` before merge; run SQL preflight/audit on a non-production copy first.
