<#
 Guard: stop extending the OLD finished-goods split / combine path.
 Decision (docs/HU_UNIFIED_SPLIT_MERGE_PLAN.md): finished goods and components use ONE document model, MES.FVN_HandlingUnitOperation
 (SPLIT / MERGE, new HU + new QR, source tem RETIRED). The old FG path keeps the original QR and is being retired.

 Counts, per file in PCTP/**/*.cs with full-line // and /* */ comments removed, references to:
   usp_FVN_FgHU_Split*, usp_FVN_FgCombine*, usp_FVN_FgManualCombine*, usp_FVN_FgLotCombine*,
   FgCartonService, FgManualCombineService, FormTachLotGiaoHang
 and compares with .github/scripts/hu-legacy-transform-baseline.txt ("path|count"). More than the baseline = fail.

   ./.github/scripts/check-hu-legacy-transform-calls.ps1                  # exit 1 on growth
   ./.github/scripts/check-hu-legacy-transform-calls.ps1 -Strict          # also fail when a count dropped (baseline stale)
   ./.github/scripts/check-hu-legacy-transform-calls.ps1 -UpdateBaseline  # rewrite the baseline after removing legacy references
 Exercised with PowerShell 7 on Linux only; not run on Windows PowerShell 5.1.
#>
[CmdletBinding()]
param([string]$Root = (git rev-parse --show-toplevel), [switch]$UpdateBaseline, [switch]$Strict)
$ErrorActionPreference = 'Stop'
$baselinePath = Join-Path $Root '.github/scripts/hu-legacy-transform-baseline.txt'
$rx = [regex]'\b(?:usp_FVN_FgHU_Split\w*|usp_FVN_FgCombine\w*|usp_FVN_FgManualCombine\w*|usp_FVN_FgLotCombine\w*|FgCartonService|FgManualCombineService|FormTachLotGiaoHang)\b'

function Strip-CsComments([string]$text) {
    $text = [regex]::Replace($text, '(?s)/\*.*?\*/', { param($m) "`n" * ($m.Value.Split("`n").Count - 1) })
    return [regex]::Replace($text, '(?m)^\s*//.*$', '')
}
Push-Location $Root
try {
    $current = [ordered]@{}
    foreach ($rel in (git ls-files 'PCTP/*.cs')) {
        $n = $rx.Matches((Strip-CsComments ([System.IO.File]::ReadAllText((Join-Path $Root $rel))))).Count
        if ($n -gt 0) { $current[$rel] = $n }
    }
    if ($UpdateBaseline) {
        $lines = $current.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0}|{1}' -f $_.Name, $_.Value }
        [System.IO.File]::WriteAllLines($baselinePath, [string[]]@($lines), (New-Object System.Text.UTF8Encoding($false)))
        Write-Host ("Baseline written: {0} file(s), {1} reference(s)." -f $current.Count, ($current.Values | Measure-Object -Sum).Sum)
        return
    }
    $baseline = @{}
    if (Test-Path $baselinePath) {
        foreach ($l in [System.IO.File]::ReadAllLines($baselinePath)) {
            if ($l -match '^\s*#' -or [string]::IsNullOrWhiteSpace($l)) { continue }
            $p = $l.Split('|'); $baseline[$p[0]] = [int]$p[1]
        }
    }
    $grew = @(); $dropped = @()
    foreach ($k in $current.Keys) { $b = 0; if ($baseline.ContainsKey($k)) { $b = $baseline[$k] }; if ($current[$k] -gt $b) { $grew += ('{0}: {1} > baseline {2}' -f $k, $current[$k], $b) } }
    foreach ($k in $baseline.Keys) { $c = 0; if ($current.Contains($k)) { $c = $current[$k] }; if ($c -lt $baseline[$k]) { $dropped += ('{0}: {1} < baseline {2}' -f $k, $c, $baseline[$k]) } }
    Write-Host ("HU legacy-transform scan: {0} reference(s) in {1} file(s)." -f ($current.Values | Measure-Object -Sum).Sum, $current.Count)
    if ($dropped.Count -gt 0) { Write-Host 'Progress (lower than baseline; run with -UpdateBaseline to lock it in):'; $dropped | ForEach-Object { Write-Host "  $_" } }
    if ($grew.Count -gt 0) {
        Write-Host 'NEW use of the old FG split/combine path (use MES.FVN_HandlingUnitOperation via HandlingUnitOperationService):'
        $grew | ForEach-Object { Write-Host "  $_" }
        throw 'HU legacy-transform scan failed.'
    }
    if ($Strict -and $dropped.Count -gt 0) { throw 'Baseline is stale: run with -UpdateBaseline and commit it.' }
    Write-Host 'HU legacy-transform scan OK (no growth).'
}
finally { Pop-Location }
