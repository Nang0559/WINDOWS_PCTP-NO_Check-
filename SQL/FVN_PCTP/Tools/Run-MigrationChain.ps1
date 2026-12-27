<#
.SYNOPSIS
  Runs FVN_PCTP migrations (05_MES/Migrations + 08_Security) one file at a time, in numeric order,
  against a COPY of the database, and stops at the first error.

.DESCRIPTION
  Default is a DRY RUN: it only prints the plan (order, duplicates, gaps). Nothing touches SQL Server.
  To execute, add -Execute AND -ConfirmTarget "<Server>/<Database>" (exactly as typed in -Server/-Database).

  Every migration guards on DB_NAME() = N'FVN_PCTP', so the test copy must be a database NAMED FVN_PCTP
  on a TEST instance (restore the backup under that name on another server, or on a scratch instance).
  Never point this at production.

  sqlcmd flags used: -b (stop + errorlevel on error), -I (QUOTED_IDENTIFIER ON), -i file, and -f 65001
  (UTF-8 input; the files contain Vietnamese text) when the installed sqlcmd supports it (classic yes, go-sqlcmd no).

  Files whose version is already recorded in the ledger are skipped unless -Reapply is given (see that parameter).

  Order = migration number, then letter suffix (079b, 209A, 209B), then folder (05_MES before 08_Security).
  This order is INFERRED from file names. Read the printed plan before executing; duplicates are flagged.

.EXAMPLE
  # 1. dry run (plan only)
  .\Run-MigrationChain.ps1 -Server TESTSQL01 -FromVersion 000
  # 2. execute on the test copy
  .\Run-MigrationChain.ps1 -Server TESTSQL01 -FromVersion 254 -Execute -ConfirmTarget "TESTSQL01/FVN_PCTP" -RunDiagnostics
  # SQL authentication (password goes through the SQLCMDPASSWORD env var, not the command line)
  .\Run-MigrationChain.ps1 -Server TESTSQL01 -SqlUser sa -SqlPassword '...' -Execute -ConfirmTarget "TESTSQL01/FVN_PCTP"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Server,
    [string]$Database = 'FVN_PCTP',
    [string]$SqlUser,
    [string]$SqlPassword,
    [ValidatePattern('^\d{3}$')][string]$FromVersion = '000',
    [ValidatePattern('^\d{3}$')][string]$ToVersion = '999',
    [switch]$Execute,
    [string]$ConfirmTarget,
    [switch]$RunDiagnostics,
    # Adds -C (trust the server certificate). Newer sqlcmd builds require encryption by default.
    [switch]$TrustServerCertificate,
    # By default a file whose version (e.g. '268') is already in MES.FVN_SchemaMigration is SKIPPED. Several migrations
    # (264..269, 260/262/265...) re-create procedures/views without a ledger guard, so re-running them would overwrite
    # later in-place patches (270, 273, 274). -Reapply runs every file in the range again regardless of the ledger.
    [switch]$Reapply,
    # File names to leave out of the run. Manual worksheets, diagnostics and SQL Agent jobs live outside the
    # migration folders (05_MES\Worksheets, Diagnostics, Jobs), so nothing is excluded by default.
    [string[]]$Exclude = @(),
    [string]$LogDir
)

$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $PSScriptRoot 'logs' }
$root = Split-Path $PSScriptRoot -Parent
$folders = @('05_MES\Migrations', '08_Security')

# ---------- collect and order ----------
$items = @()
foreach ($rank in 0..($folders.Count - 1)) {
    $dir = Join-Path $root $folders[$rank]
    if (-not (Test-Path $dir)) { continue }
    Get-ChildItem -Path $dir -Filter '*.sql' -File | ForEach-Object {
        if ($_.Name -match '^(\d{3})([A-Za-z]?)[_ ]') {
            $items += [pscustomobject]@{
                Number = [int]$Matches[1]
                Key    = $Matches[1]
                Suffix = $Matches[2].ToUpperInvariant()
                Rank   = $rank
                Folder = $folders[$rank]
                Name   = $_.Name
                Path   = $_.FullName
            }
        }
    }
}
$from = [int]$FromVersion; $to = [int]$ToVersion
$plan = @($items | Where-Object { $_.Number -ge $from -and $_.Number -le $to -and ($Exclude -notcontains $_.Name) } |
          Sort-Object Number, Suffix, Rank, Name)
