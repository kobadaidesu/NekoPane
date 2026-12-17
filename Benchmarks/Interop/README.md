# Should Codex streaming use Rust?

Keep the shipping client in Swift for now. Rust decoded a burst of 10,000 deltas faster on Linux. Moving only the newline scan produced no clear gain across the full stream. The typed decoder saved about 3 to 5 µs per event on average across the median runs. We have no evidence that this changes the first visible frame on a Mac.

The prototype handles one notification shape. An app implementation would need fallback handling for other messages, malformed input, and large packets. It would add a second compiler, static libraries for each Mac architecture, and an unsafe C boundary. Revisit this choice if a native trace shows decoding delaying a visible update.

## Reproduce

With Swift 6 and stable Rust installed, run these commands from the repository root. Only this experiment uses Cargo. The first build downloads the dependencies in `Cargo.lock`.

```sh
bash Benchmarks/Interop/run.sh
.build/interop/bench --profile
```

A sample replays a 1,185,000-byte JSONL stream in memory through one reader. The fixture splits 10,000 Codex `item/agentMessage/delta` notifications across 173-byte chunks or 64 KiB bursts. It includes Japanese text, emoji, newlines, and escaped quotes. Every sample checks the event count and a checksum of all delimiters. Each decode sample also verifies routing IDs and the exact 100,000-character answer. No process launch, model inference, I/O, or rendering enters the timer.

The scan test measures delimiter discovery. The decode test includes framing, decoding, validation, and appending text. Swift uses `memchr` and `JSONSerialization` as in the client. Two variants change one step to `firstIndex` or `JSONDecoder`. The Rust scanner borrows each batch over a C ABI and returns offsets. The Rust decoder keeps the Swift scanner and uses `serde_json` per line. It copies the decoded fields into a reusable Swift buffer. Both Rust variants include the boundary cost.

## Measurements

Debian 13 x86_64, AMD EPYC 9V74, four CPUs of quota, Swift 6.4.4 with `-O`, Rust 1.100.1 release. Each variant ran once to warm up, then 25 times in rotating order. All checks passed. Values are milliseconds per stream with nearest-rank percentiles.

| Test | 173 B p50 / p95 | 173 B min to max | 64 KiB p50 / p95 | 64 KiB min to max |
| --- | ---: | ---: | ---: | ---: |
| Scan firstIndex | 0.930 / 1.090 | 0.739 to 1.279 | 0.509 / 0.656 | 0.491 to 0.657 |
| Scan Swift | 0.139 / 0.157 | 0.100 to 0.180 | 0.067 / 0.082 | 0.066 to 0.095 |
| Scan Rust | 0.345 / 0.406 | 0.258 to 0.413 | 0.076 / 0.142 | 0.075 to 0.152 |
| Decode firstIndex | 48.15 / 61.98 | 35.16 to 66.32 | 38.65 / 57.10 | 29.76 to 59.60 |
| Decode Swift | 54.50 / 59.99 | 31.63 to 60.36 | 39.15 / 57.76 | 29.87 to 57.83 |
| Decode Rust scan | 54.78 / 73.72 | 35.23 to 80.75 | 39.41 / 62.91 | 29.74 to 62.91 |
| Decode Codable | 45.67 / 62.96 | 38.49 to 62.98 | 40.59 / 60.64 | 33.54 to 63.25 |
| Decode Rust JSON | 8.06 / 12.82 | 6.35 to 12.91 | 5.86 / 9.61 | 5.21 to 12.29 |

Other builds shared this machine. A second 25-sample run showed CPU throttling. Swift and Rust JSON medians were 37.11 and 7.40 ms at 173 bytes, then 50.29 and 8.84 ms at 64 KiB. The full Swift runs varied too much to rank the scanners by decode time. Two separate instrumented replays attributed 90% to 97% of Swift time to JSON decoding and field validation. The Swift delimiter scan alone took under 0.3% of the median decode time.
