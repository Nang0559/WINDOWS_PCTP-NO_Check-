[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path,
    [string]$OutputZip = "",
    [switch]$IncludeTests
)

$ErrorActionPreference = "Stop"

function Write-Utf8File {
    param([string]$Path, [string[]]$Lines)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($Path, $Lines, $encoding)
}

$RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot ".git"))) {
    throw "RepoRoot khong phai Git repository: $RepoRoot"
}

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
if ([string]::IsNullOrWhiteSpace($OutputZip)) {
    $OutputZip = Join-Path (Split-Path $RepoRoot -Parent) "MES_STOCKTAKE_SOURCE_$stamp.zip"
}
$OutputZip = [System.IO.Path]::GetFullPath($OutputZip)
if (Test-Path -LiteralPath $OutputZip) {
    throw "File output da ton tai, khong ghi de: $OutputZip"
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) "MES_STOCKTAKE_$stamp"
$packageRoot = Join-Path $tempRoot "MES_STOCKTAKE_SOURCE"
$null = New-Item -ItemType Directory -Path $packageRoot -Force

# Tu khoa tim trong noi dung va ten file. Giu danh sach rong de thu thap ca
# service/repository/helper dung chung co nhac den stocktake hoac ton kho.
$terms = @(
    "Stocktake", "MesStocktake", "FVN_Stocktake", "StocktakeFreeze",
    "Stocktake_Freeze", "Stocktake_Unfreeze", "Stocktake_Cancel",
    "Stocktake_Approve", "Stocktake_Post", "Stocktake_Count",
    "Stocktake_Snapshot", "StocktakeId", "StocktakeNo",
    "InventoryTransaction", "InventoryBalance", "InventoryLot",
    "FreezeWarehouse", "UnfreezeWarehouse", "FormMesStocktake",
    "MesStocktakeRepository", "Kiem ke", "Dong kho", "Mo kho"
)
$termRegex = ($terms | ForEach-Object { [regex]::Escape($_) }) -join "|"

$excludeRegex = '[\\/](\.git|bin|obj|packages|node_modules|TestResults|\.vs|\.idea)[\\/]'
$sourceExtensions = @(".cs", ".sql")
$projectExtensions = @(".csproj", ".sln", ".props", ".targets")
$selected = [System.Collections.Generic.Dictionary[string,string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$scanErrors = New-Object System.Collections.Generic.List[string]

$allFiles = Get-ChildItem -LiteralPath $RepoRoot -Recurse -File |
    Where-Object { $_.FullName -notmatch $excludeRegex }

foreach ($file in $allFiles) {
    $ext = $file.Extension.ToLowerInvariant()
    if ($sourceExtensions -notcontains $ext) { continue }

    $relative = $file.FullName.Substring($RepoRoot.Length).TrimStart('\','/')
    $matched = $false

    if ($file.Name -match $termRegex) {
        $matched = $true
        $selected[$relative] = "Filename match"
    }
    else {
        try {
            $raw = [System.IO.File]::ReadAllText($file.FullName)
            if ($raw -match $termRegex) {
                $matched = $true
                $selected[$relative] = "Content keyword match"
            }
        }
        catch {
            $scanErrors.Add("$relative | $($_.Exception.Message)")
        }
    }

    if ($IncludeTests -and $relative -match '(^|[\\/])(Tests?|IntegrationTests?)([\\/]|$)') {
        $selected[$relative] = "Test source included by switch"
    }
}

# Include known entry points even if a file has no matching text.
$forcedPaths = @(
    "PCTP/Modules/KhoCore/UI/FormMesStocktake.cs",
    "PCTP/Modules/KhoCore/Repositories/MesStocktakeRepository.cs",
    "SQL/FVN_PCTP/05_MES/Migrations/206_MES_StocktakeControls.sql",
    "SQL/FVN_PCTP/05_MES/Migrations/334_MES_SlotLevelInventoryLedgerAndFgReceiving.sql",
    "SQL/FVN_PCTP/05_MES/Migrations/335_MES_StocktakeSlotAwareFreeze.sql"
)
foreach ($relative in $forcedPaths) {
    $full = Join-Path $RepoRoot $relative
    if (Test-Path -LiteralPath $full -PathType Leaf) {
        $selected[$relative] = "Known entry point"
    }
}

# Copy selected source while preserving repository-relative paths.
foreach ($relative in ($selected.Keys | Sort-Object)) {
    $source = Join-Path $RepoRoot $relative
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { continue }

    $bucket = if ([System.IO.Path]::GetExtension($relative).ToLowerInvariant() -eq ".cs") {
        "01_CSHARP"
    } else {
        "02_SQL"
    }
    $destination = Join-Path (Join-Path $packageRoot $bucket) $relative
    $destinationDir = Split-Path -Parent $destination
    $null = New-Item -ItemType Directory -Path $destinationDir -Force
    Copy-Item -LiteralPath $source -Destination $destination -Force
}

# Verify that source files were actually copied before creating the ZIP.
$copiedCsCount = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "01_CSHARP") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ieq ".cs" }).Count
$copiedSqlCount = @(Get-ChildItem -LiteralPath (Join-Path $packageRoot "02_SQL") -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ieq ".sql" }).Count
if (($copiedCsCount + $copiedSqlCount) -eq 0) {
    throw "Khong copy duoc source C#/SQL. Selected=$($selected.Count). Kiem tra RepoRoot, forcedPaths va noi dung repository."
}

