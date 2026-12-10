$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
[void] (New-Item -ItemType Directory -Path sort-results -Force)
& zig build snapshot-sort-probe -Doptimize=ReleaseSmall --prefix zig-out/probe
if ($LASTEXITCODE -ne 0) { throw 'Could not build the paired snapshot probe' }
$exe = 'zig-out/probe/bin/SnapshotSortProbe.exe'
& $exe > sort-results/raw.csv
$probeExit = $LASTEXITCODE
$rows = @(Import-Csv -LiteralPath sort-results/raw.csv)
$valid = @($rows | Where-Object { [long]$_.baseline_us -gt 0 -and [long]$_.compact_us -gt 0 })
$matching = @($valid | Where-Object same_inventory -EQ '1')
function Report($values) {
    $times = @($values | Sort-Object)
    if ($times.Count -eq 0) { return $null }
    $middle = [int][Math]::Floor($times.Count / 2)
    $median = if ($times.Count % 2 -eq 0) { ($times[$middle - 1] + $times[$middle]) / 2.0 } else { $times[$middle] }
    return [ordered]@{ median_us = $median; p95_us = $times[[int][Math]::Ceiling($times.Count * 0.95) - 1] }
}
function Measure-PairedCase($pairs) {
    return [ordered]@{
        count = $pairs.Count
        baseline = Report @($pairs | ForEach-Object { [long]$_.baseline_us })
        compact = Report @($pairs | ForEach-Object { [long]$_.compact_us })
        paired_baseline_minus_compact = Report @($pairs | ForEach-Object { [long]$_.baseline_us - [long]$_.compact_us })
    }
}
$changes = @($valid | ForEach-Object { [int]$_.baseline_rows; [int]$_.compact_rows }) | Measure-Object -Minimum -Maximum
[ordered]@{
    commit = $env:GITHUB_SHA
    executable = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
    os = [Environment]::OSVersion.Version.ToString()
    logical_processors = [Environment]::ProcessorCount
    interval_ms = 250
    warmup_pairs = 4
    observed_rows_min = $changes.Minimum
    observed_rows_max = $changes.Maximum
    alternating_first = @($rows | Group-Object first | ForEach-Object { [ordered]@{ mode = $_.Name; count = $_.Count } })
    all_valid = Measure-PairedCase $valid
    same_inventory_only = Measure-PairedCase $matching
    excludes = 'Device samplers, UI, runner setup, other tools'
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath sort-results/summary.json -Encoding utf8
Get-Content -LiteralPath sort-results/summary.json
if ($probeExit -ne 0 -or $valid.Count -ne 32 -or ($rows.pair -join ',') -ne ((1..32) -join ',') -or
    @($rows | Where-Object first -EQ baseline).Count -ne 16 -or @($rows | Where-Object first -EQ compact).Count -ne 16) {
    throw 'Invalid paired sampler observations'
}
