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


## Native process sampler phase

`zig build sampling-probe -Doptimize=ReleaseSmall` builds a separate console
executable; it is not part of the portable package. `./ci/sampling-probe.ps1`
runs both modes against the current Windows host and saves raw CSV and a JSON
summary in `sampling-results/`. It warms each mode three times, then records
30 samples with a 500 ms delay between calls. The snapshot contains live
processes; the second mode also requests their session IDs. The QPC interval
starts immediately before `Snapshot.collect` and ends on return, excluding
sleep, output, device/GPU sampling, WTS session inventory and painting. The
median and nearest-rank p95 establish a Zigtask-only phase baseline, not
overall CPU usage, input latency or an Argus/Task Manager comparison. Record
the exact tested commit and process count range with any result.
