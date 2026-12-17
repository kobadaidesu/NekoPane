#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
args=(--scratch-path .build/diagnostics -c release -Xswiftc -DNEKOPANE_DIAGNOSTICS)
swift build "${args[@]}" --product NekoPane >&2
echo "$(swift build "${args[@]}" --show-bin-path)/NekoPane"
