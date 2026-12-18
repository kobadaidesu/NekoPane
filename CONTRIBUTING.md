# Contribute to NekoPane

Start with the small interruption you want to remove. For example, “Escape hides my draft when I’m still choosing a Japanese conversion candidate.” A short recording or steps with invented text help us reproduce it. Reports in English and Japanese are welcome.

## Build a local copy

Use a Mac with Xcode 26 and the current command line tools. Open `Package.swift` in Xcode or work from Terminal.

```sh
git clone https://github.com/kobadaidesu/NekoPane.git
cd NekoPane
swift test
scripts/build.sh
open dist/NekoPane.app
```

Use a separate development account on your Mac for interactive testing with a clean history. The normal app uses your persistent NekoPane profile. The [release guide](docs/Release.md) covers signing and packaging.

On Linux, install Swift 6, `pkg-config` and SQLite development headers. `swift test` builds the portable [NekoCore](Sources/NekoCore) tests there. A native macOS run is still required for panel behavior.

## Run a test that covers the change

| If you change | Start here |
| --- | --- |
| Context, history or turn order | `swift test --filter ChatSessionTests` and `swift test --filter roundTripAFullExchange` |
| Markdown or text layout | `swift test --filter aHundredThousandCharacters` and, on macOS, `swift test --filter TranscriptTests` |
| Shortcuts, focus or composition | `swift test --filter defaultShortcuts` and, on macOS, `swift test --filter PanelTests` |
| Session transport | [Codex protocol checks](docs/codex-probe.md) and the loopback commands below |
| Pet drawing or import | [Sprite sheet contract](docs/Pets.md) and `swift test --filter sheet` |
| Startup or idle work | [Resource sampling](Benchmarks/resources.md) and the panel diagnostics below |

Use [check_suite.py](scripts/check_suite.py) to verify that every discovered test finished. It compares SwiftPM’s test list with the xUnit report from the same build. The loopback cases run separately below. A zero exit code alone can miss an early exit from the AppKit run loop.

Install the [official CLI](https://developers.openai.com/codex/cli) and use Python 3.11 or later. CI pins its CLI version in [ci-codex.sh](scripts/ci-codex.sh). The examples assume the native binary is on your path. If your installer provides a Node.js launcher, use the absolute path to the bundled native executable for `NEKOPANE_TEST_CODEX`.

```sh
export NEKOPANE_TEST_CODEX="$(command -v codex)"
python3 scripts/check_suite.py
python3 scripts/probe_codex.py
python3 scripts/test_codex_behavior.py
python3 scripts/test_codex_client.py --codex "$NEKOPANE_TEST_CODEX"
# Also run this on a Mac with a logged-in desktop
python3 scripts/test_codex_client.py --panel --codex "$NEKOPANE_TEST_CODEX"
```

The loopback tests use a disposable CLI profile, a simulated account and local answers. They require no ChatGPT credentials. The account and response fixtures cannot verify an actual subscription.

To check the older system on Intel, open [Native checks](https://github.com/kobadaidesu/NekoPane/actions/workflows/ci.yml) or [Panel](https://github.com/kobadaidesu/NekoPane/actions/workflows/panel.yml) in GitHub Actions. Select **Run workflow** and enable **Use macOS 15 on Intel with Xcode 26.3**. Each runs the same checks as its Apple silicon counterpart. Pull requests keep using the standard macOS 26 runner for those checks. The [distribution workflow](.github/workflows/distribution.yml) always runs the packaged app on both Macs.

### Exercise a panel on macOS

Quit the normal app first to free its shortcuts. Run on a disposable desktop with synthetic content. The diagnostic build has its own temporary profile. It can open windows, change focus and send test input. Use the [panel workflow](.github/workflows/panel.yml) for the isolated VS Code test.

```sh
panel="$(scripts/diagnostics.sh)"
mkdir -p dist/evidence
"$panel" --screenshots dist/evidence/demo -AppleLanguages "(ja)"
"$panel" --panel-performance dist/evidence/panel.json
python3 scripts/test_full_screen.py "$panel" dist/evidence/full-screen.json
python3 scripts/test_vscode.py "$panel" --switch-app --codex "$NEKOPANE_TEST_CODEX" \
    --output dist/evidence/editor.json
```

The editor test uses VS Code in Applications. Pass `--download-if-missing` to use a temporary Microsoft-signed copy if needed. With `--codex`, the test waits about 30 seconds after the final Escape to verify that the idle server exits before NekoPane quits. Omit the flag for an in-memory reply without a child process. The `--switch-app` flag builds a disposable Cocoa app, brings it to the front and stages an unsent draft there before returning to VS Code. [Validation](docs/Validation.md) describes the expected results and the distinction between key events and direct invocation.

On an isolated desktop, add `--time-shortcuts` to post **48 additional Option-Space shortcuts** with the test editor in front. The [timing probe](docs/Benchmarks.md#option-space-with-vs-code-in-front) reports delivery, editor readiness and client submission. If macOS denies event posting, the test uses direct invocation and omits these timings.

For a visual change, check both system appearances, Increase Contrast, Reduce Motion, keyboard navigation and a Japanese input source. For a speed claim, keep the input, display, machine and build configuration fixed. Report the number of trials, median and p95 with both revisions. Separate local rendering, CLI work and remote inference.

## Send a pull request

1. Create a branch from `main`. Keep independent changes separate.
2. For a bug, reproduce the failure and add a regression test where possible.
3. Describe the user-visible change, affected systems, tradeoffs, tests and unverified cases. Include a synthetic screenshot for a visual change.
4. Check `git diff --check` and review staged files for private content. Omit user paths, account data, real selections, traces, chat databases and signing material.
5. Open a pull request and respond to review. Recheck the revised commit after any fix.

Use original or clearly licensed code and art. Explain the origin and license of any new asset. Contributions follow the [MIT license](LICENSE). Keep vulnerability details private. If GitHub’s confidential reporting option is unavailable, open an issue asking for a private contact channel without disclosing the issue itself.
