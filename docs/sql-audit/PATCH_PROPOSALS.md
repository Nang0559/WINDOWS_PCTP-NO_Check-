# SQL patch proposals — pending DBA/UAT review

Date: 2026-12-24. No statement in this file is deployment-ready. Do not run it against a shared or production database. P-001 below is superseded by the architectural decision recorded on 2026-12-24; it is retained as audit history, not as an open request to widen C# callers or change SQL.

## P-001 — Decision: keep the legacy application boundary at 120 characters

**Decision:** keep `LegacySqlHuQrParameterGuard.MaxLength=120` and the C# parameter size at 120 for all eight logical guarded operations. There are nine Guard call expressions because `ComponentIssue_ResolveHandlingUnit` has two C# callers (the demand repository and warehouse voucher repository).

**SQL evidence:** the original procedure definitions in migrations 186/192/196 use `nvarchar(120)`. Migration 377 dynamically widened matching QR parameters to `nvarchar(850)` and rolls back if any non-excluded QR parameter remains narrow. Thus on a DB where 377 succeeded, the relevant current SQL signatures are expected to be 850; this is an SQL superset of the C# caller's 120-character bound, not evidence to remove the guard. The read-only verifier reports deployed SQL signature widths only; it does not test the C# policy.

| Guarded logical operation | C# caller(s) | SQL procedure | Source definitions / SQL width after 377 |
|---|---|---|---|
| Issue HU resolve | `ComponentDemandRepository.GetHandlingUnitForIssue`; `WarehouseVoucherRepository.ResolveIssueCarton` | `MES.usp_FVN_ComponentIssue_ResolveHandlingUnit` | 186: 120 → 377: 850 |
| Issue PART → WIP | `ComponentDemandRepository.PostIssueHandlingUnit` | `MES.usp_FVN_ComponentIssue_PostHandlingUnit` | 186/310: 120 → 377: 850 |
| HU material balance | `ComponentDemandRepository.GetHandlingUnitMaterialBalance` | `MES.usp_FVN_HandlingUnit_GetMaterialBalance` | 186: 120 → 377: 850 |
| Consume WIP | `ProductionExecutionRepository.ConsumeMaterialByQr` | `MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit` | 186/196: 120 → 377: 850 |
| Resolve return carton | `WarehouseVoucherRepository.ResolveReturnCarton` | `MES.usp_FVN_WhVoucher_ResolveReturnCarton` | 196: 120 → 377: 850 |
| Post warehouse carton voucher | `WarehouseVoucherRepository.PostCarton` | `MES.usp_FVN_WhVoucher_PostCarton` | 196: 120 → 377: 850 |
| Receive NG return into WIP | `ComponentNgReturnService.ReceiveWip` | `MES.usp_FVN_ComponentNgReturn_ReceiveWip` | 192: 120 → 377: 850 |
| Issue replacement HU | `ComponentNgReturnService.IssueReplacement` | `MES.usp_FVN_ComponentReplacement_IssueHandlingUnit` | 192: 120 → 377: 850 |

Migration 377 also widens `MES.usp_FVN_HandlingUnit_WipOpeningBalance` to 850, but the repo scan found no direct C# caller guarded by `LegacySqlHuQrParameterGuard` for that procedure.

**Why no forward migration:** C# binds at most 120 and rejects longer input before execution. A wider SQL parameter safely accepts this narrower caller contract. Narrowing SQL signatures would be an unnecessary breaking change for other SQL callers and would conflict with migration 377's v3 storage/writer contract. Do not edit or replay migration 377. No SQL migration is needed solely to align the application boundary.

The earlier proposed widening patch was based on the pre-guard state and is withdrawn by this decision. The procedure list is:

| Procedure | Source migration | C# caller |
|---|---:|---|
| `MES.usp_FVN_ComponentIssue_ResolveHandlingUnit` | 186 | `ComponentDemandRepository.GetHandlingUnitForIssue`, `WarehouseVoucherRepository.ResolveIssueCarton` |
| `MES.usp_FVN_HandlingUnit_GetMaterialBalance` | 186 | `ComponentDemandRepository.GetHandlingUnitMaterialBalance` |
| `MES.usp_FVN_ComponentIssue_PostHandlingUnit` | 186; later body patches 196/310 | `ComponentDemandRepository.PostIssueHandlingUnit` |
| `MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit` | 186; later body patch 196 | `ProductionExecutionRepository.ConsumeMaterialByQr` |
| `MES.usp_FVN_HandlingUnit_WipOpeningBalance` | 186 | No direct C# literal caller found |
| `MES.usp_FVN_WhVoucher_ResolveReturnCarton` | 196 | `WarehouseVoucherRepository.ResolveReturnCarton` |
| `MES.usp_FVN_WhVoucher_PostCarton` | 196 | `WarehouseVoucherRepository.PostCarton` |
| `MES.usp_FVN_ComponentNgReturn_ReceiveWip` | 192 | `ComponentNgReturnService.ReceiveWip` |
| `MES.usp_FVN_ComponentReplacement_IssueHandlingUnit` | 192 | `ComponentNgReturnService.IssueReplacement` |

**Trade-off:** current legal HU v3 QR payloads around 270–315 characters are rejected by the guarded legacy operations. This is intentional under the 120-character decision and prevents truncation/ambiguous lookup; affected operations return a validation error before SQL. FVN3C compact encoding can be shorter for some field values but is not guaranteed to fit 120 under the supported Site/Part/LOT/UOM limits. No call-layer re-encoding or core QR change is authorized.

LabelId is a 36-character identity, but these eight procedures resolve by exact `QrPayload`; the existing calls do not pass LabelId or map it to an HU/operation. A LabelId token would require a separate ID-based SQL contract/wrapper for each relevant operation with Site, category, lifecycle, FIFO, idempotency and transaction guards preserved. That is not a safe DTO-only substitution and is deferred.

**Required QA checks:** assert the Guard accepts length 120, rejects 121, and returns the original payload unchanged at 120. Use the read-only verifier against a disposable QA DB to record live SQL procedure widths (expected 850 if migration 377 is ledgered and applied), then exercise the application boundary with ≤120 and >120 QR values without writing to a real DB. Do not alter live procedure definitions for this decision.

## Read-only verifier

Run `Verify_HuQrProcedureParameterWidths_READONLY.sql` in the intended QA database. It performs SELECTs only and reports missing procedures or unexpected parameter widths. It does not alter schema or data.
