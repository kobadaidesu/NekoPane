#!/bin/bash
set -euo pipefail
: "${RUNNER_TEMP:?Use a disposable runner}"
: "${GITHUB_ENV:?Expected a GitHub Actions environment}"
prefix="$RUNNER_TEMP/codex"
npm install --prefix "$prefix" --ignore-scripts --no-audit --no-fund @openai/codex@0.178.0
cli=$(find "$prefix/node_modules/@openai" -type f -name codex -print -quit)
test -x "$cli"
"$cli" --version
echo "NEKOPANE_TEST_CODEX=$cli" >> "$GITHUB_ENV"
dirname "$cli" >> "$GITHUB_PATH"
