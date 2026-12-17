# Measure the idle app and its Codex child

Run this check from the checkout on macOS. Use a release executable that supports the diagnostic measurement modes. Point `--codex` at the native Codex executable. A Node.js launcher adds another process.

```sh
python3 Benchmarks/resources.py "$(scripts/diagnostics.sh)" \
    --codex "$NEKOPANE_TEST_CODEX" --after-stream --compare-preload \
    --runs 11 --settle 2 --seconds 10 --output resources.json
```

The script uses Python's standard library. It alternates forward and reverse order. Each trial launches a fresh process, waits for the app to write an atomic readiness marker, waits another two seconds, then samples a ten-second idle interval. It sends SIGTERM after the interval and requires a clean exit.

| Mode | What the readiness marker confirms |
| --- | --- |
| `idle` | The shortcut and menu are ready. No chat window has been created. |
| `preloaded` | The same process eagerly creates a hidden panel and pet before readiness. |
| `first-frame` | After startup the app constructs its first panel, focuses the editor, flushes display work, hides, then reports readiness. |
| `preloaded-frame` | As above, but the panel is constructed before the first invocation timer starts. Process readiness still includes both steps. |
| `with-codex` | The app has started a child with an isolated profile and read account and model information without creating a panel. |
| `after-stream` | The app has displayed a synthetic answer of at least 100,000 characters and hidden the panel. |
| `combined` | Both options are set. The panel displays the same synthetic answer and hides while the separate signed-out Codex server remains alive. The provider fixture supplies the answer. |

The JSON contains raw samples and summaries per mode. Each metric includes the sample count, median, nearest-rank p95, minimum and maximum. Record the app revision, Swift, Xcode and Codex versions with the output.

- `ready_ms` starts just before process creation and ends when the Python script observes the readiness file. It includes launch overhead, at most one normal 1 ms polling interval plus scheduling delay, and any work for that mode. Use the idle row for a fresh-process launch. System caches can remain warm. Measure first visible frame separately.
- `first_invoke_to_flush_ms` measures focus and client submission. It includes panel construction in the cold case. The panel is hidden after this interval. This metric excludes process launch, event delivery and hardware scanout.
- `app_footprint_ready_mb` comes from the app's Darwin `task_vm_info.phys_footprint` at readiness. Compare this against the 50 MB target. Report the sample time since the app can release memory after hiding.
- `*_rss_mb` comes from the second `ps` sample. The process tree includes the app and its descendants. RSS sums can count shared pages more than once. All MB use 1,000,000 bytes.
- `*_cpu_pct` is the change in cumulative CPU time divided by elapsed wall time, as a percentage of one core. On macOS, `ps` reports CPU time in hundredths of a second. One tick over ten seconds is 0.1 percentage points. A reading of zero can include work below that resolution. Repeat with `--seconds 60` when app CPU is close to the 0.5% target. Make sure the server stays alive for the entire sample.
- `windowserver_*` reflects the shared desktop when the same WindowServer process is observable at both boundaries. Keep this context separate from the app's totals. Display refresh, other windows and background work all affect it.

The script rejects an unexpected server count, changed descendant sets, missing readiness, incomplete streams and nonzero exit codes. Processes that start and finish entirely between snapshots are outside the measurement. Use Instruments to investigate short-lived jobs, energy use or growth during a longer session.

## Measure the UI with native counters

To estimate lower CPU rates, compile the [Darwin sampler](IdleUsage.swift) on a Mac with Xcode 26. Quit the regular app first. Use a disposable desktop to avoid shortcut conflicts. Set `NEKOPANE_TEST_CODEX` to the native executable as above.

```sh
mkdir -p .build
swiftc -O -swift-version 6 Benchmarks/IdleUsage.swift -o .build/IdleUsage
.build/IdleUsage "$(scripts/diagnostics.sh)" --codex "$NEKOPANE_TEST_CODEX" \
    --runs 11 --settle 8 --seconds 20 > .build/idle-usage.json
```

The [workflow](../.github/workflows/idle.yml) checks each mode once before the longer run. The sampler rotates the order of the menu, hidden answer and combined modes. Omit `--codex` for just the first two. Each trial verifies the process IDs and start times at both snapshots. The combined mode requires one direct child with no descendants at either boundary.

- Unprefixed counters describe the UI. The UI footprint includes a reading at readiness. CPU combines user and system time over each process’s measured interval.
- `codex_` counters belong to the idle, signed-out server. The sampler reads the UI and then the server. `max_snapshot_gap_ms` records the larger of the two gaps between those reads.
- `pair_` values sum CPU percentages and physical footprints within a trial. The sampler computes percentiles after summing. The two-process footprint is a sum of Darwin accounting values. Use the separate `ps` study for RSS.

The platform-idle wake count can overlap the interrupt wake count. A missing `energy_nj` or a null summary means the sampler could not obtain a usable change in task energy. These counters cannot establish a Mac’s total power use. See the [results and limitations](../docs/Benchmarks.md).
