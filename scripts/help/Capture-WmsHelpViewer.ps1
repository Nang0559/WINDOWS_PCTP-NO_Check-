param(
    [string] $PctpDirectory = (Join-Path $PSScriptRoot '..\..\PCTP\bin-helpfinal'),
    [string] $TopicKey = 'MES.ProductionFlow',
    [string] $OutputPath = (Join-Path $PSScriptRoot '..\..\docs\help\assets\help-viewer.png')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class WmsHelpViewerCaptureNative {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint flags);
}
'@

$assemblyPath = Join-Path $PctpDirectory 'PCTP.dll'
if (-not (Test-Path -LiteralPath $assemblyPath)) { throw "Build output not found: $assemblyPath" }
$assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $assemblyPath).Path)
$serviceType = $assembly.GetType('PCTP.Shell.Help.WmsHelpService', $true)
$formType = $assembly.GetType('FormWmsHelp', $true)
$service = [Activator]::CreateInstance($serviceType, $true)
$topic = $serviceType.GetMethod('Get', [Reflection.BindingFlags]'Instance,NonPublic').Invoke($service, @($TopicKey))
$constructor = $formType.GetConstructors([Reflection.BindingFlags]'Instance,NonPublic') | Select-Object -First 1
$form = $constructor.Invoke(@($topic, $service))
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
$form.Width = 1180
$form.Height = 800

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 5000
$timer.Add_Tick({
    $timer.Stop()
    $rect = New-Object WmsHelpViewerCaptureNative+RECT
    if (-not [WmsHelpViewerCaptureNative]::GetWindowRect($form.Handle, [ref]$rect)) { throw 'Could not read Help window bounds.' }
    $bitmap = New-Object System.Drawing.Bitmap(($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top))
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $hdc = $graphics.GetHdc()
    try {
        if (-not [WmsHelpViewerCaptureNative]::PrintWindow($form.Handle, $hdc, 2)) { throw 'PrintWindow failed for WMS Help viewer.' }
    }
    finally { $graphics.ReleaseHdc($hdc) }
    $directory = Split-Path -Parent $OutputPath
    if ($directory) { New-Item -ItemType Directory -Force -Path $directory | Out-Null }
    $bitmap.Save($OutputPath, [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose(); $bitmap.Dispose(); $form.Close()
})
$form.Add_Shown({ $timer.Start() })
[System.Windows.Forms.Application]::Run($form)
Write-Host "Saved $OutputPath (real WmsHelp viewer, topic $TopicKey)."
