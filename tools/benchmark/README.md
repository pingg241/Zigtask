# Desktop process-cost runs

First follow the [desktop protocol](../../docs/ROADMAP.md). Start the selected
app normally on the same desktop, choose the matching view, then pass its exact
PID. The collector is read-only: it does not launch, focus, elevate or stop the
target. Preserve one CSV and metadata JSON per run.

```powershell
./tools/benchmark/Measure-ProcessCost.ps1 -TargetPid 1234 -OutputPrefix .\zigtask-normal-01 -Label 'Zigtask, processes, trial 1'
python ./tools/benchmark/summarize.py .\zigtask-normal-01.csv
```

The script measures the process's share of total host CPU and samples its
working set, private bytes and handles. It does not measure the app's internal
sampling cost or input-to-paint latency; measure these separately with the
desktop trace protocol. Keep permissions, power, foreground state and
measurement interval identical. Capture hashes and UI configuration alongside
the results. A summary belongs to one run, not pooled adjacent or mismatched
runs. Do not publish any comparison before measuring all three apps on the
same machine.

For visible foreground comparisons, pass `-RequireForeground` to every
capture, prepare the same client size/DPI, and switch back to the target app
when prompted. The collector only observes who owns the foreground at sample
points. It rejects focus loss observed at a sample point, handle replacement,
resize or changed reported DPI. The report rejects a mix of checked and
unchecked runs and setting mismatches. This does not read titles/screens or
verify pages, monitor identity, work across other processes, or focus between
samples. Omit the option for minimized tests and describe those separately.

## Matched three-tool report

For each run, add `-RecordImageSha` to the collector. It hashes the on-disk
image for the selected PID before and after collection and stores only the
hash, not the executable path. Run each tool alone, restart it between trials,
and write one manifest per matched scenario in the directory above the CSVs:

```json
{
  "scenario": "Native Processes view, 1 Hz, 900x600 client, 100% DPI, balanced power, user",
  "same_desktop_and_settings": true,
  "trials": [
    {"order":["zigtask","taskmgr","argus"],"runs":{"zigtask":"zt1.csv","taskmgr":"tm1.csv","argus":"ag1.csv"}},
    {"order":["taskmgr","argus","zigtask"],"runs":{"zigtask":"zt2.csv","taskmgr":"tm2.csv","argus":"ag2.csv"}},
    {"order":["argus","zigtask","taskmgr"],"runs":{"zigtask":"zt3.csv","taskmgr":"tm3.csv","argus":"ag3.csv"}},
    {"order":["argus","taskmgr","zigtask"],"runs":{"zigtask":"zt4.csv","taskmgr":"tm4.csv","argus":"ag4.csv"}},
    {"order":["taskmgr","zigtask","argus"],"runs":{"zigtask":"zt5.csv","taskmgr":"tm5.csv","argus":"ag5.csv"}}
  ]
}
```

Use the actual order and settings, not the example values. Then run
`python tools/benchmark/compare_desktop.py .\captures\processes.json`. The
report checks sampling settings, stable executable hashes per tool, distinct
runs, rotation, sample coverage and comparable observed system process counts.
It requires at least 60 seconds of warm-up, 300 seconds of samples at 1 Hz,
and verifies that recorded elapsed timestamps cover the stated window. Fresh
formal captures also require the collector's actual UTC warm-up/start/end times
to match the declared sequential trial order, without overlapping runs.
Captures from earlier collectors are accepted only in diagnostic mode.
Use `--diagnostic` only to test the tooling with shorter runs; those reports are
marked as diagnostic and are not evidence of comparative performance.
It reports medians of the per-run statistics, plus paired deltas and their
ranges. By default it measures one PID and excludes helpers.

For known stable helpers, use `-ProcessSet -AdditionalPid 1235,1236` when
collecting. Use `-ProcessSet` without helpers on tools with only a root, and
set `"metric_scope": "explicit-process-set"` in the manifest for all three.
The collector sums exactly the selected PIDs, verifies creation identities
before and during sampling, refuses exits and hashes all selected images if
requested. The report verifies per-tool helper executable multiplicity and
does not share paths or process identifiers. Do not compare a single PID to
an aggregate. Record how you chose the helper roles. Unselected, shared,
reparented or newly spawned helpers are not automatically attributed;
working sets can share pages. Neither mode proves equivalent privilege or
foreground state, or measures visual latency.

## Hosted diagnostic

The dedicated draft preview workflow can attempt an isolated Windows x64 VM
pilot with the packaged Zigtask, built-in Task Manager, and the release-pinned
Argus portable image. It checks the package hashes, never installs anything or
accepts prompts, and measures only newly launched root processes with observable
windows. One unavailable program does not skip the others. The resulting JSON
and individual captures are diagnostic only: they do not verify matching
views, foreground behavior, elevation, physical hardware, or any performance
ranking. Do not feed the single hosted sequence into the formal report.

## Guided root-only desktop study

Use PowerShell 7 and Python on the **same interactive Windows desktop**.
Prepare the same application page, refresh rate, power state, and window
dimensions in all three tools. The launcher does not launch applications,
alter settings, switch focus or elevate. Supply the PID of the program you
have prepared, and switch to its window when prompted.

```powershell
$zt = (Get-FileHash -LiteralPath .\Zigtask.exe -Algorithm SHA256).Hash
$tm = (Get-FileHash -LiteralPath "$env:SystemRoot\System32\taskmgr.exe" -Algorithm SHA256).Hash
python tools/benchmark/capture_desktop_study.py .\captures init --scenario "Processes, 1 Hz, foreground, same power plan" --zigtask-sha $zt --taskmgr-sha $tm
python tools/benchmark/capture_desktop_study.py .\captures status
python tools/benchmark/capture_desktop_study.py .\captures capture 1 zigtask 1234
```

Replace 1234 with the actual PID. Follow the printed order for each trial.
The default Argus fingerprint is the official v0.8.0 **x64 portable**
executable. The collector validates the pinned image identity, observes
matching token elevation with its own shell, and rejects observed focus loss
or geometry changes; it neither changes permissions nor examines token
identity or privileges beyond elevation. Stop or close each app yourself
before preparing the next. Failed captures do not overwrite successes or
prevent later captures. If a run was skipped out of order, leave that round
incomplete and use a fresh trial number. The report verifier accepts at
least five complete, correctly rotated and nonoverlapping trials whose
actual order and observed conditions agree.

```powershell
python tools/benchmark/capture_desktop_study.py .\captures report --confirm-settings
```

Only pass `--confirm-settings` after checking the matched settings yourself.
The resulting `comparison.json` covers root process cost only. It does not
measure input latency or prove matching pages, workloads, GPUs or all helper
process costs.
