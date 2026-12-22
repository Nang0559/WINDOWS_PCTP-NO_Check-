param(
    [string]$ExePath = '',
    [string]$OutDir = (Join-Path $PSScriptRoot '..\docs\help\assets'),
    [switch]$Interactive,
    [string]$ManifestPath = (Join-Path $PSScriptRoot '..\docs\help\help-image-manifest.json'),
    [switch]$CheckCoverage
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($ExePath)) {
    $outputDirs = Get-ChildItem -Path (Join-Path $repoRoot 'PCTP') -Directory -Filter 'bin-*' -ErrorAction SilentlyContinue
    $candidates = @($outputDirs | ForEach-Object { Get-Item -LiteralPath (Join-Path $_.FullName 'PCTP.exe') -ErrorAction SilentlyContinue } |
        Sort-Object LastWriteTimeUtc -Descending)
    if (-not $candidates) { throw 'No isolated Release PCTP.exe found under PCTP\bin-*; build the app first or pass -ExePath.' }
    $ExePath = $candidates[0].FullName
}

$ExePath = (Resolve-Path -LiteralPath $ExePath).Path
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
if (-not [System.IO.Path]::IsPathRooted($ManifestPath)) { $ManifestPath = Join-Path $repoRoot $ManifestPath }
$ManifestPath = [System.IO.Path]::GetFullPath($ManifestPath)

Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class HelpCaptureNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr extraData);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr extraData);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint processId);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int maxCount);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern int GetDpiForWindow(IntPtr hwnd);
}
'@

function Get-AppWindows([int]$ProcessId) {
    $result = [System.Collections.Generic.List[object]]::new()
    [HelpCaptureNative]::EnumWindows({ param($hwnd, $unused)
        [uint32]$windowPid = 0
        [void][HelpCaptureNative]::GetWindowThreadProcessId($hwnd, [ref]$windowPid)
        if ($windowPid -eq [uint32]$ProcessId -and [HelpCaptureNative]::IsWindowVisible($hwnd)) {
            $title = [System.Text.StringBuilder]::new(512)
            [void][HelpCaptureNative]::GetWindowText($hwnd, $title, $title.Capacity)
            $result.Add([pscustomobject]@{ Handle = $hwnd; Title = $title.ToString() })
        }
        return $true
    }, [IntPtr]::Zero) | Out-Null
    return $result
}

function Save-WindowPng([IntPtr]$Handle, [string]$Path) {
    $rect = New-Object HelpCaptureNative+RECT
    if (-not [HelpCaptureNative]::GetWindowRect($Handle, [ref]$rect)) { throw "Cannot get HWND bounds for $Handle." }
    $width = $rect.Right - $rect.Left; $height = $rect.Bottom - $rect.Top
    if ($width -lt 100 -or $height -lt 60) { throw "Window $Handle has invalid size $width x $height." }
    $bitmap = New-Object System.Drawing.Bitmap($width, $height, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $hdc = $graphics.GetHdc()
        try { $captured = [HelpCaptureNative]::PrintWindow($Handle, $hdc, 2) } finally { $graphics.ReleaseHdc($hdc) }
        if (-not $captured) {
            try {
                $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, (New-Object System.Drawing.Size($width, $height)), [System.Drawing.CopyPixelOperation]::SourceCopy)
                $captured = $true
            } catch {
                $dpi = 0; try { $dpi = [HelpCaptureNative]::GetDpiForWindow($Handle) } catch {}
                throw "PrintWindow and CopyFromScreen failed (DPI $dpi, $width x $height). Session may be locked/disconnected or RDP-scaled: $($_.Exception.Message)"
            }
        }
        if (-not $captured) { throw 'Both PrintWindow and CopyFromScreen failed.' }
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        return [pscustomobject]@{ Width = $width; Height = $height; Dpi = [HelpCaptureNative]::GetDpiForWindow($Handle) }
    } finally { $graphics.Dispose(); $bitmap.Dispose() }
}

