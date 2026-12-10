param([Parameter(Mandatory)][ValidateSet('model','view','history')][string]$Suite)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$sources = @("src/$Suite.zig")
if ($Suite -eq 'model') { $sources += 'src/launch.zig', 'src/file_version.zig', 'src/pid_order.zig', 'src/topology_model.zig', 'src/service_start_policy.zig', 'src/native_job.zig' }
if ($Suite -eq "view") { $sources += "src/view_layout.zig", "src/clipboard_table.zig", "src/ui_timing.zig", "src/process_tree.zig", "src/window_menu.zig", "src/view_prefs.zig", "src/graph_style.zig", "src/inventory_text.zig", "src/inventory_order.zig" }
if ($Suite -eq "history") { $sources += @("src/rates.zig", "src/process_io.zig", "src/process_io_rates.zig", "src/memory_stats.zig", "src/devices.zig", "src/drive_letters.zig", "src/device_history.zig", "src/gpu_model.zig", "src/session_model.zig", "src/startup_model.zig", "src/service_model.zig", "src/action_policy.zig", "src/integrity_model.zig", "src/tree_action_model.zig", "src/app_model.zig", "src/endpoint_model.zig", "src/file_usage_model.zig", "src/task_launch_model.zig", "src/core_model.zig") }
$failed = @()
$root = Join-Path ([IO.Path]::GetTempPath()) ("zigtask-test-" + [Guid]::NewGuid().ToString('N'))
[void] (New-Item -Path $root -ItemType Directory)

function Invoke-IndependentCase([string]$TestExe, [string]$Name, [int]$Seed) {
    $info = [Diagnostics.ProcessStartInfo]::new($TestExe)
    $info.UseShellExecute = $false
    $info.ArgumentList.Add($Name)
    $info.ArgumentList.Add("--seed=$Seed")
    $process = $null
    try {
        $process = [Diagnostics.Process]::Start($info)
        if (!$process.WaitForExit(20000)) {
            $process.Kill($true)
            [void] $process.WaitForExit(5000)
            Write-Host "Test case timed out: $Name"
            return "timeout"
        }
        return $(if ($process.ExitCode -eq 0) { "passed" } else { "failed" })
    } catch {
        Write-Host "Test case could not run: $Name"
        return "unavailable"
    } finally {
        if ($null -ne $process) { $process.Dispose() }
    }
}

try {
    if ($Suite -eq 'model') {
        $fixtureExe = Join-Path $root 'isolated-fixture.exe'
        & zig test ci/isolated-test-fixture.zig --test-no-exec --test-runner ci/isolated-test-runner.zig "-femit-bin=$fixtureExe"
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $fixtureExe -PathType Leaf)) {
            $failed += 'Could not compile the isolation fixture'
        } else {
            Write-Host 'The next three synthetic failures are intentional; the final case must still pass'
            $bad = @('fixture assertion returns a failure', 'fixture panic aborts only this worker process', 'fixture leak keeps the standard failure contract')
            foreach ($name in $bad) {
                if ((Invoke-IndependentCase $fixtureExe $name 1234) -ne "failed") { $failed += "Isolation fixture did not cleanly classify expected failure: $name" }
            }
            if ((Invoke-IndependentCase $fixtureExe 'fixture still runs independently after earlier failures' 1234) -eq 'passed') {
                Write-Host 'PASS: isolated runner continued after assertion, panic and leak in independent processes'
            } else { $failed += 'Isolation fixture could not continue after failures' }
        }
    }
    foreach ($source in $sources) {
        $cases = @(Select-String -Path $source -Pattern '^test "([^"]+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        if (!$cases.Count) {
            $failed += "No named cases in $source"
            continue
        }
        $testExe = Join-Path $root (([IO.Path]::GetFileNameWithoutExtension($source)) + '.exe')
        Write-Host "Building one test binary for $source ($($cases.Count) named cases)"
        & zig test $source --test-no-exec --test-runner ci/isolated-test-runner.zig "-femit-bin=$testExe"
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $testExe -PathType Leaf)) {
            $failed += "Could not compile $source"
            continue
        }
        foreach ($case in $cases) {
            $seed = Get-Random -Minimum 0 -Maximum ([int]::MaxValue)
            Write-Host "Running ${source}: $case (seed $seed)"
            if ((Invoke-IndependentCase $testExe $case $seed) -ne "passed") { $failed += "${source}: $case" }
        }
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
if ($failed.Count) { throw ("Failed: " + ($failed -join ', ')) }
