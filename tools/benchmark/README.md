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


## Hosted process-list responsiveness

After extracting the ordinary tested x64 package to `dist/smoke`,
`./ci/filter-probe.ps1` launches precisely that executable in an isolated
Windows test account. It polls for the first nonempty process list every
20 ms, then sends the search field 30 measured no-match/clear pairs after
two warm-up pairs. Each dispatch is timed through synchronous `WM_SETTEXT`
return; a separate list query confirms no-match produced zero rows and
clear produced a nonempty list. The runner controls only its own launched
process. The procedure does not send actual keystrokes or measure paint,
compositing, end-to-end input latency, or other applications.
