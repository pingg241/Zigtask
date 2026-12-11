param(
    [Parameter(Mandatory)] [string] $BaselinePackage,
    [Parameter(Mandatory)] [string] $CandidatePackage
)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Run only on a fresh GitHub-hosted runner.'
}
$report = Join-Path $PWD 'service-memory-pilot'
$work = Join-Path $env:RUNNER_TEMP ('zigtask-service-memory-' + [Guid]::NewGuid().ToString('N'))
[void] (New-Item -ItemType Directory $work, $report)
$version = (Get-Content VERSION -Raw).Trim()
if ($version -cnotmatch '^\d+\.\d+\.\d+$') { throw 'Invalid package version.' }
$filename = "Zigtask-v$version-windows-x64.zip"
$baselineSha = 'b1342b1b462e0649563120930f36f8cd589b095b1d50b5043dbb3e35f7241354'
function Read-Package([string] $dir, [string] $id) {
    $archive = Join-Path $dir $filename
    $manifest = (Get-Content -LiteralPath (Join-Path $dir 'SHA256SUMS.txt') -Raw).Trim()
    $sha = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($manifest -cne "$sha  $filename") { throw "Package checksum mismatch: $id" }
    $target = Join-Path $work $id
    Expand-Archive -LiteralPath $archive -DestinationPath $target
    $image = Join-Path $target 'Zigtask.exe'
    [pscustomobject]@{ Image = $image; Sha = (Get-FileHash -LiteralPath $image -Algorithm SHA256).Hash.ToLowerInvariant() }
}

$packages = @{
    before = Read-Package $BaselinePackage 'before'
    after = Read-Package $CandidatePackage 'after'
}
if ($packages.before.Sha -cne $baselineSha -or $packages.after.Sha -ceq $baselineSha) {
    throw 'Wrong baseline or missing candidate change.'
}
$results = [System.Collections.Generic.List[object]]::new()
$expectedWindow = $null
for ($pair = 1; $pair -le 4; $pair++) {
    $order = if ($pair % 2 -eq 1) { @('before','after') } else { @('after','before') }
    foreach ($id in $order) {
        $process = $null
        $born = $null
        $stage = 'launch isolated instance'
        try {
            $existing = @(Get-Process Zigtask -ErrorAction SilentlyContinue)
            foreach ($instance in $existing) { $instance.Dispose() }
            if ($existing.Count) { throw 'Refusing a pre-existing process.' }
            $process = Start-Process -FilePath $packages[$id].Image -WorkingDirectory $work -PassThru
            $born = $process.StartTime.ToUniversalTime().Ticks
            $stage = 'foreground sampling'
            $prefix = Join-Path $report "$pair-$id"
            ./tools/benchmark/Measure-ProcessCost.ps1 -TargetPid $process.Id -OutputPrefix $prefix -Label "Service buffers A/B $pair $id" -WarmupSeconds 4 -DurationSeconds 6 -IntervalMs 1000 -RecordImageSha -RequireForeground
            $meta = Get-Content -LiteralPath "$prefix.meta.json" -Raw | ConvertFrom-Json
            $w = $meta.window_evidence
            if ($meta.image_sha256 -cne $packages[$id].Sha -or $w.mode -ne 'foreground-at-samples') {
                throw 'Incorrect executable or missing foreground evidence.'
            }
            $frame = "$($w.client_width)x$($w.client_height)@$($w.dpi)"
            if ($null -eq $expectedWindow) { $expectedWindow = $frame }
            if ($frame -cne $expectedWindow) { throw 'Capture window size or DPI changed.' }
            $stage = 'summarize samples'
            $result = & python tools/benchmark/summarize.py "$prefix.csv"
            if ($LASTEXITCODE -ne 0) { throw 'Invalid monotonic samples.' }
            $stats = $result | ConvertFrom-Json
            if ($stats.samples -lt 5) { throw 'Not enough sampled points.' }
            $results.Add([ordered]@{ pair = $pair; variant = $id; status = 'captured'; metrics = $stats.metrics; samples = $stats.samples })
            Write-Host "Owned foreground service-buffer sample captured: pair $pair $id"
        } catch {
            $results.Add([ordered]@{ pair = $pair; variant = $id; status = 'unavailable'; stage = $stage })
            Write-Host "Owned service-buffer sample unavailable: pair $pair $id, $stage"
        } finally {
            if ($null -ne $process) {
                try {
                    if ($null -ne $born -and !$process.HasExited -and $process.StartTime.ToUniversalTime().Ticks -eq $born) {
                        [void] $process.CloseMainWindow()
                        if (!$process.WaitForExit(1500) -and $process.StartTime.ToUniversalTime().Ticks -eq $born) {
                            $process.Kill()
                            [void] $process.WaitForExit(3000)
                        }
                    }
                } catch {
                    Write-Host "Own fixture cleanup not confirmed: pair $pair $id"
                } finally { $process.Dispose() }
            }
        }
    }
}

[ordered]@{
    diagnostic_only = $true
    notice = 'Same Windows VM, same program and foreground geometry, alternating default process-view binaries; not a third-party comparison or physical desktop result.'
    frame = $expectedWindow
    sha256 = [ordered]@{ before = $packages.before.Sha; after = $packages.after.Sha }
    records = $results
} | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $report 'paired.json') -Encoding UTF8
