<#
 G90 static scan: operational references to dbo.FVN_STOCKTP / dbo.vFVN_STOCKTP / TR_FVN_STOCKTP_* must be ZERO
 outside historical migrations, rollback scripts and diagnostics. Unlike check-canonical-stock-legacy-growth.ps1
 (diff budget over *.cs/*.sql/*.csproj), this scans the WHOLE working tree, including PCTP.QC.* and *.ps1/*.yml.

   ./.github/scripts/check-legacy-stocktp-zero.ps1            # exit 1 when a STRICT zone has a reference
   ./.github/scripts/check-legacy-stocktp-zero.ps1 -Verbose   # list every hit

 Zones
   STRICT  PCTP/, PCTP.QC.SqlIntegration/, PCTP.QC.TestRunner/, PCTP.QC.UI/, SQL/ outside historical migrations -> fail
   TESTS   PCTP.QC.Tests/ -> reported only (many tests legitimately assert the token is ABSENT or read historical migrations)
   SKIPPED SQL/**/Migrations/NNN_*.sql, SQL/**/Migrations/Rollback/, SQL/**/Diagnostics/, *.md, docs/, this script
 Comments are stripped first (C# line/block comments, SQL line/block comments, PowerShell line/block comments, and YAML line comments).
 NOT executed on Windows PowerShell here; logic was cross-checked with an equivalent Python scan.
#>
[CmdletBinding()]
param([string]$Root = (git rev-parse --show-toplevel))
$ErrorActionPreference = 'Stop'
$token = [regex]'\b(?:v?FVN_STOCKTP|TR_FVN_STOCKTP\w*)\b'
$exts  = '.cs', '.sql', '.ps1', '.csproj', '.yml', '.yaml'
$skip  = @(
    '(?i)/Migrations/Rollback/',
    '(?i)/Migrations/\d{3}[A-Z]?_[^/]+\.sql$',
    '(?i)/Diagnostics/',
    '(?i)^docs?/',
    '(?i)\.md$',
    '(?i)^\.github/scripts/check-.*legacy.*\.ps1$'
)

function Strip-Comments([string]$text, [string]$ext) {
    switch ($ext) {
        { $_ -in '.cs' }            { $text = [regex]::Replace($text, '(?s)/\*.*?\*/', { param($m) "`n" * ($m.Value.Split("`n").Count - 1) }); return [regex]::Replace($text, '(?m)(?<!:)//.*$', '') }
        { $_ -in '.sql' }           { $text = [regex]::Replace($text, '(?s)/\*.*?\*/', { param($m) "`n" * ($m.Value.Split("`n").Count - 1) }); return [regex]::Replace($text, '(?m)--.*$', '') }
        { $_ -eq '.ps1' }           { $text = [regex]::Replace($text, '(?s)<#.*?#>', { param($m) "`n" * ($m.Value.Split("`n").Count - 1) }); return [regex]::Replace($text, '(?m)(?<![\w"''])#.*$', '') }
        { $_ -in '.yml', '.yaml' }  { return [regex]::Replace($text, '(?m)(?<![\w"''])#.*$', '') }
        default                     { return $text }
    }
}

Push-Location $Root
try {
    $strict = New-Object System.Collections.Generic.List[string]
    $tests  = 0
    foreach ($rel in (git ls-files)) {
        $ext = [System.IO.Path]::GetExtension($rel).ToLowerInvariant()
        if ($exts -notcontains $ext) { continue }
        if ($skip | Where-Object { $rel -match $_ }) { continue }
        $text = Strip-Comments ([System.IO.File]::ReadAllText((Join-Path $Root $rel))) $ext
        $n = $token.Matches($text).Count
        if ($n -eq 0) { continue }
        if ($rel -like 'PCTP.QC.Tests/*') { $tests += $n; Write-Verbose "TESTS  $n  $rel"; continue }
        $strict.Add("$n  $rel")
    }
    Write-Host "G90 scan: PCTP.QC.Tests (informational): $tests reference(s)"
    if ($strict.Count -gt 0) {
        Write-Host "G90 scan: STRICT zones still reference the retired FVN_STOCKTP architecture:"
        $strict | ForEach-Object { Write-Host "  $_" }
        throw "G90 scan failed: $($strict.Count) file(s) in strict zones. Move them to MES.vw_FVN_FgLotRegister / MES.usp_FVN_FgLotRegister_*."
    }
    Write-Host 'G90 scan OK: 0 operational references in PCTP/, PCTP.QC.SqlIntegration/, PCTP.QC.UI/, PCTP.QC.TestRunner/, SQL/.'
}
finally { Pop-Location }