$catalogPath = Join-Path $repoRoot 'PCTP\Shell\Help\WmsHelpCatalog.cs'
$catalog = Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8
$topicMatches = [regex]::Matches($catalog, 'Topic\s*\(\s*(?:\r?\n\s*)?"([^"]+)"\s*,\s*"([^"]+)"')
$topics = @($topicMatches | ForEach-Object {
    [pscustomobject]@{ HelpKey = $_.Groups[1].Value; Title = $_.Groups[2].Value }
} | Where-Object { $_.HelpKey -ne 'Help.NotMapped' } | Sort-Object HelpKey -Unique)

function Get-MissingTopics {
    $manifestObject = $null
    if (Test-Path -LiteralPath $ManifestPath) {
        try { $manifestObject = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Warning "Cannot parse manifest '$ManifestPath': $($_.Exception.Message)" }
    }
    $skippedReasons = @{}
    if ($manifestObject -and $manifestObject.skipped) {
        foreach ($entry in $manifestObject.skipped) { $skippedReasons[[string]$entry.helpKey] = [string]$entry.reason }
    }
    return @($topics | Where-Object {
        $entry = if ($manifestObject) { $manifestObject.PSObject.Properties[$_.HelpKey] } else { $null }
        -not $entry -or -not (Test-Path -LiteralPath (Join-Path $OutDir ($_.HelpKey + '.png')))
    } | ForEach-Object {
        [pscustomobject]@{ HelpKey = $_.HelpKey; Title = $_.Title; Reason = $skippedReasons[$_.HelpKey] }
    })
}

