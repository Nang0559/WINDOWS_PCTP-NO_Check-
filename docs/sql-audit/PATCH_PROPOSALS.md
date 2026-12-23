# SQL patch proposals — pending DBA/UAT review

Date: 2026-12-23. No statement in this file is deployment-ready. Do not run it against a shared or production database.

## P-001 — Align HU QR procedure parameter width

**Evidence:** HU QR codec permits 850 characters and several C# callers previously bound `nvarchar(850)`, while source migrations declare `@HandlingUnitQrPayload nvarchar(120)`. SQL Server can truncate a bound parameter to the declared procedure parameter width. The affected definitions found in the migration corpus are:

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

**Proposal:** a new forward migration should alter all nine procedure parameter declarations to `nvarchar(850)` (and any dependent local variables/temp-table columns that hold the complete payload), preserve parameter names/order and all procedure body guards, then run a focused SQL contract/UAT suite. Migration 233 also contains a staging column `HandlingUnitQrPayload nvarchar(120)`; inspect whether it persists complete QR values before deciding whether that column belongs in the patch. Review actual live definitions first; do not replay historical files to repair a deployed database. This patch must not change `@PalletQr`, `UQ_FVN_HandlingUnit_Qr`, `LabelId`, HU v3 serialization, or migrations 386–394.

**Current application mitigation:** `PCTP.Shared.Labels.LegacySqlHuQrParameterGuard` rejects a QR longer than 120 before the eight C#-called procedures are called. `WipOpeningBalance` has no direct C# literal caller in the repository scan. This prevents a truncated scan from resolving to a different HU. It also means long legal HU v3 payloads cannot use these legacy procedure paths until the forward patch is approved and deployed. The HU label codec remains unchanged.

**Required DBA/UAT checks:** compare `sys.parameters.max_length`, validate exact scan equality for 120 and 121/850 character inputs, wrong-Site rejection, duplicate/replay idempotency, FIFO, and exact LOT identity. Include a multi-lot HU and both issue and return/replacement flows. Rollback should restore the prior procedure definitions from a captured, reviewed live definition; never use a guessed historical migration body.

## Read-only verifier

Run `Verify_HuQrProcedureParameterWidths_READONLY.sql` in the intended QA database. It performs SELECTs only and reports missing procedures or unexpected parameter widths. It does not alter schema or data.
