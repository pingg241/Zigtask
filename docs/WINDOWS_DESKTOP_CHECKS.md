# Desktop acceptance checklist

The hosted Windows jobs already verify that the two portable packages build and run on their matching architectures. These checks require an interactive Windows 10 or 11 desktop; a successful hosted smoke is not a substitute. Use the x64 or ARM64 ZIP that matches the machine, verify its SHA256SUMS entry, and run as the current user without opt-in process-control flags.

| Scenario | Pass condition |
| --- | --- |
| Process context menu | Right-click and Shift+F10 select the intended row. Copy PID or name and paste into Notepad; they match that row even after refresh. |
| Open file location | On Zigtask's own row, Explorer selects that EXE in the expected parent; it doesn't launch another copy. An exited or inaccessible test process cannot redirect the selection. |
| Scrollable details | Use the app’s own process and an ordinary readable service, not other users’ data. Tab to the read-only text, scroll to the end, then click Copy all and paste into a disposable local editor. The text should match, and just opening or closing a details dialog must not change an existing harmless clipboard value. Close with Escape and check that focus returns to the originating list. |
| Run task | Choose Notepad and supply the quoted path to a disposable text file with spaces in its name. The confirmation shows the selected program and argument. Cancel starts nothing; confirmation opens that file as the current user. |
| Process details | On a normal running process, compare the UTC start date and totals with Windows. User and kernel times may advance between reads. On single-group machines the allowed logical CPUs cannot exceed the active group size; on multi-group machines the field stays unavailable. |
| Refresh and saved view | Select Low (4 s), hide one metric column, enable pause when minimized, and exercise minimize/restore. First confirm these choices don't survive a restart without opt-in. Enable Remember view settings; they should now survive a restart, but a manual Pause should not. Disable remembering, confirm current view is unchanged, then restart to verify defaults. |
| Services and Startup | Go to Services waits for fresh results for the selected PID; Esc restores the unscoped view. In service details, compare a known required service and one reverse relationship with Windows Services; missing access is not “None.” Startup filtering can be cleared and Windows Startup settings opens on explicit click. Don't change settings during this test. |
| Layout and accessibility | Check narrow and wide windows, 100% and 150% scaling, keyboard-only navigation, high contrast and screen-reader labels. Record clipped controls or lost focus rather than counting them as passing. |
| GPU and disks | On physical hardware, compare the same adapter/engine and the same disk under the same workload. An unavailable driver counter must display unknown, not zero. Include more than one GPU vendor when possible. |
| Application ID | If a real packaged app presents multiple visible process IDs with the same Windows app ID, that group stays together; no app ID or different IDs remain separate. Record whether a suitable app was available. |

Use [the same-machine sampling protocol](ROADMAP.md#性能协议) and [the collector](../tools/benchmark/README.md) for resource and latency comparisons. Match the view, update interval, window dimensions and permissions; alternate app order and keep raw runs. A first visible HWND is not input-to-paint latency. Measure reaction to a specific UI interaction separately before claiming desktop responsiveness.
