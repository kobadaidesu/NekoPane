#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
    Sources/NekoCore/Markdown/*.swift Benchmarks/Markdown.swift -o .build/markdown-benchmark
.build/markdown-benchmark "$@"
