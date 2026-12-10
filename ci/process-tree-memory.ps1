# This observes local process identities; it does not launch or stop anything.
function Get-ObservedDescendants([array] $Rows, [int] $RootPid, [datetime] $BornUtc) {
    $byParent = @{}
    $root = $null
    foreach ($node in $Rows) {
        if ([int]$node.ProcessId -eq $RootPid) { $root = $node }
        $parent = [int]$node.ParentProcessId
        if (-not $byParent.ContainsKey($parent)) {
            $byParent[$parent] = [System.Collections.Generic.List[object]]::new()
        }
        $byParent[$parent].Add($node)
    }
    if (-not $root -or -not $root.CreationDate -or [Math]::Abs(($root.CreationDate.ToUniversalTime() - $BornUtc).Ticks) -gt 10) {
        return
    }
    $queue = [System.Collections.Generic.Queue[object]]::new()
    $seen = [System.Collections.Generic.HashSet[int]]::new()
    $queue.Enqueue($root)
    [void]$seen.Add($RootPid)
    while ($queue.Count) {
        $parent = $queue.Dequeue()
        $parentId = [int]$parent.ProcessId
        $parent
        foreach ($child in $byParent[$parentId]) {
            # Check the recorded parent still predates the child; stale parent PIDs
            # may now name an unrelated process.
            if ($child.CreationDate -and $child.CreationDate.ToUniversalTime() -lt $parent.CreationDate.ToUniversalTime()) { continue }
            if (-not $seen.Add([int]$child.ProcessId)) { continue }
            if ($child.CreationDate) { $queue.Enqueue($child) }
            else { $child } # Missing identity means the final total must be partial/unknown.
        }
    }
}

# WebView2 may start through a broker rather than an attributable parent PID.
# Read command lines only for WebView2 processes on an ephemeral test runner,
# and never persist them in the result. Exact per-trial folder association only.
if (-not ('ZtBenchmarkWindowsArgv' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ZtBenchmarkWindowsArgv {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern IntPtr CommandLineToArgvW(string cmd, out int argc);
    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern IntPtr LocalFree(IntPtr ptr);
    public static string[] Parse(string cmd) {
        if (String.IsNullOrEmpty(cmd)) return Array.Empty<string>();
        IntPtr ptr = CommandLineToArgvW(cmd, out int count);
        if (ptr == IntPtr.Zero) return Array.Empty<string>();
        try {
            var args = new string[count];
            for (int i = 0; i < count; ++i)
                args[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(ptr, i * IntPtr.Size));
            return args;
        } finally { LocalFree(ptr); }
    }
}
'@
}

function Test-WebViewProfile([string] $CommandLine, [string] $ExpectedProfile) {
    if ([string]::IsNullOrEmpty($ExpectedProfile)) { return $false }
    $key = '--user-data-dir='
    $expected = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($ExpectedProfile))
    $webview = Join-Path $expected 'EBWebView'
    foreach ($arg in [ZtBenchmarkWindowsArgv]::Parse($CommandLine)) {
        if (-not $arg -or -not $arg.StartsWith($key, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $value = $arg.Substring($key.Length)
        if (-not [IO.Path]::IsPathFullyQualified($value)) { continue }
        try {
            $normalized = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($value))
            if ([string]::Equals($normalized, $expected, [StringComparison]::OrdinalIgnoreCase) -or
                [string]::Equals($normalized, $webview, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        } catch { }
    }
    return $false
}

function Measure-ObservedTreePrivateBytes([Diagnostics.Process] $Root, [string] $Profile) {
    $summary = [ordered]@{
        scope = 'Point-in-time sum of private bytes over observed ancestry and exactly matched WebView2 profile; not shared working set.'
        outcome = 'unavailable'
        observed = 0
        ancestry_observed = 0
        profile_observed = $null
        profile_only = 0
        readable = 0
        private_bytes = $null
    }
    try {
        if ($Root.HasExited) { return [pscustomobject]$summary }
        $bornUtc = $Root.StartTime.ToUniversalTime()
        $list = Get-CimInstance -Query 'SELECT ProcessId,ParentProcessId,CreationDate FROM Win32_Process' -OperationTimeoutSec 8
        $members = @{}
        foreach ($entry in @(Get-ObservedDescendants $list $Root.Id $bornUtc)) {
            $members[[int]$entry.ProcessId] = $entry
        }
        $summary.ancestry_observed = $members.Count
        if (-not $members.Count) { return [pscustomobject]$summary }
        try {
            $webViews = Get-CimInstance -Query "SELECT ProcessId,ParentProcessId,CreationDate,CommandLine FROM Win32_Process WHERE Name='msedgewebview2.exe'" -OperationTimeoutSec 8
            $summary.profile_observed = 0
            foreach ($entry in $webViews) {
                if (-not (Test-WebViewProfile $entry.CommandLine $Profile)) { continue }
                if ($entry.CreationDate -and $entry.CreationDate.ToUniversalTime() -lt $bornUtc) { continue }
                $summary.profile_observed++
                $pidNumber = [int]$entry.ProcessId
                if (-not $members.ContainsKey($pidNumber)) {
                    $members[$pidNumber] = $entry
                    $summary.profile_only++
                }
            }
        } catch { $summary.profile_observed = $null }
        $summary.observed = $members.Count
        [uint64]$total = 0
        foreach ($entry in $members.Values) {
            if (-not $entry.CreationDate) { continue }
            $p = $null
            try {
                $p = [Diagnostics.Process]::GetProcessById([int]$entry.ProcessId)
                $expected = $entry.CreationDate.ToUniversalTime()
                if ([Math]::Abs(($p.StartTime.ToUniversalTime() - $expected).Ticks) -gt 10) { continue }
                [uint64]$bytes = $p.PrivateMemorySize64
                if ($p.HasExited) { continue }
                $total += $bytes
                $summary.readable++
            } catch {
                # Vanished or access denied. Do not present a partial total.
            } finally {
                if ($p) { $p.Dispose() }
            }
        }
        if ($summary.readable -eq $summary.observed -and -not $Root.HasExited) {
            $summary.private_bytes = $total
            $summary.outcome = 'sampled'
        } else {
            $summary.outcome = 'incomplete'
        }
    } catch { Write-Warning 'Hosted process-tree memory observation unavailable.' }
    return [pscustomobject]$summary
}
