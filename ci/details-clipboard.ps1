$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'This test changes clipboard contents, so it is restricted to a disposable GitHub-hosted Windows runner'
}
[void](New-Item -ItemType Directory -Path clipboard-results -Force)
$exe = (Resolve-Path -LiteralPath dist/smoke/Zigtask.exe).Path

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class ZigtaskClipboardProbe {
    const uint Flags = 0x0003; // SMTO_BLOCK | SMTO_ABORTIFHUNG
    const uint Timeout = 1500;

    [DllImport("user32.dll")]
    public static extern IntPtr GetDlgItem(IntPtr parent, int id);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")]
    private static extern IntPtr GetWindow(IntPtr window, uint relation);
    private delegate bool WindowVisitor(IntPtr window, IntPtr param);
    [DllImport("user32.dll")]
    private static extern bool EnumWindows(WindowVisitor callback, IntPtr param);
    [DllImport("user32.dll", EntryPoint="PostMessageW", ExactSpelling=true)]
    private static extern bool Post(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", ExactSpelling=true)]
    private static extern IntPtr Number(IntPtr window, uint message, IntPtr wParam, IntPtr lParam,
        uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", ExactSpelling=true, CharSet=CharSet.Unicode)]
    private static extern IntPtr TextIn(IntPtr window, uint message, IntPtr wParam, string text,
        uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", ExactSpelling=true, CharSet=CharSet.Unicode)]
    private static extern IntPtr TextOut(IntPtr window, uint message, IntPtr wParam, StringBuilder text,
        uint flags, uint timeout, out IntPtr result);

    public static bool Owned(IntPtr window, uint pid) {
        uint actual;
        return window != IntPtr.Zero && GetWindowThreadProcessId(window, out actual) != 0 && actual == pid;
    }

    public static long ListCount(IntPtr list, uint pid) {
        IntPtr n;
        return Owned(list, pid) && Number(list, 0x1004, IntPtr.Zero, IntPtr.Zero, Flags, Timeout, out n) != IntPtr.Zero
            ? n.ToInt64() : -1;
    }

    public static bool Filter(IntPtr edit, uint pid, string query) {
        IntPtr n;
        return Owned(edit, pid) && TextIn(edit, 0x000c, IntPtr.Zero, query, Flags, Timeout, out n) != IntPtr.Zero
            && n != IntPtr.Zero;
    }

    public static bool SelectFirst(IntPtr list, uint pid) {
        IntPtr n;
        if (!Owned(list, pid) || !Post(list, 0x0100, new IntPtr(0x24), new IntPtr(1)))
            return false;
        return Number(list, 0x100c, new IntPtr(-1), new IntPtr(2), Flags, Timeout, out n) != IntPtr.Zero
            && n == IntPtr.Zero;
    }

    public static IntPtr DetailsOf(IntPtr owner, uint pid) {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr window, IntPtr ignored) {
            if (Owned(window, pid) && GetWindow(window, 4) == owner &&
                GetDlgItem(window, 1001) != IntPtr.Zero && GetDlgItem(window, 1002) != IntPtr.Zero) {
                found = window;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static bool OpenDetails(IntPtr main, IntPtr button, uint pid, int buttonId) {
        return Owned(main, pid) && Owned(button, pid) && Post(main, 0x0111, new IntPtr(buttonId), button);
    }

    public static string ReadDetails(IntPtr dialog, uint pid) {
        IntPtr edit = GetDlgItem(dialog, 1001);
        if (!Owned(edit, pid)) return null;
        var buffer = new StringBuilder(65536);
        IntPtr n;
        return TextOut(edit, 0x000d, new IntPtr(buffer.Capacity), buffer, Flags, Timeout, out n) != IntPtr.Zero
            && n.ToInt64() > 0 ? buffer.ToString() : null;
    }

    public static bool Copy(IntPtr dialog, uint pid) {
        IntPtr button = GetDlgItem(dialog, 1002);
        return Owned(button, pid) && Post(button, 0x00f5, IntPtr.Zero, IntPtr.Zero);
    }

    public static void Close(IntPtr dialog, uint pid) {
        if (Owned(dialog, pid)) Post(dialog, 0x0010, IntPtr.Zero, IntPtr.Zero);
    }
}
'@

$sentinel = 'Zigtask-disposable-CI-' + [Guid]::NewGuid().ToString('N')
$owned = $null
$modal = [IntPtr]::Zero
$process = 0
$result = [ordered]@{
    commit = $env:GITHUB_SHA
    candidate_sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $exe).Hash.ToLowerInvariant()
    unchanged_on_open = $false
    exact_explicit_copy = $false
    unchanged_on_close = $false
    text_units = 0
    errors = @()
}
function Normalize-ClipboardText([string]$value) {
    if ($null -eq $value) { return '' }
    return $value.Replace("`r`n", "`n")
}

try {
    Set-Clipboard -Value $sentinel
    if ((Get-Clipboard -Raw) -cne $sentinel) { throw 'Runner clipboard did not echo the harmless fixture value' }
    $owned = Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) -PassThru
    [void]$owned.SafeHandle
    $process = [uint32]$owned.Id
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $list = [IntPtr]::Zero
    do {
        Start-Sleep -Milliseconds 40
        $owned.Refresh()
        if ($owned.HasExited) { throw 'Owned app closed before its process window was ready' }
        $main = $owned.MainWindowHandle
        if ([ZigtaskClipboardProbe]::Owned($main, $process)) {
            $list = [ZigtaskClipboardProbe]::GetDlgItem($main, 101)
            if ([ZigtaskClipboardProbe]::ListCount($list, $process) -gt 0) { break }
        }
    } while ($clock.ElapsedMilliseconds -lt 12000)
    if ([ZigtaskClipboardProbe]::ListCount($list, $process) -le 0) { throw 'No owned populated process list' }
    $edit = [ZigtaskClipboardProbe]::GetDlgItem($main, 102)
    if (![ZigtaskClipboardProbe]::Filter($edit, $process, [string]$process) -or
        [ZigtaskClipboardProbe]::ListCount($list, $process) -ne 1) { throw 'Could not isolate the owned process row' }
    $clock.Restart()
    while (![ZigtaskClipboardProbe]::SelectFirst($list, $process) -and $clock.ElapsedMilliseconds -lt 1500) {
        Start-Sleep -Milliseconds 30
    }
    $buttonId = 103
    if (![ZigtaskClipboardProbe]::OpenDetails($main, [ZigtaskClipboardProbe]::GetDlgItem($main, $buttonId), $process, $buttonId)) {
        throw 'Could not request Details from the owned process'
    }
    $clock.Restart()
    do {
        Start-Sleep -Milliseconds 25
        $modal = [ZigtaskClipboardProbe]::DetailsOf($main, $process)
    } while ($modal -eq [IntPtr]::Zero -and $clock.ElapsedMilliseconds -lt 3000)
    $details = [ZigtaskClipboardProbe]::ReadDetails($modal, $process)
    if (!$details -or !$details.Contains("PID  $process")) { throw 'Own process details did not appear in the actual viewer' }
    $result.text_units = $details.Length
    $result.unchanged_on_open = (Get-Clipboard -Raw) -ceq $sentinel
    if (![ZigtaskClipboardProbe]::Copy($modal, $process)) { throw 'Could not request explicit Copy all in owned viewer' }
    $canonical = Normalize-ClipboardText $details
    $clock.Restart()
    do {
        Start-Sleep -Milliseconds 25
        $result.exact_explicit_copy = (Normalize-ClipboardText (Get-Clipboard -Raw)) -ceq $canonical
    } while (!$result.exact_explicit_copy -and $clock.ElapsedMilliseconds -lt 3000)
    [ZigtaskClipboardProbe]::Close($modal, $process)
    $clock.Restart()
    while ([ZigtaskClipboardProbe]::Owned($modal, $process) -and $clock.ElapsedMilliseconds -lt 2000) {
        Start-Sleep -Milliseconds 25
    }
    $result.unchanged_on_close = ![ZigtaskClipboardProbe]::Owned($modal, $process) -and
        ((Normalize-ClipboardText (Get-Clipboard -Raw)) -ceq $canonical)
} catch {
    $result.errors += $_.Exception.Message
} finally {
    try {
        [ZigtaskClipboardProbe]::Close($modal, $process)
        if ($owned -and !$owned.HasExited) {
            [void]$owned.CloseMainWindow()
            if (!$owned.WaitForExit(2000)) { $owned.Kill(); [void]$owned.WaitForExit(2000) }
        }
    } catch {
        $result.errors += "Owned fixture cleanup: $($_.Exception.Message)"
    } finally {
        if ($owned) { $owned.Dispose() }
    }
    try { Set-Clipboard -Value $sentinel } catch {
        $result.errors += "Disposable clipboard cleanup: $($_.Exception.Message)"
    }
    $result | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath clipboard-results/summary.json -Encoding utf8
}
Get-Content -LiteralPath clipboard-results/summary.json
if ($result.errors.Count -or !$result.unchanged_on_open -or !$result.exact_explicit_copy -or !$result.unchanged_on_close) {
    throw 'The isolated native clipboard acceptance checks did not all pass'
}
