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
    'SQL/FVN_PCTP/05_MES/Migrations/162_MES_DeliverySessionConfiguredLabelPairing.sql',
    'SQL/FVN_PCTP/05_MES/Migrations/163_MES_DynamicLotNoLayoutFoundation.sql',
    'SQL/FVN_PCTP/05_MES/Migrations/164_MES_DynamicProductionLotGeneratorAndWriters.sql',
    'SQL/FVN_PCTP/05_MES/Diagnostics/ValidateDynamicInternalLotLayout.sql'
)

$patterns = @(
    '(?i)\[\s*12\s*\]',
    '(?i)\.Substring\s*\(\s*12\s*,\s*1\s*\)',
    '(?i)SUBSTRING\s*\([^,]+,\s*13\s*,\s*1\s*\)',
    '(?i)SUBSTRING\s*\([^,]+,\s*1\s*,\s*13\s*\)',
    '(?i)LEFT\s*\([^,]+,\s*13\s*\)'
)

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
