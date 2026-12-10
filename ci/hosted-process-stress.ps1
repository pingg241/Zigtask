param(
    [Parameter(Mandatory)][string] $Baseline,
    [Parameter(Mandatory)][string] $Candidate,
    [Parameter(Mandatory)][string] $Output
)
$ErrorActionPreference = 'Stop'
$baselineDigest = '43f747c88028fd37a85a832bc82db8c5404825058258bb469c96b41845823ad2'
$root = Join-Path ([IO.Path]::GetTempPath()) ('zigtask-own-ab-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root, $Output)
$records = [System.Collections.Generic.List[object]]::new()
$collector = (Resolve-Path ./tools/benchmark/Measure-ProcessCost.ps1).Path

function Open-Preview([string] $Folder, [string] $LabelName, [string] $Expected) {
    $record = (Get-Content -LiteralPath (Join-Path $Folder 'SHA256SUMS.txt') -Raw).Trim()
    if ($record -notmatch '^(?<hash>[a-fA-F0-9]{64})\s+\*?(?<zip>Zigtask-v[0-9.]+-windows-x64\.zip)$') {
        throw "$LabelName preview checksum format invalid"
    }
    $sha = $Matches.hash
    $zip = Join-Path $Folder $Matches.zip
    if (($Expected -and $sha -ne $Expected) -or
        (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $sha) {
        throw "$LabelName preview checksum differs"
    }
    $folderOut = Join-Path $root $LabelName
    Expand-Archive -LiteralPath $zip -DestinationPath $folderOut
    [pscustomobject]@{ Exe=(Join-Path $folderOut 'Zigtask.exe'); Folder=$folderOut; ZipHash=$sha; Name=$LabelName }
}

function New-TrialStart($Preview) {
    $psi = [Diagnostics.ProcessStartInfo]::new($Preview.Exe)
    $psi.WorkingDirectory = $Preview.Folder
    $psi.UseShellExecute = $false
    $psi.Environment.Clear()
    foreach ($key in @('SystemRoot','WINDIR','PATH','TEMP','TMP','USERPROFILE','APPDATA','LOCALAPPDATA','ProgramData')) {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $psi.Environment[$key] = $value }
    }
    return $psi
}

function Get-LiveWorkers($Workers) {
    return @($Workers | Where-Object { -not $_.HasExited }).Count
}

function Test-Variant($Preview, [int] $Trial, $LoadImage) {
    $r = [ordered]@{ name=$Preview.Name; trial=$Trial; outcome='unavailable'; first_window_ms=$null; zip_sha256=$Preview.ZipHash; workers_before=0; workers_after=0 }
    $child = $null
    $workers = [System.Collections.Generic.List[Diagnostics.Process]]::new()
    try {
        for ($i=0; $i -lt 48; $i++) {
            $fixture = New-TrialStart $LoadImage
            [void]$fixture.ArgumentList.Add('--benchmark-idle')
            $p = [Diagnostics.Process]::Start($fixture)
            if (-not $p) { return [pscustomobject]$r }
            $workers.Add($p)
        }
        $r.workers_before = Get-LiveWorkers $workers
        if ($r.workers_before -ne 48) { return [pscustomobject]$r }
        $psi = New-TrialStart $Preview
        $start = [Diagnostics.Stopwatch]::StartNew()
        $child = [Diagnostics.Process]::Start($psi)
        if (-not $child) { return [pscustomobject]$r }
        do {
            $child.Refresh()
            if ($child.HasExited) { break }
            if ($child.MainWindowHandle -ne [IntPtr]::Zero) {
                $r.first_window_ms = [Math]::Round($start.Elapsed.TotalMilliseconds)
                break
            }
            Start-Sleep -Milliseconds 50
        } while ($start.Elapsed.TotalMilliseconds -lt 10000)
        if ($null -eq $r.first_window_ms) { return [pscustomobject]$r }
        $prefix = Join-Path $Output "$($Preview.Name)-$Trial"
        & $collector -TargetPid $child.Id -OutputPrefix $prefix -Label "$($Preview.Name) standard Processes view / trial $Trial" -WarmupSeconds 8 -DurationSeconds 15
        $child.Refresh()
        $r.workers_after = Get-LiveWorkers $workers
        if (-not $child.HasExited -and $child.MainWindowHandle -ne [IntPtr]::Zero -and $r.workers_after -eq 48) { $r.outcome = 'sampled' }
    } catch { Write-Warning "$($Preview.Name) trial $Trial did not complete." }
    finally {
        if ($child) {
            try {
                if (-not $child.HasExited -and (-not $child.CloseMainWindow() -or -not $child.WaitForExit(1000))) {
                    $child.Kill()
                    [void]$child.WaitForExit(3000)
                }
            } catch { Write-Warning 'Tracked trial child cleanup reported an error.' }
            $child.Dispose()
        }
        # These handles came from our own opt-in idle fixtures. Never stop by name.
        foreach ($worker in $workers) {
            try {
                if (-not $worker.HasExited) {
                    $worker.Kill()
                    [void]$worker.WaitForExit(1000)
                }
            } catch { Write-Warning 'Owned idle fixture cleanup reported an error.' }
            finally { $worker.Dispose() }
        }
    }
    return [pscustomobject]$r
}

try {
    $a = Open-Preview $Baseline 'baseline' $baselineDigest
    $b = Open-Preview $Candidate 'candidate' ''
    $records.Add((Test-Variant $a 1 $b))
    $records.Add((Test-Variant $b 1 $b))
    $records.Add((Test-Variant $b 2 $b))
    $records.Add((Test-Variant $a 2 $b))
    [ordered]@{
        scope = 'Identical Processes view, same hosted x64 runner and 48 owned idle processes per trial, A/B then B/A.'
        limitations = @('Two short trials each with identical bounded idle fixture', 'Not a high-I/O workload', 'CPU percentage is machine-wide share', 'First HWND polls at 50 ms; not ready-to-use, input, or paint latency', 'No absolute release gate')
        results = $records.ToArray()
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Output 'results.json') -Encoding utf8
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
