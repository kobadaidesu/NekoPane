# Resizing before an unread answer appears

In [ten reopens after the scanner change](https://github.com/kobadaidesu/NekoPane/actions/runs/50069459094), parsing took 5.29 / 10.72 ms at p50 / p95. Resizing the panel and setting the responder took 24.915 / 65.499 ms and led in all ten trials. We split the latter interval to see whether avoiding any of its work would get the answer on screen sooner.

## Deferring display and limiting height

We used the same [100,000-character code fixture](../docs/Benchmarks.md#scanning-code-in-a-fully-unseen-answer). Each answer arrived entirely while the panel was hidden. [This job](https://github.com/kobadaidesu/NekoPane/actions/runs/50072393549) ran on macOS 26.7.3 arm64, Swift 6.3.3, three logical CPUs and a 60 Hz 1× display. We kept the ten visible and ten hidden trials, then ran 24 groups of three in one process. Each of the six possible orders ran four times.

- **Current** measures the required height, then resizes the hidden panel with immediate display requested.
- **Defer display** passes `display: false` during that resize.
- **Limit height** counts hard line breaks in text storage. If even one point per break would fill the available height, it skips measuring the top of the document. It still requests immediate display.

The [72 observations](../docs/measurements/resize.tsv) include each of the twelve intervals and the three parts of the resize interval. Height includes the controls and target geometry. Key-editor readiness requires a visible, editable first responder. Submission ends at the client flush. The probe checked session identity after the flush, then the code and visible last line after 180 ms. All three paths produced the same settled window frame. Each cell shows nearest-rank p50 / p95 wall time in milliseconds.

| Interval | Current | Defer display | Limit height |
| --- | ---: | ---: | ---: |
| Determine height and target | 11.17 / 16.97 | 8.14 / 13.09 | 0.50 / 1.22 |
| Set frame | 27.41 / 47.63 | 26.23 / 40.97 | 35.94 / 60.59 |
| Resize through responder | 38.47 / 65.73 | 34.55 / 52.10 | 36.36 / 62.17 |
| Full invocation through key editor | 76.91 / 123.09 | 72.80 / 112.66 | 87.03 / 115.37 |
| Full invocation through submission | 90.54 / 134.96 | 85.30 / 112.73 | 93.75 / 132.23 |

Limiting height saved time in the measurement step in all 24 groups. Frame changes then took longer in 15 groups. Submission improved in just 11. Deferring display improved submission in 14 groups, including seven of eight when it ran last, three of eight when second and four of eight when first. Even the height calculation, which precedes the display choice, differed between the first two columns. We kept the original behavior. Cross-run comparisons would conflate these differences with changes in host load.

To repeat on a disposable Mac, use [the comparison revision](https://github.com/kobadaidesu/NekoPane/commit/6feb9b3ec56ac01715125a85c65be4f2f9d7e1db) and run `"$(scripts/diagnostics.sh)" --panel-performance /tmp/nekopane-resize.json` with a fresh output path. Read `reply.resizeComparison`.

## Set the frame before rendering the answer

We had assumed the resize itself was expensive. If the cost depends on the text already in the view, moving the resize earlier might help. A [second job](https://github.com/kobadaidesu/NekoPane/actions/runs/50075037142) ran the same balanced design in a fresh process. Its [first 72 measurements](../docs/measurements/presize.tsv) cover three paths.

- **Current** renders the answer and then applies the new frame.
- **Early** applies the frame while the transcript contains only the question. It still measures the resulting transcript.
- **Early with limit** applies the same frame and skips the later document height measurement.

Both early paths required a single question with a completely unread answer and automatic panel height. They counted at least twice the panel height in line breaks before assuming the text would fill the available space. In this renderer a closing fence can omit a row, and two consecutive rows cannot both be closing fences. Each remaining row needs at least one point.

The early frame call is inside `prepareAnswer`. We added that interval to `resizeAndResponder` for each reopen before computing percentiles. This includes both the line count and any earlier window work. All paths checked the active session and usable editor at submission, then code and the last line immediately and after 180 ms. The final check covered geometry and content. It did not retest the first responder. The measurements exclude the inspection calls after the flush.

| Interval | Current | Early | Early with limit |
| --- | ---: | ---: | ---: |
| Preparation and resizing together | 20.04 / 66.16 | 8.91 / 27.68 | 3.27 / 6.42 |
| Order the panel front | 5.23 / 13.71 | 19.18 / 57.04 | 25.23 / 60.07 |
| Full invocation through key editor | 50.97 / 133.09 | 59.62 / 144.58 | 55.17 / 151.79 |
| Full invocation through submission | 53.07 / 137.05 | 60.41 / 147.52 | 60.92 / 162.57 |
| Submissions over 50 ms out of 24 | 17 | 18 | 16 |

Preparation and resizing got faster in 23 and 24 groups respectively. Ordering the panel front took longer in every group for both early paths. The first path improved submission in 11 groups and the second in 12. Measuring only the resize would have missed the cost of ordering the window.

This run completed the panel trials. In a separate, later step the VS Code extension timed out before the Swift probe reported an unavailable editor. See the [editor startup check](https://github.com/kobadaidesu/NekoPane/pull/58). This job provides no editor round-trip result.

## Verify that the editor stays usable

The [repeat](https://github.com/kobadaidesu/NekoPane/actions/runs/50077305011) used the same orders and added a check for the same session and an editable, visible first responder after settling. All 72 reopens passed both sets of checks. The separate editor step completed both Go exchanges and all 50 system shortcuts.

| Interval | Current | Early | Early with limit |
| --- | ---: | ---: | ---: |
| Preparation and resizing together | 19.68 / 52.80 | 8.31 / 15.97 | 2.31 / 6.19 |
| Order the panel front | 4.67 / 14.89 | 16.50 / 32.73 | 20.36 / 43.59 |
| Full invocation through key editor | 47.98 / 103.42 | 50.98 / 86.75 | 45.71 / 94.26 |
| Full invocation through submission | 49.24 / 111.72 | 51.36 / 86.96 | 46.62 / 94.34 |
| Submissions over 50 ms out of 24 | 11 | 13 | 11 |

Both alternatives improved preparation and resizing in all 24 groups. Bringing the window forward took longer in 23 and 24 groups. Submission improved in 14 and 13 groups. Across [both runs](../docs/measurements/presize.tsv), each alternative improved submission in 25 of 48 groups. The p95 moved in opposite directions across runs. Neither result justifies a special path for a single long unread answer.

We kept the original order. The [regular probe](../Sources/NekoPane/Diagnostics/PanelPerformance.swift) now checks the editor, session, code and final line after the initial flush and after settling on hidden replay. The marker check can trigger layout outside the timer. Physical display timing remains unmeasured.

To repeat, run the same command as above at the [early resize revision](https://github.com/kobadaidesu/NekoPane/commit/971089610a51ad1a28872b9806803bce9c70d9f1) and the [settled focus revision](https://github.com/kobadaidesu/NekoPane/commit/e2586105d440c98a313e3372ebb90113bf9a3bf2). Read `reply.resizeComparison`. The ordinary diagnostic build omits the strategy switches.
