param(
    [string]$ExePath = '',
    [string]$OutDir = (Join-Path $PSScriptRoot '..\docs\help\assets'),
    [int]$WaitSeconds = 60
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if ([string]::IsNullOrWhiteSpace($ExePath)) {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $candidates = Get-ChildItem -Path (Join-Path $repoRoot 'PCTP') -Filter 'PCTP.exe' -File -Recurse |
        Where-Object { $_.FullName -match '\\bin-[^\\]+\\PCTP\.exe$' } |
        Sort-Object LastWriteTimeUtc -Descending
    if (-not $candidates) { throw 'No isolated Release PCTP.exe found under PCTP\bin-*; build the app first or pass -ExePath.' }
    $ExePath = $candidates[0].FullName
}

$ExePath = (Resolve-Path -LiteralPath $ExePath).Path
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HelpCaptureNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr extraData);
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr extraData);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern int GetDpiForWindow(IntPtr hwnd);
}
'@

$process = Start-Process -FilePath $ExePath -PassThru
try {
    try { $null = $process.WaitForInputIdle(30000) } catch { Write-Warning "WaitForInputIdle unavailable/timed out: $($_.Exception.Message)" }
    Write-Host "Started $ExePath (PID $($process.Id)). Sign in and open a form; press Enter here to capture visible windows, or type q to finish."
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    do {
        $line = Read-Host 'Navigate to a form; Enter captures current app windows, q exits'
        if ($line -eq 'q') { break }

        $handles = [System.Collections.Generic.List[IntPtr]]::new()
        [HelpCaptureNative]::EnumWindows({ param($hwnd, $unused)
            [uint32]$windowPid = 0
            [void][HelpCaptureNative]::GetWindowThreadProcessId($hwnd, [ref]$windowPid)
            if ($windowPid -eq [uint32]$process.Id -and [HelpCaptureNative]::IsWindowVisible($hwnd)) { $handles.Add($hwnd) }
            return $true
        }, [IntPtr]::Zero) | Out-Null

        if ($handles.Count -eq 0) {
            Write-Warning 'No visible windows for the app were found. Desktop interaction may be blocked by session/RDP/UAC; keep the app in the logged-in interactive desktop.'
            continue
        }

        foreach ($hwnd in $handles) {
            $rect = New-Object HelpCaptureNative+RECT
            if (-not [HelpCaptureNative]::GetWindowRect($hwnd, [ref]$rect)) { Write-Warning "Cannot get HWND bounds: $hwnd"; continue }
            $width = $rect.Right - $rect.Left; $height = $rect.Bottom - $rect.Top
            if ($width -lt 80 -or $height -lt 60) { Write-Warning "Skipping tiny window HWND $hwnd ($width x $height)"; continue }
            [void][HelpCaptureNative]::SetForegroundWindow($hwnd)
            Start-Sleep -Milliseconds 350
            $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            $captured = $false
            try {
                $hdc = $graphics.GetHdc()
                try { $captured = [HelpCaptureNative]::PrintWindow($hwnd, $hdc, 2) } finally { $graphics.ReleaseHdc($hdc) }
                if (-not $captured) {
                    try {
                        $bitmap.Dispose(); $graphics.Dispose()
                        $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
                        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
                        $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, (New-Object System.Drawing.Size($width, $height)), [System.Drawing.CopyPixelOperation]::SourceCopy)
                        $captured = $true
                    } catch {
                        $dpi = 0; try { $dpi = [HelpCaptureNative]::GetDpiForWindow($hwnd) } catch {}
                        Write-Warning "Capture failed for HWND $hwnd (DPI $dpi, $width x $height): $($_.Exception.Message). Desktop may be locked, disconnected, or DPI-scaled by the remote session."
                    }
                }
                if ($captured) {
                    $name = "PCTP-$($process.Id)-$($hwnd.ToInt64())-$(Get-Date -Format 'yyyyMMdd-HHmmss').png"
                    $path = Join-Path $OutDir $name
                    $bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
                    Write-Host "Saved HWND $hwnd, $width x $height, DPI $([HelpCaptureNative]::GetDpiForWindow($hwnd)): $path"
                }
            } finally { $graphics.Dispose(); $bitmap.Dispose() }
        }
        if ((Get-Date) -gt $deadline) { Write-Warning 'Capture wait window elapsed; you can rerun the script to capture more forms.'; break }
    } while ($true)
} finally {
    if (-not $process.HasExited) { Write-Host "Leaving app PID $($process.Id) open for operator review." }
}
