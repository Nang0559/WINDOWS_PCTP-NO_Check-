param(
    [Parameter(Mandatory = $true)][string]$BaseRef,
    [Parameter(Mandatory = $true)][string]$HeadRef
)
$ErrorActionPreference = 'Stop'

# These files intentionally preserve/verify V1 offsets:
# - LotCodeHelper contains the explicit historical V1 compatibility wrappers.
# - Migration 162 is the pre-layout transition migration; migration 164 replaces its 13/20 matching logic.
# - Migration 163 backfills GearCode from the historical V1 13th character.
# - Migration 164 mentions old 13/20 prefixes only as guarded text being replaced in the deployed procedure.
# - The read-only diagnostic compares the V1 layout with historical SUBSTRING offsets.
$allowList = @(
    'PCTP/Shared/Common/LotCodeHelper.cs',
    # Explicit V1 fallback paths documented in LOT_FIXED_OFFSET_CONSUMER_INVENTORY.md.
    'PCTP/Shared/Common/LotNoLayoutAmbient.cs',
    'PCTP/Shared/Helpers/QRCodeParser.cs',
    'SQL/FVN_PCTP/05_MES/Migrations/162_MES_DeliverySessionConfiguredLabelPairing.sql',
    'SQL/FVN_PCTP/05_MES/Migrations/163_MES_DynamicLotNoLayoutFoundation.sql',
    'SQL/FVN_PCTP/05_MES/Migrations/164_MES_DynamicProductionLotGeneratorAndWriters.sql',
    'SQL/FVN_PCTP/05_MES/Diagnostics/ValidateDynamicInternalLotLayout.sql',
    # Superseded compatibility text kept verbatim for rollback; replaced procedures already live in 163/165/168.
    'SQL/FVN_PCTP/05_MES/Migrations/Rollback/169_ROLLBACK.sql',
    # Migration 202 rollback restores the pre-cutover delivery procedure and is never deployed as runtime code.
    'SQL/FVN_PCTP/05_MES/Migrations/Rollback/202_ROLLBACK.sql',
    # Contains the guard's own positive samples (lines that must be flagged).
    'PCTP.QC.Tests/LotLayoutHardeningMigrationTests.cs',
    # Tests that assert V1 compatibility behaviour / SQL text on purpose.
    'PCTP.QC.Tests/CustomerLabelRoutingContractTests.cs',
    'PCTP.QC.Tests/LotContextTests.cs',
    'PCTP.QC.Tests/LotNoLayoutAmbientTests.cs',
    'PCTP.QC.Tests/LotFixedOffsetRegressionGuardTests.cs',
    # Tests intentionally exercise the historical V1 13-character FIFO key.
    'PCTP.QC.Tests/LotFifoKeyTests.cs',
    # Shift-code length validation is unrelated to LOT segment offsets.
    'PCTP/Modules/MesPlanning/ShiftGearSetup.cs',
    # Migration 178 validates IFS gear/shift Name length, not LOT layout offsets.
    'SQL/FVN_PCTP/05_MES/Migrations/178_MES_GearShiftFromBravo.sql',
    # Migration 166 only mentions the old widths inside a comment that says they no longer remain.
    'SQL/FVN_PCTP/05_MES/Migrations/166_MES_RepairDynamicLotMigration164.sql'
)

. (Join-Path $PSScriptRoot 'lot-layout-offset-patterns.ps1')
$patterns = $script:LotOffsetPatterns

$diff = git diff --no-ext-diff --unified=0 "$BaseRef...$HeadRef" -- '*.cs' '*.sql'
if ($LASTEXITCODE -ne 0) { throw 'git diff failed; verify BaseRef/HeadRef are fetched.' }

$currentPath = ''
$violations = @()
foreach ($line in ($diff -split '\r?\n')) {
    if ($line.StartsWith('+++ b/')) {
        $currentPath = $line.Substring(6).Trim()
        continue
    }
    if (-not $line.StartsWith('+') -or $line.StartsWith('+++')) { continue }
    if ($allowList -contains $currentPath) { continue }

    $addedText = $line.Substring(1)
    foreach ($pattern in $patterns) {
        if ([regex]::IsMatch($addedText, $pattern)) {
            $violations += "$currentPath :: $addedText"
            break
        }
    }
}

if ($violations.Count -gt 0) {
    $violations | ForEach-Object { Write-Error $_ }
    throw 'New fixed Gear/13-character LOT offsets detected. Use LotNoLayout + stored LayoutId; add only explicit V1 compatibility in the approved compatibility files.'
}
Write-Host 'LOT layout offset guard passed: no new hard-coded Gear/13-character offsets.'
