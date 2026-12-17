# Check memory after repeated long answers

Use a Mac with a desktop session, Xcode 26 and Python 3.11 or later. Run the commands at the repository root. The panel will appear and disappear repeatedly.

```sh
panel=$(scripts/diagnostics.sh)
python3 Benchmarks/leaks.py "$panel"
python3 Benchmarks/leaks.py "$panel" --stack-logging
```

Each [measurement](leaks.py) starts its own diagnostic child. The child uses temporary settings, synthetic text and a disposable database. It registers no global shortcuts. The second command enables malloc stack logging in the child. This changes allocation sizes and timing. Compare results within each configuration.

1. Open a temporary conversation, stream 100,000 characters in 391 chunks and hide the panel. The probe verifies the stored answer, the full code block and the last line’s position before hiding.
2. After two seconds, read the live `leaks` totals and write a private baseline memory graph. The child waits for a byte on standard input before the next reply.
3. Repeat ten times with new conversations in the same process. A weak reference must show that each prior session went away. This detects a session kept alive by an application reference, which the allocator can still consider reachable.
4. Wait two seconds and collect the final totals. Use `leaks -diffFrom` to count new findings relative to the graph. A simple subtraction can hide new allocations when earlier ones disappear.

A successful scan prints aggregate counts and byte totals. Exit **0** means no new findings, **1** means new findings and **2** means the run was invalid. A missing graph, incomplete answer, retained session or unclean shutdown invalidates the run. The tool removes its temporary directory and never publishes graph contents. Do not attach memory graphs or allocation logs to public bug reports.

## Why we compare the same process

