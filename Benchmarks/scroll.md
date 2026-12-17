# Pauses on the first scroll through a long code block

Six [fresh runs](../docs/Benchmarks.md#the-first-scroll-in-a-fresh-process) each had a callback gap of at least 583 ms. Disabling both background painting and paragraph lookup removed these long pauses. We separated the two operations to find out which mattered.

Each experiment used a release diagnostic executable on a hosted macOS 26.7.3 arm64 machine, Apple Swift 6.3.3, at 60 Hz and 1× backing scale. Each launch opened a panel, streamed the same 100,000 characters, checked the code and the last line, then scrolled twice. Each pass started 4,800 points into the answer and allowed six callbacks to settle. It moved by 48 points each callback, 60 steps in each direction. The viewport measured 635 × 416 points.

We report the longest interval between callbacks in each pass. Tables show the nearest-rank p50 and p95 of these maxima in milliseconds across processes. With six or eight processes the p95 is the maximum. A gap includes time waiting for the next callback. Actual frame presentation requires separate measurement on a physical display.

## Separate the paragraph walk from the fill

The [first experiment](https://github.com/kobadaidesu/NekoPane/actions/runs/50065635278) kept the paragraph walk in every condition. We switched the fill independently during setup and scrolling. Setup includes streaming, the initial jump and the six warm-up callbacks before the first pass. [All 48 passes](../docs/measurements/backdrop-timing.tsv) performed 120 draws and visited 3,080 layout fragments each. The job also reported a [separate memory finding](leaks.md#why-we-keep-the-differential-gate).

| Fill during setup | Fill during scrolling | First pass | Second pass | First passes over 500 ms |
| --- | --- | ---: | ---: | ---: |
| Yes | Yes | 646.84 / 728.67 | 20.35 / 28.24 | 4 of 6 |
| No | Yes | 665.37 / 1,004.45 | 26.35 / 711.20 | 6 of 6 |
| Yes | No | 20.29 / 49.93 | 20.33 / 40.56 | 0 of 6 |
| No | No | 20.24 / 52.07 | 20.19 / 47.37 | 0 of 6 |

The ten long first-pass gaps followed step four, five or six. Only one second pass had a gap above 500 ms. During these eleven gaps the main thread used at most 11.84 ms of CPU per interval. The association with filling during the scroll warrants testing the drawing method. These timings cannot identify which system component waited or why.

## Replace only the offscreen corners

We then replaced a rounded path with a clipped rectangle when the viewport hid both eight-point arcs. In [the second experiment](https://github.com/kobadaidesu/NekoPane/actions/runs/50068535187), we alternated the order in eight adjacent pairs of new processes. [Every candidate pass](../docs/measurements/backdrop-paint.tsv) used 80 rectangles and 40 rounded paths. The control always used 120 rounded paths.

| Paint method | First pass | Second pass | First passes over 500 ms |
| --- | ---: | ---: | ---: |
| Original | 1,080.43 / 1,720.93 | 35.06 / 199.05 | 7 of 8 |
| Clip when both arcs lie outside | 79.06 / 1,188.62 | 29.15 / 134.11 | 4 of 8 |

The longest gap improved in seven first-pass pairs and three second-pass pairs. Half the candidate processes still paused for over half a second.

For a separate visual check, we compared direct drawings of the background at 55 positions, including jumps, in two adjacent code blocks with wrapped lines and surrounding prose. We used both light and dark mode at 635 × 300 points at 1× and 409 × 260 points at 2×. All 220 bitmaps matched, including 121 where a rectangle replaced a rounded path. This checks only background pixels. It excludes text, window compositing and physical Retina output.

## Test the effect of drawing the background

We had assumed the shape or the time to find its corners explained the pause. If so, filling one straight rectangle throughout the scroll should remove it. A separate control still visits the paragraphs but lets Core Animation composite a tint layer. A fourth control asks AppKit for an explicit backing layer while keeping every rounded path. Each comparison uses the same single, long code block. The forced rectangle and single tint are controls for that document only.

In the [third experiment](https://github.com/kobadaidesu/NekoPane/actions/runs/50071388707) we ran three orders of the four conditions and each order in reverse. AppKit had already supplied a layer in all 24 processes. Explicit backing changes the view’s request for a layer. The single tint layer kept its own rounded corners. After each pass we checked its placement and two pixels in an isolated layer rendering.

| Six processes each | First pass | Second pass | First passes over 500 ms |
| --- | ---: | ---: | ---: |
| Original | 582.49 / 976.32 | 19.85 / 52.74 | 4 of 6 |
| Request explicit backing | 90.62 / 861.67 | 20.20 / 92.14 | 3 of 6 |
| Force a rectangle during the scroll | 20.84 / 66.93 | 20.41 / 756.71 | 0 of 6 |
| Composite a separate tint layer | 29.39 / 66.79 | 20.29 / 36.88 | 0 of 6 |

All [48 passes](../docs/measurements/backdrop-layers.tsv) visited the same 3,080 fragments. The rectangular control had one long second-pass gap. Neither alternative proves that every pause comes from drawing rounded corners. Neither meets an 8.33 ms CPU budget at p95 throughout.

**Why only 80 rectangles?** TextKit can end its viewport range just beyond the bottom edge of the view. In 40 draws per pass, the block found so far ended close enough that an eight-point corner could enter the view. The next fragment was already in the enumeration. Each time, its code group matched, its layout was available and its frame began exactly where the last one ended. Changing the paint method alone left those 40 cases untouched.

## Follow a continuing code block across the viewport edge

The [last comparison](https://github.com/kobadaidesu/NekoPane/actions/runs/50073561603) used the same alternating pairs as the second experiment. When the block ended zero to five points below the viewport, the candidate inspected one more fragment. It used that fragment only when TextKit had already laid it out, the code group matched, and the text ranges and frames touched. It kept both real corners round. It used a clipped rectangle when neither corner could be seen.

[Each candidate pass](../docs/measurements/backdrop-extended.tsv) included one more fragment in 40 draws and used 120 rectangles. Both versions visited 3,080 fragments. Each launch still checked the copied code and visible last line.

| Paint method | First pass | Second pass | First passes over 500 ms |
| --- | ---: | ---: | ---: |
| Original | 647.29 / 1,271.47 | 20.31 / 37.27 | 7 of 8 |
| Check one neighbor and clip the interior | 36.06 / 148.74 | 24.49 / 228.98 | 0 of 8 |

All eight pairs had a shorter maximum gap on the first pass. Intervals over 50 ms fell from 22 to five out of 960. The second pass went the other way. Only two of eight maxima improved and the candidate had six intervals over 50 ms against zero for the original. The median of the first-pass p95 main-thread CPU times changed from 11.31 to 10.33 ms. The cost of text layout and display still matters at 120 Hz.

For the [visual comparison](../docs/measurements/backdrop-appearance.tsv) we drew a reference using the full frame of each code block after laying out every paragraph. We repeated the second experiment’s 220 bitmap checks against that reference. The original differed in 26. The candidate matched all 220, including 26 draws with a continuation and 132 draws with a clipped rectangle. These samples do not cover every text boundary. A different block starting just beyond the viewport may still have up to three points of padding outside the enumerated range.

We kept the [bounded check](../Sources/NekoPane/Transcript/TranscriptView.swift) for the corrected edges and the improvement on first scroll. The [regression test](../Tests/NekoPaneTests/TranscriptTests.swift) moves one point at a time inside a single code block. It compares both outer pixel rows to the middle. The [original failed at four of 24 positions](https://github.com/kobadaidesu/NekoPane/actions/runs/50074436416). The [fix passed all 24](https://github.com/kobadaidesu/NekoPane/actions/runs/50074973107).

## Repeat the comparisons

Use a disposable Mac desktop. At each linked revision, run these commands in a clean checkout. Each opens a series of test panels. The scripts write synthetic timing data to a fresh directory.

```sh
panel=$(scripts/diagnostics.sh)
output=$(mktemp -d)
python3 scripts/backdrop_timing.py "$panel" "$output"
ls -l "$output"
```

| Revision | Output |
| --- | --- |
| [Setup and scrolling](https://github.com/kobadaidesu/NekoPane/commit/3dc333629b04f48e40d52d5121127ca8198231f6) | `backdrop-timing.json` |
| [Rounded path and clipped interior](https://github.com/kobadaidesu/NekoPane/commit/d21cc4036b34665bb4f2a00a554efedd9644fdac) | `backdrop-paint.json` and `backdrop-appearance.json` |
| [Backing and compositing](https://github.com/kobadaidesu/NekoPane/commit/f7defbb172ef3a5a5560bdb3b1a4c860744f9a8d) | `backdrop-layers.json` |
| [Continuation and full block reference](https://github.com/kobadaidesu/NekoPane/commit/7343564d2b17e1c1b75123ef4623662742386d63) | `backdrop-paint.json` and `backdrop-appearance.json` |

Each revision contains its own driver. The regular [profile](../scripts/profile_scroll.py) still runs the full, no-background, single-style and sampling controls.
