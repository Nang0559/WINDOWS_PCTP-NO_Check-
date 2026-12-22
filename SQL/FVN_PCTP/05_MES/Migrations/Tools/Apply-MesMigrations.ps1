<#
 Áp dụng tuần tự các migration MES trên MỘT bản sao DB và DỪNG ở lỗi đầu tiên.
 sqlcmd -b thoát ngay khi một batch lỗi, nên không còn tình trạng các batch sau vẫn chạy và migration vẫn tự ghi nhận (như lỗi 308/295).
 Ví dụ: .\Apply-MesMigrations.ps1 -Server .\SQL2022 -Database FVN_PCTP_COPY -From 309 -To 316 -ConfirmBackup
 Xác thực: mặc định Windows (-E). Dùng -User để đăng nhập SQL; mật khẩu lấy từ biến môi trường SQLCMDPASSWORD.
#>
param(
    [Parameter(Mandatory=$true)][string]$Server,
    [Parameter(Mandatory=$true)][string]$Database,
    [Parameter(Mandatory=$true)][int]$From,
    [Parameter(Mandatory=$true)][int]$To,
    [string]$User,
    [switch]$ConfirmBackup,
    [switch]$WhatIfOnly
)
$ErrorActionPreference = 'Stop'
if (-not $ConfirmBackup -and -not $WhatIfOnly) { throw 'Thêm -ConfirmBackup sau khi đã sao lưu DB; hoặc dùng -WhatIfOnly để chỉ liệt kê.' }
$dir = Split-Path -Parent $PSScriptRoot
$files = @(Get-ChildItem -Path $dir -Filter '*.sql' -File | ForEach-Object {
    if ($_.Name -match '^(\d{3})([a-z]?)_' -and $_.Name -notmatch '(?i)READONLY|PRECHECK') {
        $number = [int]$Matches[1]
        if ($number -ge $From -and $number -le $To) {
            [pscustomobject]@{ Number=$number; Suffix=$Matches[2].ToUpperInvariant(); Version=('{0:D3}{1}' -f $number,$Matches[2].ToUpperInvariant()); File=$_ }
        }
    }
} | Sort-Object Number,Suffix,@{Expression={$_.File.Name}})
if (-not $files) { throw "Không có migration nào trong khoảng $From-$To." }
$duplicateVersions = @($files | Group-Object Version | Where-Object Count -gt 1)
if ($duplicateVersions.Count -gt 0) {
    $detail = $duplicateVersions | ForEach-Object { "$($_.Name): $(($_.Group | ForEach-Object { $_.File.Name }) -join ', ')" }
    throw "Có version migration trùng tên; xử lý thủ công trước khi dùng runner này: $($detail -join '; ')"
}
$auth = if ($User) { @('-U', $User) } else { @('-E') }
function Invoke-Sql([string]$File) {
    & sqlcmd -S $Server -d $Database @auth -b -I -f 65001 -i $File
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd lỗi (mã $LASTEXITCODE) ở $File. Dừng; sửa rồi chạy lại từ migration này." }
}
function Test-MigrationRecorded([string]$Version) {
    $query = "SET NOCOUNT ON; IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL SELECT 0 ELSE SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion=N'$Version';"
    $result = & sqlcmd -S $Server -d $Database @auth -b -I -h -1 -W -Q $query
    if ($LASTEXITCODE -ne 0) { throw "Không đọc được MES.FVN_SchemaMigration cho version $Version." }
    return ([int](($result | Out-String).Trim()) -gt 0)
}
foreach ($item in $files) {
    $f = $item.File
    Write-Host ('==> ' + $f.Name)
    if (-not $WhatIfOnly) {
        if (Test-MigrationRecorded $item.Version) {
            Write-Host ('    skip: version ' + $item.Version + ' đã có trong ledger') -ForegroundColor DarkGray
            continue
        }
        Invoke-Sql $f.FullName
    }
}
if (-not $WhatIfOnly) {
    $gate = Join-Path $dir 'Diagnostics/316_GATE_STATUS_READONLY.sql'
    if (Test-Path $gate) {
        Write-Host '==> Diagnostics/316_GATE_STATUS_READONLY.sql'
        Invoke-Sql $gate
    }
}
