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
$files = Get-ChildItem -Path $dir -Filter '*.sql' -File |
    Where-Object { $_.Name -match '^(\d{3})[a-z]?_' -and [int]$Matches[1] -ge $From -and [int]$Matches[1] -le $To } |
    Sort-Object Name
if (-not $files) { throw "Không có migration nào trong khoảng $From-$To." }
$auth = if ($User) { @('-U', $User) } else { @('-E') }
function Invoke-Sql([string]$File) {
    & sqlcmd -S $Server -d $Database @auth -b -I -f 65001 -i $File
    if ($LASTEXITCODE -ne 0) { throw "sqlcmd lỗi (mã $LASTEXITCODE) ở $File. Dừng; sửa rồi chạy lại từ migration này." }
}
foreach ($f in $files) {
    Write-Host ('==> ' + $f.Name)
    if (-not $WhatIfOnly) { Invoke-Sql $f.FullName }
}
if (-not $WhatIfOnly) {
    Write-Host '==> Diagnostics/316_GATE_STATUS_READONLY.sql'
    Invoke-Sql (Join-Path $dir 'Diagnostics/316_GATE_STATUS_READONLY.sql')
}
