param(
    [Parameter(Mandatory)][string] $Executable,
    [Parameter(Mandatory)][string] $Png
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ZigtaskWindowCapture {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int width, int height, bool repaint);
}
'@

$exe = (Resolve-Path -LiteralPath $Executable).Path
$out = [IO.Path]::GetFullPath($Png)
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($out))
$app = Start-Process -FilePath $exe -PassThru
try {
    $deadline = [DateTime]::UtcNow.AddSeconds(25)
    $hwnd = [IntPtr]::Zero
    do {
        $app.Refresh()
        if ($app.HasExited) { throw 'Zigtask exited before opening a window.' }
        $hwnd = $app.MainWindowHandle
        if ($hwnd -ne [IntPtr]::Zero -and [ZigtaskWindowCapture]::IsWindowVisible($hwnd)) { break }
        Start-Sleep -Milliseconds 200
    } while ([DateTime]::UtcNow -lt $deadline)
    if ($hwnd -eq [IntPtr]::Zero -or -not [ZigtaskWindowCapture]::IsWindowVisible($hwnd)) {
        throw 'No visible Zigtask window appeared.'
    }
    [uint32] $owner = 0
    [void][ZigtaskWindowCapture]::GetWindowThreadProcessId($hwnd, [ref]$owner)
    if ($owner -ne $app.Id) { throw 'The window is not owned by the launched executable.' }
    if (-not [ZigtaskWindowCapture]::MoveWindow($hwnd, 20, 20, 1000, 650, $true)) {
        throw 'Could not size the owned window for capture.'
    }
    Start-Sleep -Seconds 3
    $rect = [ZigtaskWindowCapture+Rect]::new()
    if (-not [ZigtaskWindowCapture]::GetWindowRect($hwnd, [ref]$rect)) { throw 'Could not read window bounds.' }
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    if ($width -lt 450 -or $height -lt 390 -or $width -gt 1920 -or $height -gt 1080) {
        throw "Unexpected window bounds: $width x $height."
    }
    foreach ($flags in @(2, 0)) {
        $bitmap = [Drawing.Bitmap]::new($width, $height, [Drawing.Imaging.PixelFormat]::Format32bppRgb)
        try {
            $graphics = [Drawing.Graphics]::FromImage($bitmap)
            try {
                $dc = $graphics.GetHdc()
                try { $ok = [ZigtaskWindowCapture]::PrintWindow($hwnd, $dc, $flags) }
                finally { $graphics.ReleaseHdc($dc) }
            } finally { $graphics.Dispose() }
            if (-not $ok) { continue }
            $colors = [System.Collections.Generic.HashSet[int]]::new()
            for ($y = 55; $y -lt $height - 15; $y += 3) {
                for ($x = 15; $x -lt $width - 15; $x += 3) {
                    [void]$colors.Add($bitmap.GetPixel($x, $y).ToArgb())
                }
            }
            if ($colors.Count -lt 32) { continue }
            $bitmap.Save($out, [Drawing.Imaging.ImageFormat]::Png)
            Write-Host "Saved native window $width x $height with $($colors.Count) sampled colors."
            break
        } finally { $bitmap.Dispose() }
    }
    if (-not (Test-Path -LiteralPath $out -PathType Leaf)) { throw 'The owned window did not produce a usable image.' }
    if (-not $app.CloseMainWindow() -or -not $app.WaitForExit(10000)) {
        throw 'Zigtask did not close normally after capture.'
    }
} finally {
    if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
    $app.Dispose()
}
