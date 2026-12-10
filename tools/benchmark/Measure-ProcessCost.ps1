param(
    [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $TargetPid,
    [Parameter(Mandatory)] [string] $OutputPrefix,
    [Parameter(Mandatory)] [string] $Label,
    [ValidateRange(0, 600)] [int] $WarmupSeconds = 60,
    [ValidateRange(2, 3600)] [int] $DurationSeconds = 300,
    [ValidateRange(250, 10000)] [int] $IntervalMs = 1000
)
$ErrorActionPreference = 'Stop'
$csv = "$OutputPrefix.csv"
$metadata = "$OutputPrefix.meta.json"
if ((Test-Path -LiteralPath $csv) -or (Test-Path -LiteralPath $metadata)) {
    throw 'Output exists; choose a new prefix for each run.'
}

function Observe {
    $proc = Get-Process -Id $TargetPid
    try {
        [pscustomobject] @{
            start = $proc.StartTime.ToUniversalTime().Ticks
            cpu_ms = $proc.TotalProcessorTime.TotalMilliseconds
            working_set = $proc.WorkingSet64
            private_bytes = $proc.PrivateMemorySize64
            handles = $proc.HandleCount
        }
    } finally { $proc.Dispose() }
}

$os = Get-CimInstance Win32_OperatingSystem
$hostInfo = Get-CimInstance Win32_ComputerSystem
$cores = [int]$hostInfo.NumberOfLogicalProcessors
if ($cores -le 0) { throw 'Cannot identify system-wide logical processor count.' }
$initial = Observe
$processesBefore = @(Get-Process).Count
if ($WarmupSeconds) { Start-Sleep -Seconds $WarmupSeconds }
$clock = [Diagnostics.Stopwatch]::StartNew()
$observations = [System.Collections.Generic.List[object]]::new()
$previous = Observe
$previousTime = $clock.Elapsed.TotalMilliseconds
if ($previous.start -ne $initial.start) { throw 'Target process identity changed during warm-up.' }
$limit = $DurationSeconds * 1000
$culture = [Globalization.CultureInfo]::InvariantCulture

for ($deadline = $IntervalMs; $deadline -le $limit; ) {
    $remaining = $deadline - $clock.Elapsed.TotalMilliseconds
    if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($remaining)) }
    $current = Observe
    $now = $clock.Elapsed.TotalMilliseconds
    if ($current.start -ne $previous.start) { throw 'Target process exited or PID was reused.' }
    $elapsed = $now - $previousTime
    $cpuDelta = $current.cpu_ms - $previous.cpu_ms
    if ($elapsed -le 0 -or $cpuDelta -lt 0) { throw 'Counter timestamp or CPU time moved backward.' }
    $observations.Add([pscustomobject]@{
        elapsed_ms = [Math]::Round($now, 3).ToString($culture)
        interval_ms = [Math]::Round($elapsed, 3).ToString($culture)
        machine_cpu_pct = [Math]::Round($cpuDelta * 100 / ($elapsed * $cores), 6).ToString($culture)
        working_set_bytes = $current.working_set
        private_bytes = $current.private_bytes
        handles = $current.handles
    })
    $previous = $current
    $previousTime = $now
    # Anchor to planned times without creating catch-up bursts after a delay.
    $deadline = [Math]::Max($deadline + $IntervalMs, ([Math]::Floor($now / $IntervalMs) + 1) * $IntervalMs)
}
if ($observations.Count -lt 2) { throw 'Need two or more samples. Increase the duration.' }

[ordered]@{
    label = $Label
    utc = [DateTime]::UtcNow.ToString('o')
    os_build = $os.BuildNumber
    os_version = $os.Version
    logical_processors = $cores
    warmup_s = $WarmupSeconds
    duration_s = $DurationSeconds
    interval_ms = $IntervalMs
    total_processes_before = $processesBefore
    total_processes_after = @(Get-Process).Count
    samples = $observations.Count
} | ConvertTo-Json | Set-Content -LiteralPath $metadata -Encoding UTF8
$observations | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