if ($plan.Count -eq 0) { throw "No migration files found between $FromVersion and $ToVersion under $root." }

Write-Host ("Plan: {0} files, {1} .. {2}" -f $plan.Count, $plan[0].Name, $plan[-1].Name)

if ($Exclude.Count -gt 0) { Write-Host ("Excluded: {0}" -f ($Exclude -join ', ')) }
$dups = @($plan | Group-Object Key, Suffix | Where-Object { $_.Count -gt 1 })
foreach ($g in $dups) {
    Write-Warning ("Duplicate number {0}: {1}. If both register the same MigrationVersion, the second file may return early and be skipped; the run flags files that add no ledger row." -f ($g.Group[0].Key + $g.Group[0].Suffix), (($g.Group | ForEach-Object { "$($_.Folder)\$($_.Name)" }) -join ' | '))
}
$present = @{}; foreach ($p in $plan) { $present[$p.Number] = $true }
$gaps = @(); for ($n = $plan[0].Number; $n -le $plan[-1].Number; $n++) { if (-not $present.ContainsKey($n)) { $gaps += ('{0:D3}' -f $n) } }
if ($gaps.Count -gt 0) { Write-Host ("Missing numbers in range (not an error by itself): {0}" -f ($gaps -join ', ')) }

if (-not $Execute) {
    $plan | ForEach-Object { '{0,-4} {1,-22} {2}' -f ($_.Key + $_.Suffix), $_.Folder, $_.Name } | Out-Host
    Write-Host "`nDRY RUN only. Nothing was executed. Re-run with -Execute -ConfirmTarget `"$Server/$Database`" on a TEST copy."
    return
}

# ---------- safety gates ----------
if ($ConfirmTarget -ne "$Server/$Database") {
    throw "Refusing to run: -ConfirmTarget must equal exactly `"$Server/$Database`"."
}
if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) { throw 'sqlcmd not found in PATH (install SQL Server command line utilities).' }

# Windows PowerShell 5.1 turns any text a native program writes to stderr (2>&1) into a terminating error
# while $ErrorActionPreference is 'Stop'. From here on every native call is judged by $LASTEXITCODE and by
# scanning its output, never by PowerShell's error stream.
$ErrorActionPreference = 'Continue'

$auth = @()
if ($SqlUser) { $auth = @('-U', $SqlUser); $env:SQLCMDPASSWORD = $SqlPassword } else { $auth = @('-E') }
$base = @('-S', $Server, '-d', $Database) + $auth + @('-b', '-I')
if ($TrustServerCertificate) { $base += '-C' }

function Invoke-Sql([string]$Query) {
    $out = & sqlcmd @base -h -1 -W -Q "SET NOCOUNT ON; $Query" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd failed: $($out -join ' ')" }
    return ($out | Out-String).Trim()
}

$dbName = Invoke-Sql 'SELECT DB_NAME();'
if ($dbName -ne $Database) { throw "Connected to '$dbName', expected '$Database'." }
Write-Host ("Connected: {0} / {1}" -f $Server, $dbName)

# UTF-8 input (-f 65001) exists in the classic sqlcmd but NOT in go-sqlcmd (winget Microsoft.Sqlcmd).
# Probe it so the script works with both; without it the tool's default file encoding is used.
$probe = & sqlcmd @base -f 65001 -h -1 -W -Q 'SET NOCOUNT ON; SELECT 1' 2>&1 | Out-String
if ($LASTEXITCODE -eq 0 -and $probe -notmatch 'Unknown Option|unknown shorthand|invalid') {
    $base += @('-f', '65001'); Write-Host 'Input codepage: UTF-8 (-f 65001)'
} else {
    Write-Warning 'This sqlcmd does not accept -f 65001. Files are read with its default encoding. After the run, verify Vietnamese text (see the note printed at the end).'
    $script:noCodepage = $true
}