On the [hosted Mac](../docs/Benchmarks.md), a [minimal AppKit control](https://github.com/kobadaidesu/NekoPane/actions/runs/50044711326) already reported 288 allocations totaling 18,816 bytes with logging enabled. An idle NekoPane process reported 287 and a separate process with one long answer reported 288. Those counts alone cannot show whether repeated answers cause growth.

The [first differential run](https://github.com/kobadaidesu/NekoPane/actions/runs/50049032208) found nine new allocations totaling 144 bytes without logging. [Two batches with logging](https://github.com/kobadaidesu/NekoPane/actions/runs/50052265959) produced 38 new allocations totaling 1,216 bytes followed by 31 totaling 992 bytes. The earlier jobs failed their strict checks.

## Narrowing the source

[Six fresh processes](https://github.com/kobadaidesu/NekoPane/actions/runs/50054367216) used malloc stack logging on macOS 26.7.3, arm64. Each row is one comparison after one answer and ten further answers. The original panel called `scrollRangeToVisible` with a zero-length range at the end of the text during layout.

| Change from the original panel | New findings | Bytes |
| --- | ---: | ---: |
| Original | 32 | 1,024 |
| Skip custom code backgrounds | 37 | 1,184 |
| Skip the code and final geometry check | 36 | 1,152 |
| Also skip automatic following | 0 | 0 |

All 105 allocation traces in the first three rows included `TranscriptView.layout`, an AppKit content-height update, TextKit's estimate of the text container size and enumeration of text elements. The fourth row lost the ability to follow the answer. It served as a control only.

Two other processes used a plain text view in a scroll view. They replaced the entire string four times per answer with increasingly long prefixes. TextKit 2 yielded one new 32-byte finding in a different viewport path. The legacy text system yielded none. Those two controls used different editing operations from the panel. They cannot establish whether switching text systems would help.

## Keeping the latest line visible

[The next run](https://github.com/kobadaidesu/NekoPane/actions/runs/50056842463) tried six alternatives with the original code background and final geometry check. Each process logged allocations and verified that its previous temporary session was gone after the next answer. The results cover ten further answers in each process that completed.

| Method | New findings | Bytes |
| --- | ---: | ---: |
| Scroll the clip view to the current document height | Incomplete | — |
| Lay out the text view first, then scroll the clip view | 0 | 0 |
| Ask the text view to scroll to the end of the document | 46 | 1,472 |
| Scroll the last composed character into view | 29 | 928 |
| Lay out the text view first, then request the end range | 37 | 1,184 |
| Ensure layout of the entire document, then request the end range | 67 | 2,144 |

The first process failed to signal readiness. It supplied no usable count. The second was the only method that completed with zero new findings. The [measurement table](../docs/measurements/allocations.tsv) retains the initial counts as well as the differences. Empty results carry an explicit `invalid` label.

### A second workload exposed a missing line

The [first clip-view implementation](https://github.com/kobadaidesu/NekoPane/actions/runs/50058362432) passed both differential scans on the code fixture. It still [failed a different test](https://github.com/kobadaidesu/NekoPane/actions/runs/50058362405) with 5,000 Japanese paragraphs. A string ending in an emoji without a trailing newline, resuming with End, and finishing the answer all produced an empty rectangle for the last marker.

[Checking after 80 ms](https://github.com/kobadaidesu/NekoPane/actions/runs/50058962979) exposed gaps of 66, 66 and 55 points between the viewport and the actual document bottom. Waiting left all three gaps unchanged. The old range request then moved the viewport to the bottom in each case. A complete answer in memory and a positive scroll position were insufficient evidence of a visible last line.

### Follow the revised document height

When following is active, [TranscriptView](../Sources/NekoPane/Transcript/TranscriptView.swift) now completes pending layout, reads the document height and moves the clip view if needed. The last viewport can change that height. The view allows one correction in the same layout pass. Scrolling away to read an earlier line suspends both moves.

The [native regression test](https://github.com/kobadaidesu/NekoPane/actions/runs/50059447907) passed all three markers immediately and after 80 ms. It also preserved the selection and reading position while more text arrived. The [code fixture](https://github.com/kobadaidesu/NekoPane/actions/runs/50059447924) completed eleven answers in each mode. The ordinary scan held at 191 findings totaling 9,472 bytes and the logged scan at 289 totaling 18,848 bytes. Both differences were zero.

We repeated both modes on the [integrated branch](https://github.com/kobadaidesu/NekoPane/actions/runs/50060825780) and [main](https://github.com/kobadaidesu/NekoPane/actions/runs/50062218550). All four processes released the previous temporary sessions. Each ordinary scan stayed at 289 findings totaling 14,432 bytes. The logged scans stayed at 289 totaling 18,848 bytes and 288 totaling 18,752 bytes respectively. Each comparison with its own first reply found zero new leaks.

The result applies to new findings in the code workload, on this Mac, after the first reply. The Japanese test checks visible geometry separately. Neither demonstrates that the entire process is free of leaks.

## Why we keep the differential gate

A [subsequent experiment](https://github.com/kobadaidesu/NekoPane/actions/runs/50065635278) failed the ordinary scan. The live counts after one and eleven answers were both 192 findings totaling 9,552 bytes. Comparing the last state against the first memory graph reported **96 new findings totaling 4,800 bytes**. The logged scan in the same job reported zero new findings. The extra scroll controls in this experiment were inactive during the scans.

Both modes passed in the [preceding job](https://github.com/kobadaidesu/NekoPane/actions/runs/50064251120) and [a repeat on main](https://github.com/kobadaidesu/NekoPane/actions/runs/50066401752). The failed observation remains in the [allocation table](../docs/measurements/allocations.tsv). Equal totals can hide a change in which objects the tool reports. The original scan reads the live baseline and writes a graph in separate calls. These observations alone cannot attribute the change to the ten additional replies.

### Compare frozen snapshots in both directions

We captured two memory graphs, A and B, from the same process while it waited after the first answer. We captured a third graph after ten more answers. The [first run](https://github.com/kobadaidesu/NekoPane/actions/runs/50068148040) returned no usable summary when the same path served as both inputs to `leaks`. We kept that row as invalid and used a byte-for-byte copy at a second path for the control.

In the [repeat](https://github.com/kobadaidesu/NekoPane/actions/runs/50069884351), eight fresh processes each completed eleven answers without stack logging. All [72 comparisons](../docs/measurements/heap-comparisons.tsv) reported zero new findings.

| Comparison within each process | Number per process |
| --- | ---: |
| Live process against A, before and after replay | 2 |
| A against its copy | 1 |
| A and B in both directions before replay | 2 |
| Final against A twice, A against final, final against B | 4 |

Within each process, all three graphs had the same counts by allocation size. The table records those sizes in bytes followed by their counts. Across processes, **before replay**, two started with 193 findings totaling 9,632 bytes and two with 289 totaling 14,432 bytes. That difference equals the earlier 96 findings and 4,800 bytes. It shows that totals this far apart can occur before the additional answers. The earlier failure concerned a single process and lacks allocation traces. Its cause remains open. The regular check still fails on any new finding.

To repeat on a disposable Mac, use [the comparison revision](https://github.com/kobadaidesu/NekoPane/commit/c54d68159b892bc9196190cb4324799b3a3de10a) and run `python3 Benchmarks/heap_identity.py "$(scripts/diagnostics.sh)"` once per process. Only aggregate counts leave the temporary directory. The regular workflow retains the two live checks above.
