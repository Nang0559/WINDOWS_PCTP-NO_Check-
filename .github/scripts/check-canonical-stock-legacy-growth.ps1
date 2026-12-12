param(
    [Parameter(Mandatory = $true)][string]$BaseRef,
    [Parameter(Mandatory = $true)][string]$HeadRef
)
$ErrorActionPreference = 'Stop'
$tokens = @('FVN_STOCKTP', 'vFVN_STOCKTP', 'FVN_SlotLot', 'SlotLotId')
$diff = git diff --no-ext-diff --unified=0 "$BaseRef...$HeadRef" -- '*.cs' '*.sql' '*.csproj'
if ($LASTEXITCODE -ne 0) { throw 'git diff failed; verify BaseRef/HeadRef are fetched.' }

foreach ($token in $tokens) {
    $escaped = [regex]::Escape($token)
    $added = 0
    $removed = 0
    $ignoreFile = $false
    foreach ($line in ($diff -split "`n")) {
        if ($line.StartsWith('diff --git ')) {
            # Negative contract tests mention retired names intentionally; rollback and explicit
            # retirement migrations must name the legacy objects they remove or fence.
            # Neither category creates a runtime dependency in the MES application.
            $ignoreFile = $line -match ' b/PCTP\.QC\.(?:Tests|SqlIntegration)/' -or
                $line -match ' b/SQL/FVN_PCTP/05_MES/Migrations/Rollback/' -or
                $line -match ' b/SQL/FVN_PCTP/05_MES/Migrations/(?:104_MES_DeliveryPartIfsOnlyAndRetireComparePart|111_MES_RetireBravoNhapTPView|147_MES_DeliveryLegacyWriteFence|169_MES_LotLayoutHardeningRetireGateSeedDb57|199_MES_StockTpQuantityColumnFence|200_MES_StockTpReceiptRegistryFromLedger|201_MES_StockTpReceiptDateAndLotAttributesFromMes|202_MES_DeliveryStockProcedureFromLedger|209A_MES_FixRetirementGate|209_MES_LegacyInventoryRetirementGate|209B_MES_CanonicalFgLotRegister|210_MES_RetireFvnStockTp)\.sql'
            continue
        }
        if ($ignoreFile) { continue }
        if ($line.StartsWith('+++') -or $line.StartsWith('---')) { continue }
        if ($line.StartsWith('+')) { $added += [regex]::Matches($line.Substring(1), $escaped).Count }
        elseif ($line.StartsWith('-')) { $removed += [regex]::Matches($line.Substring(1), $escaped).Count }
    }
    if ($added -gt $removed) {
        throw "Legacy stock reference growth detected for '$token': +$added / -$removed. Use canonical MES APIs or remove at least the same number of legacy references in this change."
    }
    Write-Host "Legacy reference budget OK: $token (added $added, removed $removed)"
}