New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$log = Join-Path $LogDir ("migration-chain-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
Write-Host "Log: $log"

# ---------- run ----------
$notRecorded = @()
$skipped = @()
# Versions (number + suffix) shared by several files are never skipped here: each such file decides for itself.
# Suffixed files (218A, 230A, 337A...) record their own version, so they are skipped like any other once applied.
$dupKeys = @($plan | ForEach-Object { $_.Key + $_.Suffix } | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
$i = 0
foreach ($m in $plan) {
    $i++
    Write-Host ("[{0}/{1}] {2}\{3}" -f $i, $plan.Count, $m.Folder, $m.Name) -NoNewline
    $version = $m.Key + $m.Suffix
    if (-not $Reapply -and ($dupKeys -notcontains $version)) {
        $done = [int](Invoke-Sql "IF OBJECT_ID(N'MES.FVN_SchemaMigration') IS NOT NULL SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion = N'$version' ELSE SELECT 0;")
        if ($done -gt 0) {
            Write-Host '  skipped (already in ledger; -Reapply to force)' -ForegroundColor DarkGray
            $skipped += $m.Name
            continue
        }
    }
    $before = [int](Invoke-Sql "IF OBJECT_ID(N'MES.FVN_SchemaMigration') IS NOT NULL SELECT COUNT(*) FROM MES.FVN_SchemaMigration ELSE SELECT 0;")
    $out = & sqlcmd @base -i $m.Path 2>&1
    $code = $LASTEXITCODE
    $text = ($out | Out-String)
    Add-Content -Path $log -Value ("===== {0}\{1} (exit {2}) =====`r`n{3}" -f $m.Folder, $m.Name, $code, $text) -Encoding UTF8
    $sqlError = [regex]::IsMatch($text, 'Msg \d+, Level (1[1-9]|2\d), State')
    if ($code -ne 0 -or $sqlError) {
        Write-Host '  FAILED' -ForegroundColor Red
        Write-Host ($text.Trim().Split("`n") | Select-Object -Last 25 | Out-String)
        Write-Host "Stopped at $($m.Name). Full output: $log" -ForegroundColor Red
        Write-Host "Fix, then resume with -FromVersion $($m.Key) (migrations are guarded to be re-runnable by ledger version)."
        exit 1
    }
    $after = [int](Invoke-Sql "IF OBJECT_ID(N'MES.FVN_SchemaMigration') IS NOT NULL SELECT COUNT(*) FROM MES.FVN_SchemaMigration ELSE SELECT 0;")
    if ($after -gt $before) { Write-Host '  ok (+ledger row)' -ForegroundColor Green }
    else { Write-Host '  ok, but added NO ledger row' -ForegroundColor Yellow; $notRecorded += $m.Name }
}

Write-Host "`nDone: $($plan.Count) files ($($skipped.Count) skipped as already applied), no SQL error."
if ($notRecorded.Count -gt 0) {
    Write-Host "Files that added no ledger row (already applied, returned early on a version collision such as 037/038/039/089/218, or do not register themselves; check each):" -ForegroundColor Yellow
    $notRecorded | ForEach-Object { "  $_" }
}
Write-Host "`nLast ledger rows:"
Invoke-Sql "SELECT TOP 15 MigrationVersion, AppliedAtUtc FROM MES.FVN_SchemaMigration ORDER BY AppliedAtUtc DESC, MigrationVersion DESC;" | Out-Host

if ($RunDiagnostics) {
    $diag = Join-Path $root '05_MES\Diagnostics\CorqDeliveryReadiness.sql'
    if (Test-Path $diag) {
        Write-Host "`n--- CorqDeliveryReadiness.sql (read-only diagnostic) ---"
        & sqlcmd @base -i $diag 2>&1 | Out-Host
    } else { Write-Warning "Diagnostic not found: $diag" }
}

if ($script:noCodepage) {
    Write-Host "`nEncoding check (this sqlcmd has no -f): the next result must show proper Vietnamese, not garbled characters." -ForegroundColor Yellow
    Invoke-Sql "SELECT FunctionCode, FunctionName FROM SEC.FunctionCatalog WHERE FunctionCode='SHIPPING.ORDER_UPLOAD';" | Out-Host
}

Write-Host @"

Next (manual, on the same copy): upload an order -> issue from 20-PART -> FG receive -> delivery.
Check explicitly: (1) same-slot MOVE BLOCKED -> AVAILABLE is accepted by the ledger (migration 268),
(2) partial receive, (3) confirm twice, (4) two users at once, (5) delivery scan of a PART-origin LOT.
"@
