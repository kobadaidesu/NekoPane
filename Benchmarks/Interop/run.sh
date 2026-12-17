#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/../../.build/interop"
mkdir -p "$out"
uname -sm
uptime
swiftc --version
rustc --version
cargo build --release --locked --target-dir "$out"
swiftc -swift-version 6 -O -whole-module-optimization -import-objc-header scanner.h main.swift "$out/release/libinterop.a" -o "$out/bench"
"$out/bench" "$@"
