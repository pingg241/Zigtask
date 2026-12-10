$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
[void] (New-Item -ItemType Directory -Path sampling-results -Force)
& zig build sampling-probe -Doptimize=ReleaseSmall --prefix zig-out/probe
if ($LASTEXITCODE -ne 0) { throw 'Could not build the standalone sampling probe' }
& .\zig-out\probe\bin\SamplingProbe.exe > sampling-results/raw.csv
$probeExit = $LASTEXITCODE
$rows = @(Import-Csv -LiteralPath sampling-results/raw.csv)
$problems = @()
if ($probeExit -ne 0) { $problems += "Native probe exited with code $probeExit" }
if ($rows.Count -ne 60) { $problems += "Expected 60 total observations, got $($rows.Count)" }
$summaries = @(foreach ($mode in @('processes', 'process_session_ids')) {
    $case = @($rows | Where-Object mode -EQ $mode)
    $sequence = @($case | ForEach-Object { [int]$_.iteration })
    $valid = @($case | Where-Object { $_.status -eq 'ok' -and [int]$_.processes -gt 0 -and [long]$_.microseconds -gt 0 })
    if ($case.Count -ne 30 -or $valid.Count -ne 30 -or ($sequence -join ',') -ne ((1..30) -join ',')) {
        $problems += "$mode has incomplete or invalid observations ($($valid.Count)/30)"
    }
    if ($valid.Count -gt 0) {
        $times = @($valid | ForEach-Object { [long]$_.microseconds } | Sort-Object)
        $counts = $valid | Measure-Object -Property processes -Minimum -Maximum
        $middle = [int][Math]::Floor($times.Count / 2)
        $median = if ($times.Count % 2 -eq 0) { ($times[$middle - 1] + $times[$middle]) / 2.0 } else { $times[$middle] }
        [ordered]@{
            mode = $mode
            count = $valid.Count
            processes_min = [int]$counts.Minimum
            processes_max = [int]$counts.Maximum
            median_us = $median
            p95_us = $times[[int][Math]::Ceiling($times.Count * 0.95) - 1]
            max_us = $times[-1]
        }
    }
})
[ordered]@{
    commit = $env:GITHUB_SHA
    backend = 'Snapshot.collect (process sampler only)'
    sample_interval_ms = 500
    warmup_per_mode = 3
    logical_processors = [Environment]::ProcessorCount
    os_version = [Environment]::OSVersion.Version.ToString()
    candidate = (Get-FileHash -Algorithm SHA256 -LiteralPath zig-out/probe/bin/SamplingProbe.exe).Hash.ToLowerInvariant()
    cases = $summaries
    errors = $problems
} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath sampling-results/summary.json -Encoding utf8
Get-Content -LiteralPath sampling-results/summary.json
if ($problems.Count) { throw ($problems -join '; ') }
