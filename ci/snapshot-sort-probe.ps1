$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
[void] (New-Item -ItemType Directory -Path sort-results -Force)
& zig build snapshot-sort-probe -Doptimize=ReleaseSmall --prefix zig-out/probe
if ($LASTEXITCODE -ne 0) { throw 'Could not build the paired snapshot probe' }
$exe = 'zig-out/probe/bin/SnapshotSortProbe.exe'
& $exe > sort-results/raw.csv
$probeExit = $LASTEXITCODE
try {
    $env:ZT_EXACT_SORT_INPUT = '1'
    & $exe > sort-results/exact-sort.csv
    $sortExit = $LASTEXITCODE
} finally {
    Remove-Item Env:ZT_EXACT_SORT_INPUT -ErrorAction SilentlyContinue
}
$rows = @(Import-Csv -LiteralPath sort-results/raw.csv)
$valid = @($rows | Where-Object { [long]$_.baseline_us -gt 0 -and [long]$_.compact_us -gt 0 })
$matching = @($valid | Where-Object same_observed -EQ '1')
$identityVerified = @($matching | Where-Object unknown_births -EQ '0')
$sort = @(Import-Csv -LiteralPath sort-results/exact-sort.csv)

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
$sortCases = @(foreach ($shape in @('pid_ordered','partly_shuffled','fully_shuffled')) {
    $cases = @($sort | Where-Object shape -EQ $shape)
    $validTimes = @($cases | Where-Object { [long]$_.baseline_ns -gt 0 -and [long]$_.compact_ns -gt 0 })
    [ordered]@{
        shape = $shape
        count = $validTimes.Count
        rows = $cases[0].rows
        baseline_sort_ns = Report @($validTimes | ForEach-Object { [long]$_.baseline_ns })
        compact_sort_ns = Report @($validTimes | ForEach-Object { [long]$_.compact_ns })
        compact_wins = @($validTimes | Where-Object { [long]$_.compact_ns -lt [long]$_.baseline_ns }).Count
        baseline_first = @($cases | Where-Object first -EQ 'baseline').Count
        sequential = ($cases.pair -join ',') -eq ((1..40) -join ',')
    }
})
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
    baseline_first_only = Measure-PairedCase @($valid | Where-Object first -EQ 'baseline')
    compact_first_only = Measure-PairedCase @($valid | Where-Object first -EQ 'compact')
    same_observed_rows = Measure-PairedCase $matching
    fully_verified_identity_rows = Measure-PairedCase $identityVerified
    unverified_births_in_matching = @($matching | ForEach-Object { [int]$_.unknown_births } | Sort-Object -Unique)
    exact_sort = $sortCases
    excludes = 'Device samplers, UI, runner setup, other tools'
} | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath sort-results/summary.json -Encoding utf8
Get-Content -LiteralPath sort-results/summary.json
if ($probeExit -ne 0 -or $valid.Count -ne 32 -or ($rows.pair -join ',') -ne ((1..32) -join ',') -or
    @($rows | Where-Object first -EQ baseline).Count -ne 16 -or @($rows | Where-Object first -EQ compact).Count -ne 16) {
    throw 'Invalid paired sampler observations'
}
if ($sortExit -ne 0 -or $sort.Count -ne 120 -or
    @($sortCases | Where-Object { $_.count -ne 40 -or $_.baseline_first -ne 20 -or !$_.sequential }).Count -gt 0) {
    throw 'Invalid exact-input paired sort observations'
}
