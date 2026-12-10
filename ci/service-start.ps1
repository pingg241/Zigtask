$ErrorActionPreference = 'Stop'
$name = 'ZigtaskTest-' + [Guid]::NewGuid().ToString('N')
$root = Join-Path ([IO.Path]::GetTempPath()) $name
[void] (New-Item -Path $root -ItemType Directory)
$registered = $false
function Run-Sc([string[]] $scArgs) {
    & "$env:SystemRoot\System32\sc.exe" @scArgs
    if ($LASTEXITCODE -ne 0) { throw "SCM fixture command failed: $($scArgs[0])" }
}
function Run-Probe([string] $verb) {
    $probe = Join-Path $root 'bin\ZigtaskServiceProbe.exe'
    $p = Start-Process -FilePath $probe -ArgumentList @($name, $verb) -PassThru -Wait
    try {
        if ($p.ExitCode -ne 0) { throw "Service probe $verb failed: $($p.ExitCode)" }
    } finally { $p.Dispose() }
}
function Get-FixtureHost {
    $record = Get-CimInstance -ClassName Win32_Service -Filter "Name = '$name'"
    if ($null -eq $record -or $record.State -ne 'Running' -or $record.ProcessId -eq 0) {
        throw 'Could not verify the disposable service host'
    }
    $p = Get-Process -Id $record.ProcessId
    try { return "$($p.Id):$($p.StartTime.ToUniversalTime().Ticks)" }
    finally { $p.Dispose() }
}
try {
    zig build service-start-probe -Doptimize=ReleaseSmall --prefix $root
    if ($LASTEXITCODE -ne 0) { throw 'Could not build CI-only probe' }
    $image = Join-Path $root 'service-fixture.exe'
    zig cc -target x86_64-windows-gnu -municode -Os ci/service-fixture.c -ladvapi32 -o $image
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the disposable service' }
    # Permit the low-privilege fixture account to execute only these temporary files.
    & "$env:SystemRoot\System32\icacls.exe" $root /grant '*S-1-5-19:(OI)(CI)(RX)' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not grant fixture-only read access' }
    Run-Probe 'refuse'
    Run-Probe 'refuse-restart'
    $binPath = '"' + $image + '" ' + $name
    Run-Sc @('create', $name, 'binPath=', $binPath, 'start=', 'disabled', 'obj=', 'NT AUTHORITY\LocalService')
    $registered = $true
    Run-Probe 'refuse'
    Run-Sc @('config', $name, 'start=', 'demand')
    Run-Probe 'start'
    $service = Get-Service -Name $name
    try {
        $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(15))
        Run-Probe 'refuse'
        Write-Host 'PASS: prepared and started only the disposable local service, refused missing/disabled/running targets'
        Run-Probe 'stop'
        $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(15))
        Run-Probe 'refuse-stop'
        Write-Host 'PASS: stopped only the disposable local service, then refused a second stop'
        Run-Probe 'refuse-restart'
        Run-Probe 'start'
        $service.Refresh()
        $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(15))
        $before = Get-FixtureHost
        Run-Probe 'restart'
        $service.Refresh()
        $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(15))
        $after = Get-FixtureHost
        if ($before -ceq $after) { throw 'The disposable service did not get a new process identity' }
        Write-Host 'PASS: restarted only the disposable local service and verified a new host identity'

    } finally { $service.Dispose() }
} finally {
    try {
        if ($registered) {
            $service = Get-Service -Name $name
            try {
                $service.Refresh()
                if ($service.Status -ne [ServiceProcess.ServiceControllerStatus]::Stopped) {
                    Run-Sc @('stop', $name)
                    $service.WaitForStatus([ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(15))
                }
            } finally {
                $service.Dispose()
                Run-Sc @('delete', $name)
            }
        }
    } finally {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
