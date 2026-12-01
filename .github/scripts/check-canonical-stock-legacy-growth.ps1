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
    foreach ($line in ($diff -split "`n")) {
        if ($line.StartsWith('+++') -or $line.StartsWith('---')) { continue }
        if ($line.StartsWith('+')) { $added += [regex]::Matches($line.Substring(1), $escaped).Count }
        elseif ($line.StartsWith('-')) { $removed += [regex]::Matches($line.Substring(1), $escaped).Count }
    }
    if ($added -gt $removed) {
        throw "Legacy stock reference growth detected for '$token': +$added / -$removed. Use canonical MES APIs or remove at least the same number of legacy references in this change."
    }
    Write-Host "Legacy reference budget OK: $token (added $added, removed $removed)"
}
