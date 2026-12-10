$ErrorActionPreference = 'Stop'
[void](New-Item -ItemType Directory -Path filter-results -Force)
$exe = (Resolve-Path -LiteralPath dist/smoke/Zigtask.exe).Path

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class ZigtaskFilterProbe {
    const uint WM_SETTEXT = 0x000c;
    const uint LVM_GETITEMCOUNT = 0x1004;
    const uint TimeoutFlags = 0x0003; // SMTO_BLOCK | SMTO_ABORTIFHUNG
    const uint TimeoutMs = 1500;

    [DllImport("user32.dll")]
    public static extern IntPtr GetDlgItem(IntPtr parent, int id);
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);

    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", CharSet=CharSet.Unicode, ExactSpelling=true)]
    private static extern IntPtr SetText(IntPtr window, uint message, UIntPtr wParam,
        [MarshalAs(UnmanagedType.LPWStr)] string text, uint flags, uint timeout, out UIntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW", ExactSpelling=true)]
    private static extern IntPtr GetNumber(IntPtr window, uint message, UIntPtr wParam,
        IntPtr lParam, uint flags, uint timeout, out UIntPtr result);

    public static bool OwnedBy(IntPtr window, uint pid) {
        return window != IntPtr.Zero && GetWindowThreadProcessId(window, out uint actual) != 0 && actual == pid;
    }
    public static long Count(IntPtr list, uint pid) {
        if (!OwnedBy(list, pid)) return -1;
        return GetNumber(list, LVM_GETITEMCOUNT, UIntPtr.Zero, IntPtr.Zero, TimeoutFlags, TimeoutMs,
            out UIntPtr n) != IntPtr.Zero ? checked((long)n.ToUInt64()) : -1;
    }
    public static bool Filter(IntPtr edit, uint pid, string text) {
        return OwnedBy(edit, pid) && SetText(edit, WM_SETTEXT, UIntPtr.Zero, text, TimeoutFlags, TimeoutMs,
            out UIntPtr accepted) != IntPtr.Zero && accepted != UIntPtr.Zero;
    }
}
'@

$rows = [System.Collections.Generic.List[object]]::new()
$problems = [System.Collections.Generic.List[string]]::new()
$target = $null
$readyMs = $null
try {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $target = Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) -PassThru
    [void]$target.SafeHandle
    $ownedPid = [uint32]$target.Id
    while ($clock.ElapsedMilliseconds -lt 12000) {
        $target.Refresh()
        if ($target.HasExited) { break }
        $main = $target.MainWindowHandle
        if ([ZigtaskFilterProbe]::OwnedBy($main, $ownedPid)) {
            # These fixture IDs are the product's Processes list and search edit.
            $list = [ZigtaskFilterProbe]::GetDlgItem($main, 101)
            $edit = [ZigtaskFilterProbe]::GetDlgItem($main, 102)
            if ([ZigtaskFilterProbe]::OwnedBy($edit, $ownedPid) -and [ZigtaskFilterProbe]::Count($list, $ownedPid) -gt 0) {
                $readyMs = [Math]::Round($clock.Elapsed.TotalMilliseconds, 2)
                break
            }
        }
        Start-Sleep -Milliseconds 20
    }
    if ($null -eq $readyMs) { throw 'Owned native process window did not produce a nonempty process list' }
    $needle = 'Zigtask-CI-no-match-' + [Guid]::NewGuid().ToString('N')
    foreach ($i in 1..32) {
        foreach ($mode in @('hide_all', 'clear_filter')) {
            $value = if ($mode -eq 'hide_all') { $needle } else { '' }
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $sent = [ZigtaskFilterProbe]::Filter($edit, $ownedPid, $value)
            $sw.Stop()
            $visible = [ZigtaskFilterProbe]::Count($list, $ownedPid)
            $expected = if ($mode -eq 'hide_all') { $visible -eq 0 } else { $visible -gt 0 }
            $good = $sent -and $expected
            if ($i -gt 2) {
                $rows.Add([pscustomobject]@{
                    mode = $mode
                    iteration = $i - 2
                    status = if ($good) { 'ok' } else { 'unexpected_control_result' }
                    rows_after = $visible
                    microseconds = [long][Math]::Round($sw.Elapsed.TotalMilliseconds * 1000)
                })
            }
        }
        Start-Sleep -Milliseconds 75
    }
} catch {
    $problems.Add($_.Exception.Message)
} finally {
    if ($target) {
        try {
            $target.Refresh()
            if (!$target.HasExited) {
                [void]$target.CloseMainWindow()
                if (!$target.WaitForExit(2000)) { $target.Kill(); [void]$target.WaitForExit(2000) }
            }
        } catch {
            $problems.Add("Owned fixture cleanup: $($_.Exception.Message)")
        } finally { $target.Dispose() }
    }
}
$rows.ToArray() | Export-Csv -LiteralPath filter-results/raw.csv -NoTypeInformation -Encoding utf8
$summaries = @(foreach ($mode in @('hide_all', 'clear_filter')) {
    $active = @($rows | Where-Object mode -EQ $mode)
    $valid = @($active | Where-Object { $_.status -eq 'ok' -and $_.microseconds -gt 0 })
    if ($valid.Count -ne 30 -or ($valid.iteration -join ',') -ne ((1..30) -join ',')) {
        $problems.Add("$mode did not produce 30 successful ordered observations")
    }
    if ($valid.Count -gt 0) {
        $t = @($valid.microseconds | Sort-Object)
        $mid = [int][Math]::Floor($t.Count / 2)
        $median = if ($t.Count % 2 -eq 0) { ($t[$mid - 1] + $t[$mid]) / 2.0 } else { $t[$mid] }
        [ordered]@{
            mode = $mode
            count = $valid.Count
            median_us = $median
            p95_us = $t[[int][Math]::Ceiling($t.Count * 0.95) - 1]
            max_us = $t[-1]
        }
    }
})
[ordered]@{
    commit = $env:GITHUB_SHA
    candidate = (Get-FileHash -Algorithm SHA256 -LiteralPath $exe).Hash.ToLowerInvariant()
    scope = 'native search WM_SETTEXT return; postcondition checked independently'
    startup_first_rows_ms = $readyMs
    startup_poll_interval_ms = 20
    warmed_pairs = 2
    measured_pairs = 30
    cases = $summaries
    errors = $problems.ToArray()
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath filter-results/summary.json -Encoding utf8
Get-Content -LiteralPath filter-results/summary.json
if ($problems.Count) { throw ($problems -join '; ') }
