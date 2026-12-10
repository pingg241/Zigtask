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

`ci/hosted-comparison.ps1` is a separate, limited experiment for an ephemeral
Windows Server runner: two short default-view trials, same host, and raw data
only for apps that open a window. It never runs in the release workflow or
on a user's desktop. Argus is the pinned official non-installer EXE; if the
digest fails or any app cannot open a window, the result explicitly says the
comparison is incomplete. It is not a substitute for the longer, same-view
desktop protocol.

At the end of each hosted trial, a separate read-only observation records the
private bytes of the verified visible descendant tree, rather than omitting all
subprocesses. It is a point-in-time value, not an interval median; an exited
root, inaccessible descendant, or identity change suppresses the total. Shared
or already-reparented helpers outside the visible tree are not included. The CPU
and working-set CSV metrics remain root-only.

Each new hosted trial supplies a unique WebView2 user data folder. The observation
may include matching WebView2 helpers whose parsed --user-data-dir names that
exact folder (or its EBWebView child), even if a broker started the helper.
Command lines are never included in the artifact. A zero match does not prove
that no helper exists; profile overrides can be ignored and detached helpers
without the known argument remain unattributed.
