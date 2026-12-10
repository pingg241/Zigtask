param(
    [Parameter(Mandatory)] [string] $PreviewDir,
    [Parameter(Mandatory)] [string] $Output
)
$ErrorActionPreference = 'Stop'
. ./ci/process-tree-memory.ps1
$ProgressPreference = 'SilentlyContinue'
$root = Join-Path ([IO.Path]::GetTempPath()) ('zigtask-comparison-' + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $root, $Output)
$results = [System.Collections.Generic.List[object]]::new()
$collector = (Resolve-Path ./tools/benchmark/Measure-ProcessCost.ps1).Path
$argusUrl = 'https://github.com/Ray-lea/Argus/releases/download/v0.8.0/Argus_0.8.0_x64.exe'
$argusSha = 'cb58ed8061b9457cd30c8088fac00eba2efef4f2d23942c8344169c26aae993b'

function New-IsolatedStart([string] $Image, [string] $Directory) {
    $start = [Diagnostics.ProcessStartInfo]::new($Image)
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.Environment.Clear()
    foreach ($name in @('SystemRoot','WINDIR','SystemDrive','PATH','COMSPEC','TEMP','TMP',
            'USERPROFILE','APPDATA','LOCALAPPDATA','ProgramData','ProgramFiles','ProgramFiles(x86)')) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrEmpty($value)) { $start.Environment[$name] = $value }
    }
    return $start
}

function Measure-App($spec, [int] $Round) {
    $dir = Join-Path $root "$($spec.Name)-$Round"
    [void](New-Item -ItemType Directory -Path $dir)
    $record = [ordered]@{
        app = $spec.Name; round = $Round; outcome = 'not_started'
        binary_sha256 = $spec.Hash; window_observed = $false; duration_seconds = 15
    }
    $child = $null
    $profile = Join-Path $dir 'isolated-webview-profile'
    try {
        if (-not $spec.Image) {
            $record.outcome = 'binary_unavailable'
            return [pscustomobject]$record
        }
        $starter = New-IsolatedStart $spec.Image $dir
        $starter.Environment['WEBVIEW2_USER_DATA_FOLDER'] = $profile
        $child = [Diagnostics.Process]::Start($starter)
        if (-not $child) { return [pscustomobject]$record }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        do {
            $child.Refresh()
            if ($child.HasExited) { break }
            if ($child.MainWindowHandle -ne [IntPtr]::Zero) {
                $record.window_observed = $true
                break
            }
            Start-Sleep -Milliseconds 200
        } while ($watch.Elapsed.TotalSeconds -lt 12)
        if (-not $record.window_observed) {
            $record.outcome = if ($child.HasExited) { 'exited_before_window' } else { 'no_window' }
            return [pscustomobject]$record
        }
        $prefix = Join-Path $Output "$($spec.Name)-$Round"
        & $collector -TargetPid $child.Id -OutputPrefix $prefix -Label "$($spec.Name) hosted default view, round $Round" -WarmupSeconds 10 -DurationSeconds 15
        $child.Refresh()
        if ($child.HasExited -or $child.MainWindowHandle -eq [IntPtr]::Zero) {
            $record.outcome = 'window_not_live_after_sampling'
            return [pscustomobject]$record
        }
        $record.private_tree_after_run = Measure-ObservedTreePrivateBytes $child $profile
        $record.outcome = 'sampled'
        return [pscustomobject]$record
    } catch {
        $record.outcome = 'observation_failed'
        Write-Warning "$($spec.Name) did not complete the hosted probe."
        return [pscustomobject]$record
    } finally {
        if ($child) {
            try {
                if (-not $child.HasExited) {
                    if (-not $child.CloseMainWindow() -or -not $child.WaitForExit(1200)) {
                        # Exact object returned by Start above; never stop by name or enumerated PID.
                        $child.Kill()
                        [void]$child.WaitForExit(3000)
                    }
                }
            } catch { Write-Warning "$($spec.Name) test child cleanup reported an error." }
            $child.Dispose()
        }
    }
}

try {
    $argus = $null
    try {
        $candidate = Join-Path $root 'Argus_0.8.0_x64.exe'
        Invoke-WebRequest -Uri $argusUrl -OutFile $candidate -MaximumRedirection 4 -TimeoutSec 35
        if ((Get-FileHash -LiteralPath $candidate -Algorithm SHA256).Hash -ne $argusSha) {
            throw 'Pinned Argus SHA-256 mismatch; the downloaded executable will not run.'
        }
        $argus = $candidate
    } catch { Write-Warning "Argus portable asset unavailable or did not match the pinned digest." }

    $checksumFile = Join-Path $PreviewDir 'SHA256SUMS.txt'
    $line = (Get-Content -LiteralPath $checksumFile -Raw).Trim()
    if ($line -notmatch '^(?<hash>[a-fA-F0-9]{64})\s+\*?(?<zip>Zigtask-v[0-9.]+-windows-x64\.zip)$') {
        throw 'Invalid preview checksum record'
    }
    $zip = Join-Path $PreviewDir $Matches.zip
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $Matches.hash) { throw 'Preview ZIP checksum mismatch' }
    $unpack = Join-Path $root 'zigtask'
    Expand-Archive -LiteralPath $zip -DestinationPath $unpack
    $zigtask = Join-Path $unpack 'Zigtask.exe'
    $taskmgr = Join-Path $env:WINDIR 'System32\Taskmgr.exe'
    $taskmgrHash = $null
    try {
        if (Test-Path -LiteralPath $taskmgr -PathType Leaf) {
            $taskmgrHash = (Get-FileHash -LiteralPath $taskmgr -Algorithm SHA256).Hash
        }
    } catch { Write-Warning 'Could not read the system Task Manager executable.' }
    if (-not $taskmgrHash) { $taskmgr = $null }
    $apps = @(
        [pscustomobject]@{ Name='zigtask'; Image=$zigtask; Hash=(Get-FileHash -LiteralPath $zigtask -Algorithm SHA256).Hash },
        [pscustomobject]@{ Name='taskmgr'; Image=$taskmgr; Hash=$taskmgrHash },
        [pscustomobject]@{ Name='argus'; Image=$argus; Hash=$argusSha }
    )
    foreach ($spec in $apps) { $results.Add((Measure-App $spec 1)) }
    for ($i=$apps.Count-1; $i -ge 0; $i--) { $results.Add((Measure-App $apps[$i] 2)) }
    $all = @($results | Where-Object outcome -ne 'sampled').Count -eq 0
    [ordered]@{
        scope = 'Exploratory hosted Windows Server default-view resource samples; not desktop or parity.'
        common_host_complete = $all
        limitations = @('No fixed active view or window dimensions', 'CPU and working set are root PID only', 'Private bytes are a separate point-in-time observation of verified ancestry and profile-tagged local WebView2 processes', 'Other orphaned/shared processes are not included', 'No UI latency', 'Two short runs')
        results = $results.ToArray()
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $Output 'results.json') -Encoding utf8
    if ($all) { Write-Host 'Hosted resource samples collected for all three tools; do not treat as desktop comparison.' }
    else { Write-Host 'Hosted comparison incomplete; no comparative claim is supported.' }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
