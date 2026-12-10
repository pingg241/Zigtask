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

function Test-Variant($Preview, [int] $Trial) {
    $r = [ordered]@{ name=$Preview.Name; trial=$Trial; outcome='unavailable'; first_window_ms=$null; zip_sha256=$Preview.ZipHash }
    $child = $null
    try {
        $psi = [Diagnostics.ProcessStartInfo]::new($Preview.Exe)
        $psi.WorkingDirectory = $Preview.Folder
        $psi.UseShellExecute = $false
        $psi.Environment.Clear()
        foreach ($key in @('SystemRoot','WINDIR','PATH','TEMP','TMP','USERPROFILE','APPDATA','LOCALAPPDATA','ProgramData')) {
            $value = [Environment]::GetEnvironmentVariable($key)
            if ($value) { $psi.Environment[$key] = $value }
        }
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
        if (-not $child.HasExited -and $child.MainWindowHandle -ne [IntPtr]::Zero) { $r.outcome = 'sampled' }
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
    }
    return [pscustomobject]$r
}

try {
    $a = Open-Preview $Baseline 'baseline' $baselineDigest
    $b = Open-Preview $Candidate 'candidate' ''
    $records.Add((Test-Variant $a 1))
    $records.Add((Test-Variant $b 1))
    $records.Add((Test-Variant $b 2))
    $records.Add((Test-Variant $a 2))
    [ordered]@{
        scope = 'Identical default Processes view, same hosted x64 Windows runner, A/B then B/A.'
        limitations = @('Two held trials each', 'CPU percentage is machine-wide share', 'First HWND polls at 50 ms; not ready-to-use, input, or paint latency', 'No absolute release gate')
        results = $records.ToArray()
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Output 'results.json') -Encoding utf8
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
