#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library -I Sources/CSQLite \
    Sources/NekoCore/Context.swift Sources/NekoCore/Conversation.swift Sources/NekoCore/HistoryStore.swift \
    Benchmarks/History.swift -o .build/history-benchmark
.build/history-benchmark
