<#
 Guard: the C# application must not GROW its dependency on the old B7R2_FCC architecture.

 Counts, in PCTP/**/*.cs with comments removed:
   - names of legacy stored procedures that exist only in B7R2_FCC (not in FVN_PCTP):
       Usp_Qrcode_LOAD_PHIEU_DOCQR*, Usp_Qrcode_Take_Lot*, Usp_Qrcode_gheplot*, Usp_BarCodeView_*, Usp_QrCode_GhepLot*,
       Usp_GhepLotPrintYM1, Usp_gheplotPrint*, sp_GetCurrentStockStatus
     (Usp_Qrcode_Update_Stock2405 is NOT counted: it was ported into FVN_PCTP by migrations 202 / 242.)
   - SQL that uses an old bare table name (no FVN_ prefix): DOCQRCODE, LUUDOCQRCODE, TMPPHIEUGIAOHANG*, LUUPHIEUGIAOHANG,
     IFSPHIEUGIAOHANG, STOCKTP after FROM / JOIN / INTO / UPDATE / TABLE.
 and compares the per-file count with .github/scripts/b7r2-legacy-baseline.txt ("path|count").

   ./.github/scripts/check-b7r2-legacy-calls.ps1                 # exit 1 if any file has MORE than its baseline
   ./.github/scripts/check-b7r2-legacy-calls.ps1 -Strict         # also fail when a count dropped (forces lowering the baseline)
   ./.github/scripts/check-b7r2-legacy-calls.ps1 -UpdateBaseline # rewrite the baseline from the current tree (after removing debt)

 The baseline is the debt list: the goal is to make it empty, never to raise a number. Comments are removed with a simple
 scan (full-line // comments and /* */ blocks); the baseline is produced by the same scan, so results stay comparable.
 Exercised with PowerShell 7 on Linux only; not run on Windows PowerShell 5.1.
#>
[CmdletBinding()]
param(
    [string]$Root = (git rev-parse --show-toplevel),
    [switch]$UpdateBaseline,
    [switch]$Strict
)
$ErrorActionPreference = 'Stop'
$baselinePath = Join-Path $Root '.github/scripts/b7r2-legacy-baseline.txt'
$procRx = [regex]'\b(?:Usp_Qrcode_LOAD_PHIEU_DOCQR\w*|Usp_Qrcode_Take_Lot\w*|Usp_Qrcode_gheplot\w*|Usp_BarCodeView_\w+|Usp_QrCode_GhepLot\w+|Usp_GhepLotPrintYM1|Usp_gheplotPrint\w*|sp_GetCurrentStockStatus)\b'
$tableRx = [regex]'(?i)\b(?:FROM|JOIN|INTO|UPDATE|TABLE)\s+(?:dbo\.)?\[?(?:DOCQRCODE|LUUDOCQRCODE|TMPPHIEUGIAOHANG\w*|LUUPHIEUGIAOHANG|IFSPHIEUGIAOHANG|STOCKTP)\]?\b'

function Strip-CsComments([string]$text) {
    $text = [regex]::Replace($text, '(?s)/\*.*?\*/', { param($m) "`n" * ($m.Value.Split("`n").Count - 1) })
    return [regex]::Replace($text, '(?m)^\s*//.*$', '')
}

Push-Location $Root
try {
    $current = [ordered]@{}
    foreach ($rel in (git ls-files 'PCTP/*.cs')) {
        $text = Strip-CsComments ([System.IO.File]::ReadAllText((Join-Path $Root $rel)))
        $n = $procRx.Matches($text).Count + $tableRx.Matches($text).Count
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
    foreach ($k in $current.Keys) {
        $b = 0; if ($baseline.ContainsKey($k)) { $b = $baseline[$k] }
        if ($current[$k] -gt $b) { $grew += ('{0}: {1} > baseline {2}' -f $k, $current[$k], $b) }
    }
    foreach ($k in $baseline.Keys) {
        $c = 0; if ($current.Contains($k)) { $c = $current[$k] }
        if ($c -lt $baseline[$k]) { $dropped += ('{0}: {1} < baseline {2}' -f $k, $c, $baseline[$k]) }
    }
    $total = ($current.Values | Measure-Object -Sum).Sum
    Write-Host ("B7R2 legacy-call scan: {0} reference(s) in {1} file(s)." -f $total, $current.Count)
    if ($dropped.Count -gt 0) {
        Write-Host 'Progress (lower than baseline; run with -UpdateBaseline to lock it in):'
        $dropped | ForEach-Object { Write-Host "  $_" }
    }
    if ($grew.Count -gt 0) {
        Write-Host 'NEW dependency on the old B7R2_FCC architecture (FVN_PCTP has no such procedure/table):'
        $grew | ForEach-Object { Write-Host "  $_" }
        throw 'B7R2 legacy-call scan failed: use MES procedures/tables instead of adding legacy calls.'
    }
    if ($Strict -and $dropped.Count -gt 0) { throw 'Baseline is stale: run with -UpdateBaseline and commit it.' }
    Write-Host 'B7R2 legacy-call scan OK (no growth).'
}
finally { Pop-Location }
