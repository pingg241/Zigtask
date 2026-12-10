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

## Paired snapshot sort

On the dedicated diagnostic branch only, run `./ci/snapshot-sort-probe.ps1`
on Windows using the pinned Zig compiler. The standalone probe alternates
both code paths within each pair on one runner, 4 warm-up and 32 retained pairs.
It measures `Snapshot.collect`, not the UI, and reports both all valid pairs
and those with equal observed PID/birth fields, with unknown births marked
instead of treated as identity proof. Reversing the execution order exposes
cache-order bias. A second probe captures once and compares identical inputs
at three orderings, excluding capture and copying from timed sections and
checking output against the captured source. Only timing and counts are
exported; no process identities or names.
The probe is not included in the app archive. Use it for internal regression
evidence, not a comparison to Argus or Windows Task Manager.
