param(
    [Parameter(Mandatory = $true)] [string] $AppPath,
    [Parameter(Mandatory = $true)] [string] $OutputPath,
    [string] $WindowTitle = ""
)

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $AppPath)) { throw "App executable not found: $AppPath" }

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class PctpHelpCaptureNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint flags);
}
'@

$process = Start-Process -FilePath $AppPath -PassThru
Write-Host "PCTP được mở. Đăng nhập và điều hướng đến form cần chụp, sau đó nhấn Enter tại cửa sổ PowerShell này."
[void](Read-Host)
$process.Refresh()
if ($process.HasExited) { throw 'PCTP đã đóng trước khi chụp.' }
if ($WindowTitle -and $process.MainWindowTitle -notlike "*$WindowTitle*") {
    throw "Cửa sổ hiện tại '$($process.MainWindowTitle)' không khớp '$WindowTitle'. Không tạo ảnh nhầm form."
}
$handle = $process.MainWindowHandle
if ($handle -eq [IntPtr]::Zero) { throw 'Không tìm thấy main window handle của PCTP.' }

$rect = New-Object PctpHelpCaptureNative+RECT
if (-not [PctpHelpCaptureNative]::GetWindowRect($handle, [ref]$rect)) { throw 'Không đọc được kích thước cửa sổ.' }
$width = $rect.Right - $rect.Left
$height = $rect.Bottom - $rect.Top
if ($width -le 0 -or $height -le 0) { throw 'Cửa sổ không có kích thước hiển thị.' }

$bitmap = New-Object System.Drawing.Bitmap($width, $height)
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$hdc = $graphics.GetHdc()
try {
    if (-not [PctpHelpCaptureNative]::PrintWindow($handle, $hdc, 2)) {
        throw 'PrintWindow thất bại; kiểm tra session/RDP và quyền elevation của PCTP.'
    }
}
finally {
    $graphics.ReleaseHdc($hdc)
}
$directory = Split-Path -Parent $OutputPath
if ($directory) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
$bitmap.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
$graphics.Dispose()
$bitmap.Dispose()
Write-Host "Đã lưu ảnh PNG: $OutputPath ($width x $height). Kiểm tra title trước khi gắn ảnh vào bài Help."
