param([Parameter(Mandatory)][ValidateSet('model','view','history')][string]$Suite)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$sources = @("src/$Suite.zig")
if ($Suite -eq 'model') { $sources += 'src/launch.zig', 'src/file_version.zig', 'src/pid_order.zig', 'src/topology_model.zig', 'src/service_start_policy.zig', 'src/native_job.zig' }
if ($Suite -eq "view") { $sources += "src/view_layout.zig", "src/process_tree.zig", "src/window_menu.zig", "src/view_prefs.zig", "src/graph_style.zig", "src/inventory_text.zig", "src/inventory_order.zig" }
if ($Suite -eq "history") { $sources += @("src/rates.zig", "src/process_io.zig", "src/process_io_rates.zig", "src/memory_stats.zig", "src/devices.zig", "src/device_history.zig", "src/gpu_model.zig", "src/session_model.zig", "src/startup_model.zig", "src/service_model.zig", "src/action_policy.zig", "src/app_model.zig", "src/endpoint_model.zig", "src/file_usage_model.zig", "src/task_launch_model.zig", "src/core_model.zig") }
$failed = @()
foreach ($source in $sources) {
    $cases = @(Select-String -Path $source -Pattern '^test "([^"]+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if (!$cases.Count) {
        $failed += "No named cases in $source"
        continue
    }
    foreach ($case in $cases) {
        Write-Host "Running ${source}: $case"
        & zig test $source --test-filter $case
        if ($LASTEXITCODE -ne 0) { $failed += "${source}: $case" }
    }
}
if ($failed.Count) { throw ("Failed: " + ($failed -join ', ')) }
