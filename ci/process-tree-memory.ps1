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

function Measure-ObservedTreePrivateBytes([Diagnostics.Process] $Root) {
    $summary = [ordered]@{
        scope = 'Point-in-time sum of private bytes over observed live ancestry; not shared working set.'
        outcome = 'unavailable'
        observed = 0
        readable = 0
        private_bytes = $null
    }
    try {
        if ($Root.HasExited) { return [pscustomobject]$summary }
        $bornUtc = $Root.StartTime.ToUniversalTime()
        $list = Get-CimInstance -Query 'SELECT ProcessId,ParentProcessId,CreationDate FROM Win32_Process' -OperationTimeoutSec 8
        $members = @(Get-ObservedDescendants $list $Root.Id $bornUtc)
        $summary.observed = $members.Count
        if (-not $members.Count) { return [pscustomobject]$summary }
        [uint64]$total = 0
        foreach ($entry in $members) {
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
