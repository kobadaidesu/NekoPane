# NekoPane performance on macOS

On a hosted Mac, a warm, empty panel usually accepted input and submitted a frame within 50 ms. A 100,000-character answer that arrived entirely while hidden took longer to reopen. These cases use different amounts of work. The results below keep them separate.

We ran the comparisons on 17 December 2026 on GitHub Actions `macos-26`, macOS 26.7.3, arm64, three logical CPUs, Xcode 26.6 and Apple Swift 6.3.3. The panel jobs had a **60 Hz, 1×** display. Panel diagnostics use a release build with `NEKOPANE_DIAGNOSTICS`, a disposable profile and a synthetic provider. Standalone Swift benchmarks use `-O`. Independent jobs can see very different host loads.

Times in the tables are **p50 / p95 in milliseconds** unless stated otherwise. Percentiles use the nearest rank. With 10 or 11 observations the p95 is the maximum. The linked TSV files include sample counts, extrema, workflow run numbers and PR head commits. GitHub Actions tests the proposed merge with the base at the time of the run.

## Recheck on the 0.1.0 development build

Three jobs used identical app sources, including the [correction for the last line of a long answer](../Benchmarks/leaks.md#follow-the-revised-document-height). The third used the [packaged revision](Release.md#check-the-distribution-files). The warm, partial and unseen columns end at client submission. The last two columns cover 120 scroll steps on the main thread.

| Revision and warm sample | Empty panel | Over 50 ms | Partial, 21 reopens | Unseen, 10 reopens | Scroll CPU | Over 8.33 ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [5ea9241 · 200 calls](https://github.com/kobadaidesu/NekoPane/actions/runs/50059447924) | 8.05 / 18.13 | 0 | 29.24 / 47.28 | 64.33 / 90.51 | 7.42 / 12.27 | 41 |
| [9ca9c47 · 200 calls](https://github.com/kobadaidesu/NekoPane/actions/runs/50060825780) | 13.62 / 33.01 | 6 | 32.47 / 47.77 | 78.71 / 144.76 | 6.83 / 9.31 | 24 |
| [3385609 · 200 calls](https://github.com/kobadaidesu/NekoPane/actions/runs/50062218550) | 11.13 / 23.52 | 2 | 35.61 / 50.89 | 83.45 / 115.24 | 8.03 / 14.07 | 55 |

Across these [600 warm invocations](measurements/panel.tsv), eight submissions exceeded 50 ms. Three of 63 partial reopens crossed that threshold when only the last 2,720 characters arrived while hidden. All 30 reopens exceeded it when all 100,000 characters arrived while hidden. Both replay tests return to the same session with the question already present.

The [scroll callbacks](measurements/scroll.tsv) ran at 57.15, 60.07 and 42.36 per second respectively. The last job had a 195.45 ms maximum callback gap. The main thread used at most 17.36 ms of CPU in any interval in that trial. Time off the CPU accounts for most of the longest gap. The display-link counters cannot identify its cause.

### Another 2,000 invocations

In a separate [extended run](https://github.com/kobadaidesu/NekoPane/actions/runs/50060957953) on `9ca9c47`, the key editor was ready in **6.89 / 20.19 ms** after five warm-ups. Submission took **8.80 / 21.97 ms**, ranging from 4.29 to 78.46 ms. Three of 2,000 submissions exceeded 50 ms. The first 500 took 7.98 / 19.73 ms and the last 500 took 9.28 / 24.37 ms.

UI footprint at 0, 500, 1,000, 1,500 and 2,000 opens was 21.38, 21.84, 21.69, 21.99 and 21.91 MB. The final increase was 524,288 bytes. These five observations cannot establish a leak or rule one out. The same process then reopened partial replies in 23.83 / 29.05 ms and fully unseen replies in 56.98 / 306.78 ms. Main-thread scroll CPU was 6.39 / 11.62 ms, with 22 of 120 intervals above 8.33 ms.

### Idle cost after the same answer

The [repeat study](https://github.com/kobadaidesu/NekoPane/actions/runs/50060918367) on `9ca9c47` started 11 fresh apps per mode. It waited eight seconds, then sampled about 20 seconds with the [Darwin sampler](../Benchmarks/IdleUsage.swift). Each cell is p50 / p95. The answer came from a local script. In the last three rows the same trials included a real, signed-out Codex 0.178.0 child after initialization.

| Process or mode | CPU (% of one core) | Ending footprint (MB) |
| --- | ---: | ---: |
| Menu only | 0.114 / 0.165 | 10.50 / 10.54 |
| Hidden answer without Codex | 0.186 / 0.255 | 30.72 / 31.89 |
| Hidden answer with Codex, UI only | 0.139 / 0.175 | 31.25 / 31.84 |
| Codex only, same trials | 0.179 / 0.300 | 20.92 / 21.15 |
| Both processes, summed within each trial | **0.268 / 0.395** | **52.24 / 52.83** |

In the [33 launches](measurements/steady-repeat.tsv), all UI samples and all 11 combined samples stayed below 0.5% CPU. The largest gap between the two process reads was 0.050 ms. Neither process provided a usable energy delta. The UI stayed under 50 MB of physical footprint. The two processes together exceeded 50 MB. The [process snapshots](#resident-cost-and-first-use) give separate RSS and early-startup figures.

The extended run also included [88 process measurements](measurements/processes-repeat.tsv). In the 11 menu-only trials with a two-second settle and ten-second sample, launch to readiness took 342.35 / 549.63 ms. CPU was 0.782 / 0.982%. With an eight-second settle and 60-second sample, CPU was 0.050 / 0.067% and RSS was 67.03 / 67.06 MB. The app reported 10.52 / 10.60 MB of physical footprint at readiness in the longer trials. RSS counts shared mappings.

On that host the first invocation through submission took 187.79 / 279.84 ms with deferred creation and 102.50 / 163.93 ms with preloading. With the answer hidden and Codex still running, the early ten-second window showed 177.46 / 178.00 MB of summed RSS and 1.090 / 1.467% combined CPU. Initial one-minute load averages were 43.59 at the start of the shorter trials and 1.51 at the start of the longer ones. Both timing and host load differed.

## From invocation to a usable editor

The [panel probe](../Sources/NekoPane/Diagnostics/PanelPerformance.swift) starts the clock at `invoke()`. A warm trial uses the same empty temporary chat, hides the panel between calls and discards five warm-ups. The key-editor milestone requires a visible key panel with its editor first responder. Submission includes layout, `displayIfNeeded` and `CATransaction.flush()`. It omits the OS hotkey path and physical scanout.

| Revision and run | Key editor, 200 calls | Frame submitted, 200 calls | Submissions over 50 ms |
| --- | ---: | ---: | ---: |
| [Initial recorder](https://github.com/kobadaidesu/NekoPane/actions/runs/50029222574) | 19.46 / 52.66 | 23.68 / 56.76 | 15 |
| [Retain the warm view](https://github.com/kobadaidesu/NekoPane/actions/runs/50030666774) | 11.58 / 33.31 | 15.23 / 33.76 | 1 |
| [Direct attributes](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) | 8.70 / 23.50 | 11.01 / 26.03 | 1 |

Keeping the transcript, draft selection and pet pose avoids reconstructing an unchanged chat. The third row includes other changes and a different runner. Its slowest submission was 145.60 ms. The 50 ms goal holds at p95 in the latter two runs. It does not hold for every invocation.

[Display-paced trials](../Sources/NekoPane/Diagnostics/DisplayTrial.swift) make a second check without forcing a draw. In the third run, across 30 calls the first eligible callback arrived in 15.82 / 34.16 ms. Its predicted presentation target was 31.63 / 46.77 ms. A callback and its prediction do not establish when light left the display. See the [panel measurements](measurements/panel.tsv) for the spread across runs.

### Option-Space with VS Code in front

The [editor probe](../Sources/NekoPane/Diagnostics/EditorProbe.swift) can start the timer just before posting a synthetic Option-Space key-down and its key-up. Both events go through the system event tap. We use the actual global shortcut callback. Each warm reopen checks the same per-app session, messages, transcript and empty composer, with exactly one new shortcut delivery. The complete editor test also checks focus, selection and the Left Arrow after dismissal.

The clock runs from posting to each milestone. **Handler** is the beginning of NekoPane’s shortcut action. **Key editor** is the first observation of an editable, visible first responder in a key panel. During this interval the probe requests a 0.5 ms sleep between observations. **Submission** includes client layout, display and a Core Animation flush. Monitor scanout and the time from pressing a physical key to creating the event are outside this test.

Each group follows an ordinary opening. We send Escape locally to the panel and wait 180 ms while hidden before each timed post. The two groups run in order, first before sending a question and then with two completed Go exchanges. Host load, warmed caches and conversation state can all change between groups. Treat the figures as separate observations.

| 24 warm reopens each in [VS Code 1.151.0](https://github.com/kobadaidesu/NekoPane/actions/runs/50072830441) | Handler | Key editor | Submission | Submissions over 50 ms |
| --- | ---: | ---: | ---: | ---: |
| Empty chat | 0.96 / 3.91 | 14.29 / 58.83 | 18.22 / 58.93 | 3 |
| Go question and follow-up | 1.03 / 7.48 | 11.92 / 33.04 | 14.24 / 33.22 | 0 |

The [three misses](measurements/shortcuts.tsv) occurred on empty trials 1, 2 and 5. The second trial took 208.59 ms overall, with 1.50 ms to the handler and 0.71 ms from observing the key editor through submission. Most of the time passed between handling the shortcut and observing the key editor. The probe cannot assign that entire interval to a particular call. We retained all 48 observations.

## Resident cost and first use

[Resource measurements](https://github.com/kobadaidesu/NekoPane/actions/runs/50037729835) used the same diagnostic build for lazy and eager panel creation. Each row below covers 11 fresh processes in alternating order. The first seven rows waited two seconds after readiness and sampled ten seconds. The final row waited eight seconds and sampled 60 seconds. [All 88 samples](measurements/processes.tsv) include actual interval lengths and available WindowServer counters. A dash means the counter did not apply.

| Mode | Process to ready (ms) | UI footprint (MB) | UI RSS (MB) | UI CPU (% of one core) |
| --- | ---: | ---: | ---: | ---: |
| Menu and shortcuts, panel deferred | 376.11 / 717.56 | 10.50 / 10.60 | 67.21 / 67.24 | 0.687 / 1.077 |
| Also construct the panel and pet | 391.92 / 504.02 | 13.85 / 13.99 | 81.76 / 82.41 | 0.693 / 1.083 |
| Invoke the deferred panel once and hide | 525.49 / 703.50 | 20.02 / 20.91 | 89.87 / 92.03 | 0.788 / 0.892 |
| Invoke the preloaded panel once and hide | 457.41 / 907.09 | 19.93 / 20.96 | 89.82 / 92.01 | 0.795 / 0.894 |
| Start Codex without opening the panel | 530.40 / 1,073.57 | 10.73 / 10.80 | 67.47 / 67.50 | 0.695 / 0.792 |
| Hide a 100,000-character reply | 972.37 / 1,739.00 | 31.53 / 32.71 | 113.70 / 113.90 | 0.795 / 1.091 |
| Same reply with Codex running | 1,068.15 / 1,482.56 | 31.74 / 32.41 | 113.97 / 114.05 | 0.788 / 1.240 |
| Steady menu and shortcuts, panel deferred | 382.99 / 499.18 | 10.54 / 10.62 | 67.17 / 67.26 | 0.033 / 0.067 |

**First invocation.** Readiness includes each row’s setup and marker detection. A fresh process can still benefit from OS caches. Inside the process, the first invocation through client submission took 187.32 / 276.01 ms with deferred creation and 124.09 / 230.41 ms with preloading. Deferring saves about 3.34 MB of median UI footprint before first use and costs about 63 ms on that first request. The app loads the panel on demand, except when another feature needs it, such as the desktop pet. Both first-use cases exceed 50 ms.

**Idle targets.** Darwin’s `phys_footprint` at readiness stayed under 50 MB. RSS at the second process snapshot exceeded 50 MB even with no panel. It counts resident mappings, including shared pages. The 0.5% CPU goal held in the 60-second bare-menu trials. The median exceeded 0.5% in the earlier ten-second intervals with either policy. Four of 11 deferred trials and three of 11 preloaded trials met the goal. Process CPU counters advance in 10 ms increments, approximately 0.1 percentage points per ten seconds. The longer settle and sample both change, so these runs cannot isolate a specific startup task. WindowServer CPU in the combined trials measured 0.000 / 0.859% for the whole desktop. These counters do not measure energy use.

### Steady UI after a conversation

The [native sampler](../Benchmarks/IdleUsage.swift) read the UI process’s Darwin counters twice, after eight seconds at rest and again about 20 seconds later. [The 33 fresh launches](https://github.com/kobadaidesu/NekoPane/actions/runs/50046539385) rotated the order of three modes across 11 rounds. These counters resolve smaller CPU changes than the process snapshots above. Each cell gives p50 / p95. Footprint is measured at the end of the interval.

| Mode | UI CPU (% of one core) | UI footprint (MB) | Interrupt wakes/s | Platform-idle wakes/s |
| --- | ---: | ---: | ---: | ---: |
| Menu and shortcuts | 0.096 / 0.157 | 10.57 / 10.62 | 5.34 / 8.79 | 2.89 / 5.63 |
| Answer hidden after 100,000 characters | 0.133 / 0.215 | 30.97 / 31.95 | 5.76 / 7.69 | 4.76 / 6.07 |
| Same answer with idle Codex running | 0.155 / 0.202 | 31.20 / 31.62 | 4.84 / 8.04 | 3.79 / 5.94 |

Every [UI sample](measurements/wakeups.tsv) used less than 0.5% of one core. The third row excludes the server’s own work. Platform-idle and interrupt wake counts can overlap. Never add the two rates. Neither measures all sources of system activity. None of the samples provided a usable task energy delta. Measure power on a physical Mac before drawing conclusions about battery impact.

### Total cost with Codex

The CLI was a real, isolated, signed-out Codex 0.178.0 process that had read account status and the model catalog. The combined test used a separate scripted provider to generate the long answer. An authenticated turn and active model work can have different costs.

In [a second steady-state study](https://github.com/kobadaidesu/NekoPane/actions/runs/50054950417) the sampler read both processes, starting eight seconds after readiness and measuring about 20 seconds. Each row shows p50 / p95 across the same 11 runs with the 100,000-character answer hidden. The combined row uses the sum **within each run**. The largest gap between reading the UI and the child was 0.189 ms.

| Process | CPU (% of one core) | Footprint at interval end (MB) |
| --- | ---: | ---: |
| NekoPane | 0.174 / 0.226 | 30.97 / 32.54 |
| Codex | 0.168 / 0.258 | 20.86 / 21.04 |
| Both | **0.340 / 0.470** | **51.93 / 53.38** |

All 11 combined samples stayed below 0.5% CPU. The same [33-launch dataset](measurements/steady-pair.tsv) included two groups with no child. With just the menu, CPU was 0.095 / 0.198% and footprint was 10.59 / 10.60 MB. After hiding the answer, CPU was 0.199 / 0.284% and footprint was 31.25 / 32.74 MB. No process yielded a usable energy delta.

For comparison, the following process snapshots cover ten seconds starting two seconds after readiness. They measure resident mappings (RSS) and use the coarser CPU counters described above.

| Trial, 11 each | Codex RSS (MB) | Codex CPU (%) | Tree RSS (MB) | Tree CPU (%) |
| --- | ---: | ---: | ---: | ---: |
| Menu with Codex | 64.49 / 64.95 | 0.099 / 0.198 | 131.91 / 132.42 | 0.879 / 0.990 |
| Hidden 100,000-character answer with Codex | 64.57 / 64.80 | 0.099 / 0.199 | 178.59 / 178.73 | 0.891 / 1.431 |

The tree sums RSS and CPU across a stable set of processes in each trial, then takes percentiles. Shared pages can count twice. Resource probes keep the server alive during measurement. In ordinary use, a saved conversation lets its server shut down after [30 idle seconds with the UI closed](Validation.md#release-codex-while-keeping-the-conversation). A live temporary thread keeps it alive. See the [resource guide](../Benchmarks/resources.md) and [workflow](../.github/workflows/resources.yml) for exact launch and measurement commands.

### Repeated warm invocations

The same job ran 2,000 warm opens after five warm-ups. The key editor was ready in 8.09 / 22.21 ms. Client submission took **11.36 / 25.16 ms**, with seven samples over 50 ms and a maximum of 91.32 ms. The first and last sets of 500 took 7.44 / 21.39 and 14.23 / 25.40 ms respectively. Median latency increased within this run. A longer trace with pauses between invocations could distinguish host contention from a growing cost in the app.

UI footprint at 0, 500, 1,000, 1,500 and 2,000 cycles was 21.32, 21.47, 21.74, 21.84 and 21.79 MB. The final increase was 475,136 bytes. This burst tests repeated use. A [separate leak check](../Benchmarks/leaks.md) tracks discarded conversations and new unreachable allocations across eleven 100,000-character answers. Neither test covers a full day of use.

## Streaming while the display refreshes

We fed one fixed-width Japanese line with an emoji on each display callback. The real session, buffer and native text view received 240 lines per trial. A subsequent callback recorded when each line had appeared in text storage. This includes time until observation. It excludes the CLI, disk history, network, model and screen presentation. The probe checked the text and the last visible line before starting the next trial.

[One process](https://github.com/kobadaidesu/NekoPane/actions/runs/50042519968) ran all six permutations of three strategies on a 60 Hz display. Each cell is the median of the six trial statistics in the [18-row table](measurements/stream.tsv). CPU totals cover the main thread across 240 display intervals, including sampling but excluding any final drain.

| Delay policy | Observation p50 / p95 | Peak pending rows | CPU p95 per interval | Total CPU per trial |
| --- | ---: | ---: | ---: | ---: |
| Wait one interval after arrival | 33.57 / 83.36 | 6 | 10.85 | 715 ms |
| Deadline one interval after last update | 16.69 / 33.41 | 2 | 9.98 | 1,351 ms |
| Deadline two intervals after last update | 33.29 / 50.12 | 3 | 10.00 | 885 ms |

We chose two intervals. Compared with the original policy, this cut p95 observation delay by 40% and increased CPU by 24%. The fastest policy used another 466 ms of CPU for this workload. The first line still goes straight through. Its median observation time was 16.62 ms. For steady text the target is 30 updates/s on a 60 Hz display and 60 on a 120 Hz display. This target applies only to text mutations. Input, scrolling and the compositor run independently.

The shipping code uses one schedule. To repeat all three, build [the comparison revision](https://github.com/kobadaidesu/NekoPane/commit/f697a3f86b71f854664fa1ca90ed542193c83a1e) on a disposable Mac desktop and run `NEKOPANE_COMPARE_STREAM=1 "$(scripts/diagnostics.sh)" --panel-performance /tmp/nekopane-comparison.json`. Read `displayLink.comparison`. Use a fresh output path for each run.

## Reading 100,000 characters

The native fixture includes a fenced Swift example, Japanese text and emoji. The probe verifies the full source, code-copy range and final marker. The hidden case sends a question, hides immediately and waits for all 391 chunks without allowing the displayed text to change.

| Operation in [run 50040025189](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) | Samples | p50 / p95 |
| --- | ---: | ---: |
| Deliver a burst through the visible session and flush | 10 | 129.25 / 171.02 |
| Deliver the same burst while hidden | 10 | 29.29 / 36.65 |
| Reopen the hidden result through submission | 10 | 86.82 / 362.23 |
| Append one chunk to the transcript | 391 | 0.61 / 1.53 |
| Append, resize, lay out and force submission after each chunk | 391 | 16.97 / 31.20 |

The last two rows are a stress test that bypasses normal batching. The first three include the session. Hidden work avoids layout, leaving parsing, styling and layout of the unseen answer for reopening. Never add component medians together to predict end-to-end latency.

### Where a fully unseen reply spends its time

A [diagnostic run](https://github.com/kobadaidesu/NekoPane/actions/runs/50064251120) timed twelve consecutive intervals in each of ten reopens. The [individual samples](measurements/reopen.tsv) sum to the key-editor time after the first nine intervals and to the submission time after all twelve. Each sample uses the original question and the full unread answer. The probe checked the last line and copyable code after the 180 ms settling interval.

| Wall time during reopening | p50 / p95 (ms) |
| --- | ---: |
| Parse Markdown and find syntax spans | 17.58 / 21.86 |
| Style and prepare the storage edit | 4.78 / 5.55 |
| Replace characters in live text storage | 2.32 / 3.07 |
| Resize and set the responder | 14.76 / 22.93 |
| Bring the panel forward | 3.96 / 4.57 |
| From that call returning to observing the key editor | 8.98 / 173.37 |
| Entire invocation through key-editor readiness | **52.25 / 232.07** |
| Entire invocation through submission | **54.74 / 232.19** |

Parsing was the longest interval in nine trials. Parsing, styling and transfer together took 24.51 ms at p50. Their share of time to submission was 45.2% at p50, computed within each trial. The first trial took 232.19 ms, including 173.37 ms between ordering the panel front and observing the key editor. That interval includes callbacks and scheduling. These wall clocks cannot assign all of it to keyboard focus. AppKit can also lay out and draw inside earlier calls.

In a [second run](https://github.com/kobadaidesu/NekoPane/actions/runs/50065635278), submission took 75.60 / 202.10 ms. Parsing and resizing each led in five reopens. That job reported a [separate leak finding](../Benchmarks/leaks.md#why-we-keep-the-differential-gate). In a [repeat on main](https://github.com/kobadaidesu/NekoPane/actions/runs/50066401752), submission took 80.13 / 332.96 ms. Resizing led in six trials, parsing in three and the interval after bringing the panel forward in one. Across all three jobs, a faster parser alone cannot bring every case below 50 ms.

To repeat, run `"$(scripts/diagnostics.sh)" --panel-performance /tmp/nekopane-panel.json` on a disposable Mac desktop with a fresh output path. Read `reply.replayPhaseOrder` and `reply.replaySamples`. The normal build excludes these marks.

### Scanning code in a fully unseen answer

The [scanner](../Sources/NekoCore/Markdown/MarkdownStyles.swift) recognizes simple ASCII identifiers, integers and line comments directly. Quoted strings, decimals and non-ASCII words send the entire line through the existing regular expression. This keeps the ranges in UTF-16 units even when a comment contains Japanese text or emoji.

In [one Mac process](https://github.com/kobadaidesu/NekoPane/actions/runs/50067609717) we alternated the original expression (A) and the scanner with fallback (B). After ten visible and ten hidden trials, we ran twelve blocks of ABBA. Each of these [48 reopens](measurements/scanner.tsv) had a new question and 100,000 characters delivered entirely while hidden. The fixture contains 4,000 code rows and 11,997 syntax spans. The probe checked the active session, selected strategy, answer, copyable code and final marker.

| 24 adjacent pairs | Expression only | Scanner with fallback | Pairs faster with scanner |
| --- | ---: | ---: | ---: |
| Parse and locate syntax spans | 21.89 / 32.83 | 4.68 / 7.38 | 24 |
| Style the text | 5.40 / 8.50 | 5.50 / 8.21 | 14 |
| Entire invocation through key-editor readiness | 65.31 / 99.76 | 45.65 / 71.90 | 23 |
| Entire invocation through submission | 71.81 / 101.45 | 51.49 / 80.96 | 23 |

Submission exceeded 50 ms in 24 control trials and 14 scanner trials. This fixture favors the scanner. A line full of decimals incurs a preliminary check and still needs the expression. The [regression test](../Tests/NekoCoreTests/MarkdownTests.swift) for a 100,000-character identifier followed by a quoted argument covers a separate ICU limit. We changed the repeated word class to `[\w]*` after this comparison. That case does not occur in the timed fixture.

To reproduce the pairs, run the panel command above at [the comparison commit](https://github.com/kobadaidesu/NekoPane/commit/13b272618635b1bc205566518e4a2370418b3149) and read `reply.tokenComparison`. The current app has no strategy switch.

### When to resize the panel

In [the window experiments](../Benchmarks/resize.md) we split the resize into height measurement, the frame change and responder assignment. A faster height calculation can move work into the frame change. Resizing before rendering the answer can delay bringing the window forward. We kept the original order and tightened the [replay checks](../Sources/NekoPane/Diagnostics/PanelPerformance.swift) for keyboard focus, the active conversation and the final line.

### Reopening while a reply finishes

In a separate test the visible panel received the first 380 chunks (97,280 characters). The [probe](../Sources/NekoPane/Diagnostics/PanelPerformance.swift) allowed 180 ms for a 140 ms resize, flushed drawing and checked the visible prefix. It then hid the panel for eleven more chunks (2,720 characters). The timer starts at the next invocation. The probe required unchanged hidden text storage, a complete code block and the final marker in view.

| Same conversation, 21 trials each | Key editor | Frame submitted | Over 50 ms |
| --- | ---: | ---: | ---: |
| [Rebuild the transcript](https://github.com/kobadaidesu/NekoPane/actions/runs/50044765255) | 78.64 / 103.82 | 84.72 / 113.48 | 21 |
| [Apply the unread suffix](https://github.com/kobadaidesu/NekoPane/actions/runs/50047771455) | 22.56 / 40.61 | 32.32 / 49.94 | 1 |

Keeping the same text storage also lets a reader select an earlier passage, hide the panel and return to that selection at the same scroll position. The [native test](../Tests/NekoPaneTests/PanelTests.swift) checks this separately. A replacement from the server still replaces the current answer. Changing conversations rebuilds the transcript.

These were separate hosts. In the [same jobs](measurements/panel.tsv), the median empty-panel submission changed from 12.65 to 8.74 ms. The entire difference in the table cannot be attributed to the change. In the second job, all ten **fully unseen** replies still took over 50 ms to reopen, with a median of 67.84 ms and a maximum of 302.42 ms. Reusing the visible prefix cannot help when there is no prefix.

### Scroll cost

Each trial moves 48 points per display callback, 60 steps in each direction starting 4,800 points into the document. Interval CPU comes from the main thread’s CPU clock. The skipped-slot estimate compares each display-link timestamp with the previous target and period. Callback gaps use a separate wall clock. Other work on the desktop can delay a callback.

| 120 steps | Main-thread CPU per interval | Callbacks/s | Estimated skipped slots |
| --- | ---: | ---: | ---: |
| [Background on document tiles](https://github.com/kobadaidesu/NekoPane/actions/runs/50034268164) | 12.22 / 117.62 | 20.28 | 242 |
| [Paint the viewport](https://github.com/kobadaidesu/NekoPane/actions/runs/50035366662) | 7.37 / 11.72 | 56.25 | 8 |
| [Later direct-attribute build](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) | 7.21 / 10.74 | 57.60 | 5 |

The first run’s [separate controls](measurements/scroll.tsv) reached 52.17 and 58.54 callbacks/s when we disabled the code background. Two fully styled processes visited 230,540 and 179,429 layout fragments. The document’s dirty area sometimes covered thousands of offscreen paragraphs. Painting the background in a fixed viewport reduced both repeat counts to 3,080. The standalone repeats still varied from 37.89 to 48.62 callbacks/s, including a long scheduling gap. A forced flush after each scroll changed from 14.70 / 82.42 to 8.03 / 15.03 ms across the first two builds.

**The 8.33 ms budget remains open.** In the third run, 37 of 120 main-thread intervals exceeded it. A single-style control in the second run reached a CPU p95 of 7.62 ms. Profile syntax runs, paragraph layout and the compositor separately on a physical ProMotion display before claiming 120 fps. A refresh-rate cap only controls scheduling.

**Why keep the paragraph walk?** We [tested a shortcut](https://github.com/kobadaidesu/NekoPane/actions/runs/50050509858) at [`f488e13`](https://github.com/kobadaidesu/NekoPane/commit/f488e139cf3d6254fd01523e54905308a3ac8a40). When both viewport edges lie inside the same code fence, the background can skip the middle paragraphs. Both processes produced matching background pixels at all 81 scroll steps in a separate mixed document. During the timed scroll, the shortcut applied to zero of 480 draws in one process and 160 of 480 in the other.

Each process ran two rounds of walk, shortcut, shortcut, walk. Across [eight adjacent pairs](measurements/edge-lookup.tsv), the median of the per-trial CPU p50s went from 6.61 to 6.30 ms. The median of the p95s rose from 9.59 to 9.99 ms. Only three pairs improved at p95. We kept the existing walk. The next target is styled text layout.

### The first scroll in a fresh process

The [three jobs above](#recheck-on-the-010-development-build) also ran the [profile script](../scripts/profile_scroll.py) separately from the panel timings. Each process opened the same 100,000-character fixture, waited for expansion and performed six warm-up callbacks before the first 120-step scroll. The script ran the full background, two trials without the background and the full background again. [The per-process results](measurements/first-scroll.tsv) show a difference in elapsed time that the CPU counter misses.

| Six fresh processes per variant | Shortest maximum gap | Median maximum gap | Longest maximum gap |
| --- | ---: | ---: | ---: |
| With the code background | 583.48 ms | 849.62 ms | 933.72 ms |
| Without the background or its geometry walk | 19.54 ms | 60.17 ms | 114.32 ms |

In the six full trials no interval used more than 19.67 ms of main-thread CPU. Background drawing took 0.95 to 1.18 ms at p95. In three separate processes, the macOS `sample` tool found `CABackingStoreSynchronize` in 117 of 446, 161 of 591 and 120 of 563 main-thread samples. The stacks include a wait for Core Animation. They do not identify the layer or tie a sampled stack to a particular gap.

[Four comparisons of background drawing](../Benchmarks/scroll.md) exposed a false corner where TextKit stopped enumerating a continuous code block. With one extra check on an already laid-out neighbor, the first scroll’s median maximum gap fell from 647.29 to 36.06 ms across eight pairs. The second scroll’s median maximum rose from 20.31 to 24.49 ms. The change fixed 26 background images that differed from full-block drawing. Long gaps and the 8.33 ms CPU target still need work.

### Building the attributed text

[StyleBenchmark](../Benchmarks/StyleBenchmark.swift) uses a detached TextKit 2 text view. Each timed operation parses, styles and transfers text to storage. It excludes window layout and rendering. Each size gets a warm-up and 21 rounds. Every output must equal the expected attributed string. The 100,000-character case has 4,000 code rows and 11,997 syntax spans.

- [First comparison](https://github.com/kobadaidesu/NekoPane/actions/runs/50037134435) grouped adjacent lines within a code block. Styling changed from 67.35 / 105.41 to 58.07 / 68.85 ms. Total time changed from 101.13 / 155.42 to 101.68 / 122.98 ms. The total median barely moved.
- [Second comparison](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) applied a single attribute directly for each color. In the same process the dictionary control took 25.98 / 32.62 ms to style and 46.55 / 55.69 ms in total. Direct writes took 4.79 / 8.95 ms to style and 24.92 / 31.32 ms in total, faster in all 21 rounds. The control assumes a single known block, saving it a scan. The per-row control in this run also uses direct writes.

Compare methods inside each run. [Component results](measurements/components.tsv) include 256- and 4,096-character cases and all three phases. The choice preserves syntax on text outside the viewport, including rich selections.

## Local parsing and transport

The [comparison run](https://github.com/kobadaidesu/NekoPane/actions/runs/50028592411) used Rust 1.100.1, Python 3.13.17, websockets 16.0 and Codex CLI 0.178.0 in addition to Swift. See [all timings](measurements/components.tsv) and the [workflow](../.github/workflows/benchmarks.yml).

### Markdown

[The parser benchmark](../Benchmarks/Markdown.swift) divides 100,000 mixed-language characters into 391 updates of at most 256 characters. It alternates full and incremental parsing. All 21 pairs produced the same 4,919 final rows.

| Mode | Input bytes processed per run | Total p50 / p95 | Per-update p95 |
| --- | ---: | ---: | ---: |
| Reparse the entire prefix | 25,808,353 | 4,505.02 / 5,006.37 | 26.430 |
| Preserve completed lines and the open fence | 131,539 | 24.88 / 40.54 | 0.157 |

The full pass revisits every previous line. The incremental path can replace an unfinished preview without reparsing sealed paragraphs. Timing excludes network, styling and layout. Per-update p95 pools the 8,211 updates per strategy.

### Swift and Rust

[The interoperability experiment](../Benchmarks/Interop/) decodes 10,000 validated JSONL events in a 1,185,000-byte stream. Each case ran 25 times after warm-up with rotating order. The Rust C ABI includes bridging and copying decoded fields into a reusable Swift buffer.

| Decoder | 173-byte chunks | 64 KiB chunks |
| --- | ---: | ---: |
| Swift scanner and JSONSerialization | 62.83 / 85.48 | 58.54 / 105.05 |
| Rust scanner and Swift JSONSerialization | 64.76 / 87.63 | 61.04 / 103.91 |
| Swift scanner and JSONDecoder | 48.91 / 62.20 | 45.38 / 87.67 |
| Swift scanner and Rust serde_json | 9.33 / 15.19 | 6.23 / 11.44 |

The Swift scanner alone took a median 0.224 ms with small reads. Compared with the Swift scanner and JSONSerialization, the typed Rust decoder saved about 5.35 µs per event averaged across the small-read median runs. It handles one notification shape. We kept Swift for the app because no trace linked decoding to missed frames, and shipping Rust would require another compiler, two static-library slices and an unsafe boundary. Reconsider if production traces show decode queues building up.

### Codex transport and first text

We ran 31 trials per transport in alternating order. Each exercised two verified turns, a reconnect, resume and interrupt. The two short RPC rows summarize 31 per-process medians of 11 requests each. The provider returns scripted text over loopback. The clock for first text begins at `turn/start` and ends on the first agent delta.

| Operation | stdio | WebSocket over Unix socket |
| --- | ---: | ---: |
| Launch and initialize | 72.605 / 189.409 | 77.664 / 167.482 |
| Empty `thread/loaded/list` | 0.156 / 0.293 | 0.207 / 0.408 |
| `account/read` | 1.323 / 2.594 | 1.263 / 2.372 |
| First local text delta | 26.191 / 132.012 | 24.102 / 38.747 |
| Reconnect and resume | 66.328 / 199.437 | 15.857 / 34.347 |

The Unix socket can reconnect to the existing server. Closing stdio ends its child, so this comparison includes a restart. The app keeps stdio for its simple lifetime and low per-request cost. The [protocol notes](codex-probe.md) cover the handshake, cancellation race and Linux replication. These numbers include the Python client and the real CLI. Live ChatGPT sign-in, internet latency, inference and remote time to first token remain unmeasured.
