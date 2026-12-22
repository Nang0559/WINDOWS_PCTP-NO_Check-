# Handoff — Component PO labels / compact QR

Updated: 2026-12-22

## Current worktree

`git status -s` shows pending edits in `CHANGELOG_AI.md`, `ComponentPoLabelIssuePlan.cs`, `ComponentPoLabelData.cs`, `ComponentPoLabelIssuePlanTests.cs`, migration `README.md`, plus new migration 399. This handoff file is also new. No other files were changed in this turn.

## Migrations 395–399

| Version | File present | Database status |
| --- | --- | --- |
| 395 | Yes | Prior deployment is described in the work history; not queried in this turn |
| 396 | Yes | Prior deployment is described in the work history; not queried in this turn |
| 397 | Yes | User reported continuing after 397; ledger not queried in this turn |
| 398 | Yes | User reported continuing after 398; ledger not queried in this turn |
| 399 | Yes | Not applied/verified in DB; changelog says SQL migration and UAT remain pending |

Check `MES.FVN_SchemaMigration` on the test DB before relying on these versions. Migration 399 is forward-only; it pairs IssueLabels' TVP QR and plan LabelId, exposes HU LabelId to print preparation, and probes the live compact QR validator.

## C# changes and validation

- `ComponentPoLabelIssuePlan.ToLabelQrTable` decodes each QR, requires its embedded LabelId to match the row snapshot, and rejects duplicate LabelIds before building the TVP.
- `ComponentPoLabelData.PrepareSheet` checks QR LabelId against the returned ComponentLot LabelId and, when present, HandlingUnit LabelId.
- A focused test was added for a QR/plan LabelId mismatch.
- `dotnet msbuild PCTP.Net10.csproj /t:Compile /p:Configuration=Release` passed. Full build could not complete its copy step because the running app held `PCTP.exe`/`PCTP.dll` (MSB3027/MSB3021). No fresh test run was completed. Existing changelog records `HuDomainFvnV3Tests.cs` compile errors (`HuDomain` unresolved, CS0246/CS0103) from a previous focused test attempt.
- `git diff --check` produced no output (pass).

## UAT checklist — two cases

1. **PO-2026-0101 (PurchaseOrderId 14):** confirm RELEASED and active COMPONENT packaging spec; run issue/print 16/A4; verify each printed QR decodes and `LabelId`, LOT, Qty, Maker/Date match the corresponding ComponentLot and HU; retry and confirm no duplicate HU/QR.
2. **PO-2026-0102 (PurchaseOrderId 15, three lines):** run issue/print 16/A4; check each line's PlanKey → LabelId → QR → ComponentLot.LabelId → HandlingUnit.LabelId mapping; confirm no 66536, correct per-line label content, and retry behavior.

```text
git diff --check
(no output; pass)
```

## Backlog for next session

- Normalize the Linh kiện menu to PART.
- Review LookUpEdit Site/PartNo behavior in Soạn linh kiện.
- Trace and align the data flow and Control Tower.
- Diagnose `MES.vw_FVN_ComponentTemStatus`.

## Guardrails

Do not edit migrations 386–394, KhoCore/ReceiptComplete, or the `@PalletQr`/`PalletQr` adapter. No SQL migration or UAT was run for this handoff.
