param([Parameter(Mandatory)] [string] $PackageDirectory)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'This pilot is only for a fresh GitHub-hosted Windows job.'
}
$root = Join-Path $env:RUNNER_TEMP ('zigtask-cost-' + [Guid]::NewGuid().ToString('N'))
$reportDir = Join-Path $PWD 'host-cost-pilot'
[void] (New-Item -ItemType Directory $root, $reportDir)
$version = (Get-Content VERSION -Raw).Trim()
if ($version -cnotmatch '^\d+\.\d+\.\d+$') { throw 'Invalid portable package version.' }
$zipName = "Zigtask-v$version-windows-x64.zip"
$zip = Join-Path $PackageDirectory $zipName
$expected = (Get-Content (Join-Path $PackageDirectory SHA256SUMS.txt) -Raw).Trim()
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
if ($expected -cne "$hash  $zipName") { throw 'Native preview package checksum mismatch.' }
Expand-Archive -LiteralPath $zip -DestinationPath $root
$paths = [ordered]@{
    zigtask = Join-Path $root 'Zigtask.exe'
    taskmgr = Join-Path $env:SystemRoot 'System32/taskmgr.exe'
    argus = Join-Path $root 'Argus_0.8.0_x64.exe'
}
$argusSha = 'cb58ed8061b9457cd30c8088fac00eba2efef4f2d23942c8344169c26aae993b'
$argusReady = $false
try {
    Invoke-WebRequest -Uri 'https://github.com/Ray-lea/Argus/releases/download/v0.8.0/Argus_0.8.0_x64.exe' -OutFile $paths.argus -TimeoutSec 60
    $argusReady = (Get-FileHash -LiteralPath $paths.argus -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $argusSha
} catch {
    Write-Host 'Argus portable asset unavailable; other tools will still be probed.'
}

$tools = [ordered]@{}
foreach ($name in $paths.Keys) {
    $process = $null
    $born = $null
    $phase = 'check executable'
    try {
        if (!(Test-Path -LiteralPath $paths[$name] -PathType Leaf) -or ($name -eq 'argus' -and !$argusReady)) {
            throw 'Missing or unverified executable.'
        }
        $processName = [IO.Path]::GetFileNameWithoutExtension($paths[$name])
        $existing = @(Get-Process -Name $processName -ErrorAction SilentlyContinue)
        foreach ($item in $existing) { $item.Dispose() }
        if ($existing.Count -ne 0) { throw 'Refusing to reuse any pre-existing process.' }
        $phase = 'wait for owned window'
        $process = Start-Process -FilePath $paths[$name] -WorkingDirectory $root -PassThru
        $born = $process.StartTime.ToUniversalTime().Ticks
        # No installs, automation of dialogs, privilege requests or UI assumptions.
        for ($attempt = 0; $attempt -lt 60; $attempt++) {
            $process.Refresh()
            if ($process.HasExited -or $process.MainWindowHandle -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 250
        }
        if ($process.HasExited -or $process.MainWindowHandle -eq [IntPtr]::Zero) { throw 'No visible window on the owned process.' }
        $phase = 'collect owned root counters'
        $prefix = Join-Path $reportDir $name
        ./tools/benchmark/Measure-ProcessCost.ps1 -TargetPid $process.Id -OutputPrefix $prefix -Label "Hosted default startup: $name" -WarmupSeconds 5 -DurationSeconds 9 -IntervalMs 1000 -RecordImageSha
        $process.Refresh()
        $image = (Get-Content -LiteralPath "$prefix.meta.json" -Raw | ConvertFrom-Json).image_sha256
        $expectedImage = (Get-FileHash -LiteralPath $paths[$name] -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($process.HasExited -or $process.MainWindowHandle -eq [IntPtr]::Zero -or $image -cne $expectedImage) {
            throw 'Owned window or image identity was not stable at the end of capture.'
        }
        $data = & python tools/benchmark/summarize.py "$prefix.csv"
        if ($LASTEXITCODE -ne 0) { throw 'Invalid monotonic samples.' }
        $tools[$name] = [ordered]@{ status = 'captured'; root_only = $true; samples = ($data | ConvertFrom-Json) }
        Write-Host "Hosted pilot captured owned root and window: $name"
    } catch {
        $tools[$name] = [ordered]@{ status = 'unavailable'; stage = $phase }
        Write-Host "Hosted pilot unavailable for ${name}: $phase"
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
                Write-Host "Owned process cleanup not confirmed: $name"
            } finally { $process.Dispose() }
        }
    }
}
[ordered]@{
    diagnostic_only = $true
    notice = 'Single hosted Windows VM. Root PIDs only. Main windows observed; matching UI, hardware, elevation and foreground were not verified. No comparative performance conclusion.'
    tools = $tools
} | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $reportDir 'pilot.json') -Encoding UTF8
if ($tools.zigtask.status -ne 'captured') { throw 'The preview did not produce a usable owned sample in the hosted pilot.' }
