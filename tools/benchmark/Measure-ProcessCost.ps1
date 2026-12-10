param(
    [Parameter(Mandatory)] [ValidateRange(1, 2147483647)] [int] $TargetPid,
    [Parameter(Mandatory)] [string] $OutputPrefix,
    [Parameter(Mandatory)] [string] $Label,
    [ValidateRange(0, 600)] [int] $WarmupSeconds = 60,
    [ValidateRange(2, 3600)] [int] $DurationSeconds = 300,
    [ValidateRange(250, 10000)] [int] $IntervalMs = 1000,
    [switch] $RecordImageSha,
    [switch] $ProcessSet,
    [switch] $RequireForeground,
    [switch] $RequireSameElevation,
    [ValidatePattern('^[0-9a-fA-F]{64}$')] [string] $ExpectedImageSha,
    [ValidateRange(1, 2147483647)] [int[]] $AdditionalPid = @()
)
$ErrorActionPreference = 'Stop'
if ($ExpectedImageSha -and !$RecordImageSha) { throw '-ExpectedImageSha requires -RecordImageSha.' }
if (!$ProcessSet -and $AdditionalPid.Count -ne 0) { throw '-AdditionalPid requires -ProcessSet.' }
$targetIds = @($TargetPid) + @($AdditionalPid)
if ($targetIds.Count -gt 16 -or @($targetIds | Sort-Object -Unique).Count -ne $targetIds.Count) {
    throw 'Provide at most 16 distinct selected process IDs including the root.'
}
$csv = "$OutputPrefix.csv"
$metadata = "$OutputPrefix.meta.json"
if ((Test-Path -LiteralPath $csv) -or (Test-Path -LiteralPath $metadata)) {
    throw 'Output exists; choose a new prefix for each run.'
}

$windowBaseline = $null
if ($RequireForeground -or $RequireSameElevation) {
    . (Join-Path $PSScriptRoot 'WindowEvidence.ps1')
}
$observerElevation = $null
if ($RequireSameElevation) {
    $observerElevation = [ZigtaskBenchmark.TokenProbe]::ReadElevation($PID)
    if ($observerElevation -lt 0) { throw 'Observer token elevation could not be read.' }
}
if ($RequireForeground) {
    Write-Host 'Switch to the target window within 15 seconds and leave it in front.'
    for ($attempt = 0; $attempt -le 75; $attempt++) {
        $windowBaseline = [ZigtaskBenchmark.WindowProbe]::ReadForeground($TargetPid)
        if ($null -ne $windowBaseline) { break }
        if ($attempt -lt 75) { Start-Sleep -Milliseconds 200 }
    }
    if ($null -eq $windowBaseline) { throw 'The chosen process did not own the foreground window.' }
}

function Assert-ForegroundWindow {
    if (!$RequireForeground) { return }
    $current = [ZigtaskBenchmark.WindowProbe]::ReadForeground($TargetPid)
    if ($null -eq $current -or $current.Handle -ne $windowBaseline.Handle -or
        $current.Width -ne $windowBaseline.Width -or $current.Height -ne $windowBaseline.Height -or
        $current.Dpi -ne $windowBaseline.Dpi) {
        throw 'The target lost focus, replaced its window or changed client size or reported DPI.'
    }
}

function Assert-Elevation {
    if (!$RequireSameElevation) { return }
    foreach ($id in $targetIds) {
        if ([ZigtaskBenchmark.TokenProbe]::ReadElevation($id) -ne $observerElevation) {
            throw 'A selected process has different or unverified token elevation.'
        }
    }
}

function Observe {
    $procs = @(Get-Process -Id $targetIds)
    try {
        if ($procs.Count -ne $targetIds.Count) { throw 'A selected process could not be read.' }
        $born = [System.Collections.Generic.Dictionary[int,long]]::new()
        $cpu = 0.0
        $working = 0L
        $private = 0L
        $handles = 0L
        foreach ($proc in $procs) {
            $born.Add($proc.Id, $proc.StartTime.ToUniversalTime().Ticks)
            $cpu += $proc.TotalProcessorTime.TotalMilliseconds
            $working += $proc.WorkingSet64
            $private += $proc.PrivateMemorySize64
            $handles += $proc.HandleCount
        }
        [pscustomobject] @{
            born = $born
            cpu_ms = $cpu
            working_set = $working
            private_bytes = $private
            handles = $handles
        }
    } finally { foreach ($proc in $procs) { $proc.Dispose() } }
}

