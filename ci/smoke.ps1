param([string]$exe = 'zig-out/bin/Zigtask.exe')
$ErrorActionPreference = 'Stop'
if (!(Test-Path $exe -PathType Leaf)) { throw "Smoke blocked: missing $exe" }
$app = Start-Process (Resolve-Path $exe) -ArgumentList '--smoke' -PassThru
try {
    if (!$app.WaitForExit(30000)) { throw 'Window did not complete live smoke checks within 30 seconds' }
    if ($app.ExitCode -ne 0) { throw "Zigtask smoke exit $($app.ExitCode)" }
    Write-Host 'Window, two samples, current-process CPU/memory/identity/path, filter, list count and performance tab graphs passed.'
} finally {
    if (!$app.HasExited) { $app.Kill(); $app.WaitForExit() }
    $app.Dispose()
}