if ($CheckCoverage) {
    $missing = @(Get-MissingTopics)
    if ($missing.Count -eq 0) { Write-Host "Image coverage: all $($topics.Count) selectable HelpKeys have PNG files and manifest entries in $OutDir."; exit 0 }
$lines = $missing | ForEach-Object { if ($_.Reason) { "{0} - {1} [SKIPPED: {2}]" -f $_.HelpKey, $_.Title, $_.Reason } else { "{0} - {1}" -f $_.HelpKey, $_.Title } }
    Write-Host "HelpKeys missing image/manifest coverage ($($missing.Count)):`n$($lines -join "`n")"
    exit 1
}

$missingTopics = @(Get-MissingTopics)
if ($Interactive -and $missingTopics.Count -eq 0) {
    Write-Host 'There are no missing HelpKey images. No app was started.'
    exit 0
}

$process = Start-Process -FilePath $ExePath -PassThru
try {
    try { $null = $process.WaitForInputIdle(30000) } catch { Write-Warning "WaitForInputIdle timed out/unavailable: $($_.Exception.Message)" }
    Write-Host "App started: $ExePath (PID $($process.Id)). Sign in and open the form and its Help window."
    do {
        if (-not $Interactive) { throw 'Use -Interactive to capture a chosen HelpKey and update its manifest entry.' }
        $missingTopics = @(Get-MissingTopics)
        if ($missingTopics.Count -eq 0) { Write-Host 'All catalog HelpKeys now have images and manifest entries.'; break }
        Write-Host 'Choose a missing HelpKey (Enter selects the first remaining item):'
        for ($i = 0; $i -lt $missingTopics.Count; $i++) {
$reasonText = if ($missingTopics[$i].Reason) { " - SKIPPED: {0}" -f $missingTopics[$i].Reason } else { '' }
Write-Host ("[{0}] {1} - {2}{3}" -f ($i + 1), $missingTopics[$i].HelpKey, $missingTopics[$i].Title, $reasonText)
        }
        $selection = Read-Host 'Press Enter for [1], enter a number, or Q to quit'
        if ($selection -match '^[Qq]$') { break }
        $index = 0
        if (-not [string]::IsNullOrWhiteSpace($selection) -and
            (-not [int]::TryParse($selection, [ref]$index) -or $index -lt 1 -or $index -gt $missingTopics.Count)) {
            Write-Warning 'Enter only a listed number or Q.'; continue
        }
        if ([string]::IsNullOrWhiteSpace($selection)) { $index = 1 }
        $selectedTopic = $missingTopics[$index - 1]
        $HelpKey = $selectedTopic.HelpKey
Write-Host ("Selected {0} - {1}. Open that topic in WMS Help, then press Enter." -f $HelpKey, $selectedTopic.Title)
        $null = Read-Host 'Press Enter when the matching Help topic is visible'

        $windows = @(Get-AppWindows -ProcessId $process.Id)
        if ($windows.Count -eq 0) {
            Write-Warning 'No visible PCTP HWND found. Check interactive desktop/RDP session and that app is running.'
            $HelpKey = ''
            continue
        }
        for ($i = 0; $i -lt $windows.Count; $i++) { Write-Host ("[{0}] HWND {1}  {2}" -f $i, $windows[$i].Handle, $windows[$i].Title) }
        $choice = Read-Host 'Enter the index of the WMS Help window to capture (blank cancels this key)'
        if ([string]::IsNullOrWhiteSpace($choice)) { $HelpKey = ''; continue }
        $index = -1
        if (-not [int]::TryParse($choice, [ref]$index) -or $index -lt 0 -or $index -ge $windows.Count) { Write-Warning 'Invalid window index.'; $HelpKey = ''; continue }

        $window = $windows[$index]
        [void][HelpCaptureNative]::SetForegroundWindow($window.Handle)
        Start-Sleep -Milliseconds 250
        if ([HelpCaptureNative]::GetForegroundWindow() -ne $window.Handle) {
            Write-Warning 'Windows refused SetForegroundWindow; selected HWND is still captured with PrintWindow, but desktop/session policy may block screen fallback.'
        }
        $fileName = $HelpKey + '.png'
        $imagePath = Join-Path $OutDir $fileName
        $capture = Save-WindowPng -Handle $window.Handle -Path $imagePath
        $helpAssetsDirectory = Join-Path (Split-Path -Parent $ExePath) 'HelpAssets'
        if (-not (Test-Path -LiteralPath $helpAssetsDirectory)) { New-Item -ItemType Directory -Path $helpAssetsDirectory -Force | Out-Null }
        Copy-Item -LiteralPath $imagePath -Destination (Join-Path $helpAssetsDirectory $fileName) -Force

        $manifestDir = Split-Path -Parent $ManifestPath
        if (-not (Test-Path -LiteralPath $manifestDir)) { New-Item -ItemType Directory -Path $manifestDir -Force | Out-Null }
        $manifest = @{}
        if (Test-Path -LiteralPath $ManifestPath) {
            try {
                $manifestObject = Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($property in $manifestObject.PSObject.Properties) { $manifest[$property.Name] = $property.Value }
            }
            catch { throw "Cannot read image manifest '$ManifestPath': $($_.Exception.Message)" }
        }
        $manifest[$HelpKey] = [ordered]@{
            file = $fileName
            captureKind = 'Interactive PCTP Help HWND'
            windowTitle = $window.Title
            hwnd = $window.Handle.ToInt64()
            width = $capture.Width
            height = $capture.Height
            dpi = $capture.Dpi
            capturedAt = (Get-Date).ToString('o')
        }
        if ($manifest.ContainsKey('skipped')) {
            $manifest.skipped = @($manifest.skipped | Where-Object { $_.helpKey -ne $HelpKey })
        }
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ManifestPath -Encoding UTF8
Write-Host ("Saved {0} ({1}x{2}, DPI {3}); manifest updated: {4}" -f $imagePath, $capture.Width, $capture.Height, $capture.Dpi, $ManifestPath)
        $HelpKey = ''
    } while ($true)
} finally {
    if (-not $process.HasExited) { Write-Host "Leaving app PID $($process.Id) open for review." }
}
