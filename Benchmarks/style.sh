#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed '/^import NekoCore$/d' Sources/NekoPane/Transcript/TranscriptStyle.swift Benchmarks/StyleBenchmark.swift \
    > "$work/TranscriptStyle.swift"
swiftc -parse-as-library -swift-version 6 -O -whole-module-optimization Sources/NekoCore/Markdown/*.swift \
    "$work/TranscriptStyle.swift" -o "$work/StyleBenchmark"
"$work/StyleBenchmark"
