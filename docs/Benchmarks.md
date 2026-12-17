# NekoPane performance on macOS

On a hosted Mac, a warm, empty panel usually accepted input and submitted a frame within 50 ms. A 100,000-character answer that arrived entirely while hidden took longer to reopen. These cases use different amounts of work. The results below keep them separate.

We ran the comparisons on 17 December 2026 on GitHub Actions `macos-26`, macOS 26.7.3, arm64, three logical CPUs, Xcode 26.6 and Apple Swift 6.3.3. The panel jobs had a **60 Hz, 1×** display. Panel diagnostics use a release build with `NEKOPANE_DIAGNOSTICS`, a disposable profile and a synthetic provider. Standalone Swift benchmarks use `-O`. Independent jobs can see very different host loads.

Times in the tables are **p50 / p95 in milliseconds** unless stated otherwise. Percentiles use the nearest rank. With 10 or 11 observations the p95 is the maximum. The linked TSV files include sample counts, extrema, workflow run numbers and PR head commits. GitHub Actions tests the proposed merge with the base at the time of the run.

## From invocation to a usable editor

The [panel probe](../Sources/NekoPane/Diagnostics/PanelPerformance.swift) starts the clock at `invoke()`. A warm trial uses the same empty temporary chat, hides the panel between calls and discards five warm-ups. The key-editor milestone requires a visible key panel with its editor first responder. Submission includes layout, `displayIfNeeded` and `CATransaction.flush()`. It omits the OS hotkey path and physical scanout.

| Revision and run | Key editor, 200 calls | Frame submitted, 200 calls | Submissions over 50 ms |
| --- | ---: | ---: | ---: |
| [Initial recorder](https://github.com/kobadaidesu/NekoPane/actions/runs/50029222574) | 19.46 / 52.66 | 23.68 / 56.76 | 15 |
| [Retain the warm view](https://github.com/kobadaidesu/NekoPane/actions/runs/50030666774) | 11.58 / 33.31 | 15.23 / 33.76 | 1 |
| [Direct attributes](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) | 8.70 / 23.50 | 11.01 / 26.03 | 1 |

Keeping the transcript, draft selection and pet pose avoids reconstructing an unchanged chat. The third row includes other changes and a different runner. Its slowest submission was 145.60 ms. The 50 ms goal holds at p95 in the latter two runs. It does not hold for every invocation.

[Display-paced trials](../Sources/NekoPane/Diagnostics/DisplayTrial.swift) make a second check without forcing a draw. In the third run, across 30 calls the first eligible callback arrived in 15.82 / 34.16 ms. Its predicted presentation target was 31.63 / 46.77 ms. A callback and its prediction do not establish when light left the display. See the [panel measurements](measurements/panel.tsv) for the spread across runs.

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

The last two rows are a stress test that bypasses normal batching. The first three include the session. Hidden work avoids layout, leaving parsing, styling and layout of the unseen answer for reopening. Never add component medians together to predict end-to-end latency. A useful next trace separates TextKit’s first viewport, scrolling to the end and window submission on the same invocation.

### Scroll cost

Each trial moves 48 points per display callback, 60 steps in each direction starting 4,800 points into the document. Interval CPU comes from the main thread’s CPU clock. The skipped-slot estimate compares each display-link timestamp with the previous target and period. Callback gaps use a separate wall clock. Other work on the desktop can delay a callback.

| 120 steps | Main-thread CPU per interval | Callbacks/s | Estimated skipped slots |
| --- | ---: | ---: | ---: |
| [Background on document tiles](https://github.com/kobadaidesu/NekoPane/actions/runs/50034268164) | 12.22 / 117.62 | 20.28 | 242 |
| [Paint the viewport](https://github.com/kobadaidesu/NekoPane/actions/runs/50035366662) | 7.37 / 11.72 | 56.25 | 8 |
| [Later direct-attribute build](https://github.com/kobadaidesu/NekoPane/actions/runs/50040025189) | 7.21 / 10.74 | 57.60 | 5 |

The first run’s [separate controls](measurements/scroll.tsv) reached 52.17 and 58.54 callbacks/s when we disabled the code background. Two fully styled processes visited 230,540 and 179,429 layout fragments. The document’s dirty area sometimes covered thousands of offscreen paragraphs. Painting the background in a fixed viewport reduced both repeat counts to 3,080. The standalone repeats still varied from 37.89 to 48.62 callbacks/s, including a long scheduling gap. A forced flush after each scroll changed from 14.70 / 82.42 to 8.03 / 15.03 ms across the first two builds.

**The 8.33 ms budget remains open.** In the third run, 37 of 120 main-thread intervals exceeded it. A single-style control in the second run reached a CPU p95 of 7.62 ms. Profile syntax runs, paragraph layout and the compositor separately on a physical ProMotion display before claiming 120 fps. A refresh-rate cap only controls scheduling.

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