function Assert-SameProcesses($first, $current) {
    foreach ($id in $targetIds) {
        if (!$current.born.ContainsKey($id) -or $first.born[$id] -ne $current.born[$id]) {
            throw 'A selected process exited or its PID was reused.'
        }
    }
}

$os = Get-CimInstance Win32_OperatingSystem
$hostInfo = Get-CimInstance Win32_ComputerSystem
$cores = [int]$hostInfo.NumberOfLogicalProcessors
if ($cores -le 0) { throw 'Cannot identify system-wide logical processor count.' }
function ImageIdentity([int] $id, [long] $expectedStart) {
    $p = Get-Process -Id $id
    try {
        if ($p.StartTime.ToUniversalTime().Ticks -ne $expectedStart) { throw 'Target identity changed before image hashing.' }
        $path = $p.MainModule.FileName
        if ($path -notmatch '^[A-Za-z]:') { throw 'Image hashing requires a readable local executable.' }
        return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    } finally { $p.Dispose() }
}

Assert-Elevation
$initial = Observe
$imageSha = if ($RecordImageSha) { ImageIdentity $TargetPid ($initial.born[$TargetPid]) } else { $null }
if ($ExpectedImageSha -and $imageSha -ine $ExpectedImageSha) {
    throw 'The selected root executable does not match its expected SHA-256.'
}
$helperShaById = @{}
if ($RecordImageSha) {
    foreach ($id in $AdditionalPid) { $helperShaById[$id] = ImageIdentity $id ($initial.born[$id]) }
}
$helperSha = @($helperShaById.Values | Sort-Object)
$processesBefore = @(Get-Process).Count
Assert-ForegroundWindow
$warmupStarted = [DateTime]::UtcNow
if ($WarmupSeconds) { Start-Sleep -Seconds $WarmupSeconds }
Assert-ForegroundWindow
$sampleStarted = [DateTime]::UtcNow
$clock = [Diagnostics.Stopwatch]::StartNew()
$observations = [System.Collections.Generic.List[object]]::new()
$previous = Observe
$previousTime = $clock.Elapsed.TotalMilliseconds
Assert-SameProcesses $initial $previous
$limit = $DurationSeconds * 1000
$culture = [Globalization.CultureInfo]::InvariantCulture

for ($deadline = $IntervalMs; $deadline -le $limit; ) {
    $remaining = $deadline - $clock.Elapsed.TotalMilliseconds
    if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($remaining)) }
    Assert-ForegroundWindow
    $current = Observe
    Assert-ForegroundWindow
    $now = $clock.Elapsed.TotalMilliseconds
    Assert-SameProcesses $initial $current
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
$sampleEnded = [DateTime]::UtcNow
Assert-Elevation
if ($RecordImageSha) {
    if ((ImageIdentity $TargetPid ($initial.born[$TargetPid])) -ne $imageSha) { throw 'The root executable changed during sampling.' }
    foreach ($id in $AdditionalPid) {
        if ((ImageIdentity $id ($initial.born[$id])) -ne $helperShaById[$id]) {
            throw 'A selected helper executable changed during sampling.'
        }
    }
}
if ($observations.Count -lt 2) { throw 'Need two or more samples. Increase the duration.' }

[ordered]@{
    label = $Label
    utc = [DateTime]::UtcNow.ToString('o')
    warmup_started_utc = $warmupStarted.ToString('o')
    sample_started_utc = $sampleStarted.ToString('o')
    sample_ended_utc = $sampleEnded.ToString('o')
    os_build = $os.BuildNumber
    os_version = $os.Version
    logical_processors = $cores
    warmup_s = $WarmupSeconds
    duration_s = $DurationSeconds
    interval_ms = $IntervalMs
    total_processes_before = $processesBefore
    total_processes_after = @(Get-Process).Count
    samples = $observations.Count
    image_sha256 = $imageSha
    metric_scope = if ($ProcessSet) { 'explicit-process-set' } else { 'root' }
    window_evidence = if ($RequireForeground) {
        [ordered]@{ mode = 'foreground-at-samples'; client_width = $windowBaseline.Width
            client_height = $windowBaseline.Height; dpi = $windowBaseline.Dpi }
    } else { $null }
    token_elevated = if ($RequireSameElevation) { $observerElevation -eq 1 } else { $null }
    helper_count = $AdditionalPid.Count
    helper_image_sha256 = $helperSha
} | ConvertTo-Json | Set-Content -LiteralPath $metadata -Encoding UTF8
$observations | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
