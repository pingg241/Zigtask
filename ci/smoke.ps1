param([string]$exe = 'zig-out/bin/Zigtask.exe')
$ErrorActionPreference = 'Stop'
if (!(Test-Path $exe -PathType Leaf)) { throw "Smoke blocked: missing $exe" }
$log = [IO.Path]::GetTempFileName()
$app = $null
try {
    $app = Start-Process (Resolve-Path $exe) -ArgumentList '--smoke' -PassThru -RedirectStandardOutput $log
    if (!$app.WaitForExit(30000)) { throw 'Window did not complete live smoke checks within 30 seconds' }
    $result = Get-Content $log -Raw
    if ($app.ExitCode -ne 0 -or $result -match '(?m)^FAIL:' -or $result -notmatch 'PASS: live processes, performance, devices, local sessions, startup inventory, services, application groups, local endpoints, file usage and logical CPU') {
        throw "Zigtask smoke exit $($app.ExitCode): expected UI completion marker was absent or checks failed"
    }
} finally {
    if ($null -ne $app) {
        if (!$app.HasExited) { $app.Kill(); $app.WaitForExit() }
        $app.Dispose()
    }
    if (Test-Path $log) {
        Get-Content $log | Write-Host
        Remove-Item -LiteralPath $log
    }
}