# Project/solution metadata helps identify compile targets and framework versions.
$projectFiles = $allFiles | Where-Object {
    $projectExtensions -contains $_.Extension.ToLowerInvariant()
}
foreach ($file in $projectFiles) {
    $relative = $file.FullName.Substring($RepoRoot.Length).TrimStart('\','/')
    $destination = Join-Path (Join-Path $packageRoot "03_PROJECT") $relative
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force
    Copy-Item -LiteralPath $file.FullName -Destination $destination -Force
}

# Git metadata is read-only. Do not include credentials, appsettings, config,
# binaries, database backups, or arbitrary non-source files.
$manifestDir = Join-Path $packageRoot "00_MANIFEST"
$null = New-Item -ItemType Directory -Path $manifestDir -Force

$gitInfo = New-Object System.Collections.Generic.List[string]
$gitInfo.Add("Repository: $RepoRoot")
$gitInfo.Add("Branch: " + ((& git -C $RepoRoot branch --show-current 2>$null) -join " "))
$gitInfo.Add("Commit: " + ((& git -C $RepoRoot rev-parse HEAD 2>$null) -join " "))
$gitInfo.Add("")
$gitInfo.Add("Working tree status:")
foreach ($line in (& git -C $RepoRoot status --short 2>$null)) { $gitInfo.Add($line) }
Write-Utf8File -Path (Join-Path $packageRoot "00_MANIFEST/git_info.txt") -Lines $gitInfo.ToArray()

$manifest = New-Object System.Collections.Generic.List[string]
$manifest.Add("MES STOCKTAKE SOURCE PACKAGE")
$manifest.Add("Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')")
$manifest.Add("Repository: $RepoRoot")
$manifest.Add("Branch: " + ((& git -C $RepoRoot branch --show-current 2>$null) -join " "))
$manifest.Add("Commit: " + ((& git -C $RepoRoot rev-parse HEAD 2>$null) -join " "))
$manifest.Add("Selected CSharp/SQL files: $($selected.Count)")
$manifest.Add("Project metadata files: $($projectFiles.Count)")
$manifest.Add("IncludeTests: $([bool]$IncludeTests)")
$manifest.Add("")
$manifest.Add("Selected files:")
foreach ($relative in ($selected.Keys | Sort-Object)) {
    $manifest.Add("$relative | $($selected[$relative])")
}
$manifest.Add("")
$manifest.Add("Scan warnings:")
if ($scanErrors.Count -eq 0) { $manifest.Add("None") }
else { foreach ($warning in $scanErrors) { $manifest.Add($warning) } }
Write-Utf8File -Path (Join-Path $packageRoot "00_MANIFEST/manifest.txt") -Lines $manifest.ToArray()

# Create archive and validate that it can be opened and contains source files.
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $OutputZip) -Force
Compress-Archive -Path (Join-Path $packageRoot "*") -DestinationPath $OutputZip -CompressionLevel Optimal

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($OutputZip)
try {
    $entries = @($archive.Entries)
    if ($entries.Count -lt 3) { throw "ZIP khong du noi dung: chi co $($entries.Count) entries." }
    # ZipArchive may expose path separators differently across .NET/PowerShell versions.
    # Validate by extension, not by a hard-coded directory separator/prefix.
    $csCount = @($entries | Where-Object { [System.IO.Path]::GetExtension($_.FullName) -ieq ".cs" }).Count
    $sqlCount = @($entries | Where-Object { [System.IO.Path]::GetExtension($_.FullName) -ieq ".sql" }).Count
    if (($csCount + $sqlCount) -eq 0) {
        $sampleEntries = ($entries | Select-Object -First 10 | ForEach-Object { $_.FullName }) -join "; "
        throw "ZIP khong co file C#/SQL. Entries=$($entries.Count). Mau entries: $sampleEntries"
    }
}
finally {
    $archive.Dispose()
}

$zipHash = (Get-FileHash -LiteralPath $OutputZip -Algorithm SHA256).Hash
Write-Host ""
Write-Host "========== MES STOCKTAKE PACKAGE =========="
Write-Host "C# files       : $csCount"
Write-Host "SQL files      : $sqlCount"
Write-Host "Project files  : $($projectFiles.Count)"
Write-Host "ZIP entries    : $($entries.Count)"
Write-Host "SHA256         : $zipHash"
Write-Host "Output         : $OutputZip"
Write-Host "PASS: ZIP mo duoc va co source C#/SQL."
Write-Host "============================================"

Remove-Item -LiteralPath $tempRoot -Recurse -Force
