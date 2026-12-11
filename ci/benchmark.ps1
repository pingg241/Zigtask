param([switch] $ExplicitSet)
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ("zigtask-bench-" + [Guid]::NewGuid().ToString('N'))
[void] (New-Item -Path $root -ItemType Directory)
try {
    if ($ExplicitSet) {
        $worker = $null
        try {
            $exe = Join-Path $PSHOME 'pwsh.exe'
            $worker = Start-Process -FilePath $exe -ArgumentList @('-NoLogo', '-NoProfile', '-Command', 'Start-Sleep -Seconds 20') -WindowStyle Hidden -PassThru
            $setPrefix = Join-Path $root 'set'
            ./tools/benchmark/Measure-ProcessCost.ps1 -TargetPid $PID -ProcessSet -AdditionalPid $worker.Id -OutputPrefix $setPrefix -Label 'Hosted owned process set' -WarmupSeconds 0 -DurationSeconds 2 -IntervalMs 500 -RecordImageSha
            $set = Get-Content -LiteralPath "$setPrefix.meta.json" -Raw | ConvertFrom-Json
            $expected = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($set.metric_scope -ne 'explicit-process-set' -or $set.helper_count -ne 1 -or
                @($set.helper_image_sha256).Count -ne 1 -or $set.helper_image_sha256[0] -ne $expected -or $set.samples -lt 2) {
                throw 'Explicit set did not verify the owned helper identity'
            }
            Write-Host 'PASS: explicit set sampled the owned root and helper; not a comparative benchmark'
        } finally {
            if ($null -ne $worker) {
                if (!$worker.HasExited) { $worker.Kill(); $worker.WaitForExit() }
                $worker.Dispose()
            }
        }
        return
    }
    . ./tools/benchmark/WindowEvidence.ps1
    if ($null -ne [ZigtaskBenchmark.WindowProbe]::ReadForeground(0) -or
        $null -ne [ZigtaskBenchmark.WindowProbe]::ReadForeground([uint32]::MaxValue)) {
        throw 'Foreground helper accepted an unidentified root.'
    }
    Write-Host 'PASS: native foreground observer loaded and refused an unidentified root; no focus changed'
    $prefix = Join-Path $root 'self'
    $own = Get-Process -Id $PID
    try { $ownSha = (Get-FileHash -LiteralPath $own.MainModule.FileName -Algorithm SHA256).Hash } finally { $own.Dispose() }
    ./tools/benchmark/Measure-ProcessCost.ps1 -TargetPid $PID -OutputPrefix $prefix -Label 'Hosted collector self-test' -WarmupSeconds 0 -DurationSeconds 2 -IntervalMs 500 -RecordImageSha -ExpectedImageSha $ownSha -RequireSameElevation
    $samples = @(Import-Csv -LiteralPath "$prefix.csv")
    $meta = Get-Content -LiteralPath "$prefix.meta.json" -Raw | ConvertFrom-Json
    if ($samples.Count -lt 2 -or $samples.Count -ne $meta.samples -or $meta.logical_processors -le 0 -or $meta.image_sha256 -notmatch '^[0-9a-f]{64}$') {
        throw 'Benchmark collector returned no usable process samples'
    }
    if ($meta.token_elevated -isnot [bool] -or $meta.image_sha256 -ine $ownSha) {
        throw 'Required image or elevation evidence is missing.'
    }
    Write-Host 'PASS: hosted benchmark collector checked the own image and token elevation'
    $last = -1
    foreach ($point in $samples) {
        $stamp = [double]::Parse($point.elapsed_ms, [Globalization.CultureInfo]::InvariantCulture)
        if ($stamp -le $last -or [int64]$point.working_set_bytes -le 0) { throw 'Benchmark collector produced invalid counters' }
        $last = $stamp
    }
    $summaryJson = & python tools/benchmark/summarize.py "$prefix.csv"
    if ($LASTEXITCODE -ne 0) { throw 'Read-only collector output failed monotonic window validation' }
    $summary = $summaryJson | ConvertFrom-Json
    if ($summary.samples -ne $samples.Count -or $summary.last_elapsed_ms -lt 1800 -or $summary.last_elapsed_ms -gt 3000) {
        throw 'Read-only collector did not cover the intended two-second diagnostic window'
    }
    $warmupStart = [DateTime] $meta.warmup_started_utc
    $sampleStart = [DateTime] $meta.sample_started_utc
    $sampleEnd = [DateTime] $meta.sample_ended_utc
    if ($warmupStart -gt $sampleStart -or $sampleEnd -le $sampleStart -or
        [Math]::Abs(($sampleEnd - $sampleStart).TotalMilliseconds - $summary.last_elapsed_ms) -gt 1000) {
        throw 'Benchmark UTC measurement window did not match the monotonic samples'
    }
    Write-Host 'PASS: UTC benchmark window matched the monotonic collector on Windows'
    Write-Host "PASS: read-only process cost collector ($($samples.Count) samples), elapsed window verified; not a comparison benchmark"

} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
