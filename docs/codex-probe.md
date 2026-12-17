# Codex App Server transport

NekoPane can own a single `codex app-server --stdio` process. The child exits on EOF. A fresh process can resume a saved thread by ID. The Unix socket supports faster reconnection to a running server, but it adds socket ownership, a WebSocket upgrade, and an independent shutdown path. Neither transport showed a clear first-token latency advantage in these trials.

## Reproduce the check

Use the [official Codex CLI](https://learn.chatgpt.com/docs/app-server) and Python 3.9 or newer. The probe checks the protocol and configuration of the version below. Later versions can change experimental fields. The stdio check needs only the Python standard library. For the optional Unix socket comparison, install `websockets==16.0` in a Python 3.11 or newer virtual environment. The idle check expects the native CLI binary on PATH so it measures the server process directly.

```sh
codex --version
schema_dir="$(mktemp -d)"
codex app-server generate-json-schema --experimental --out "$schema_dir"
ls "$schema_dir/v2"
python3 scripts/probe_codex.py
python3 scripts/test_codex_behavior.py
python3 scripts/probe_codex.py --compare --runs 31
python3 scripts/probe_codex.py --idle 10 --runs 21
```

The probe creates a fresh temporary home and blank working directory. A loopback HTTP provider emits fixed Japanese text. It enables experimental API support to request an empty environment list on both `thread/start` and `turn/start`. It uses a text-only model catalog and disables shell access, apps, plugins, hooks, search, and analytics. The test selects a file credential store in the disposable home to avoid the user's keychain. It sends no account credentials.

The probe checks the installed CLI's JSON-RPC behavior, including the model request and restored context. The timing includes the CLI and the Python client. It excludes the Swift UI, live ChatGPT authentication, network delay, and model inference.

1. Initialize, notify `initialized`, and check `model/list`. Alternate an empty `thread/loaded/list` with `account/read` using `refreshToken: false`.
2. Call `thread/start` with `sandbox: "read-only"` and `approvalPolicy: "never"`. Submit one `turn/start`. Match thread and turn IDs, two ordered `item/agentMessage/delta` events, and `turn/completed` with status `completed`.
3. Confirm the new thread appears in `thread/list` in this isolated home. Disconnect, initialize again, and call `thread/resume` on the same ID with `excludeTurns: true`. Use only NekoPane-owned IDs for recovery in the app.
4. Inspect the next provider request for the original question, the exact answer, and the follow-up. Reject unexpected tools and local path metadata. Issue `turn/interrupt` after the first delta and require `turn/completed` with status `interrupted`.

A separate test resumed an already loaded thread in the same process. Interrupting immediately after the `turn/start` reply failed in all 10 trials with RPC error `-32600`, "no active turn to interrupt". Waiting for `turn/started` succeeded in all 10 paired trials. The startup race did not reproduce on 10 fresh ephemeral threads. Queue an early stop until `turn/started` and continue draining events while waiting for the interrupt response. [The server checks the active turn](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server/src/request_processors/turn_processor.rs#L1535-L1617). [The terminal event](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server/src/bespoke_event_handling.rs#L1420-L1448) can summarize only the last assistant item. Keep the earlier items.

## Storage and errors

`test_codex_behavior.py` checks separate temporary homes before and after a server restart. A normal thread still appears in `thread/list` with `history.persistence = "none"`. A thread started with `ephemeral: true` stays off that list. Treat Codex session storage, NekoPane history, and provider retention as separate concerns.

One test holds the second thread after a single delta. It completes a follow-up on the first, interrupts the second, and checks all three outbound requests for mixed context.

The test also simulates HTTP 401, 403, 429, 500, 503, and a dropped connection. Each produced a failed turn. The local provider's 429 became `responseTooManyFailedAttempts.httpStatusCode`. Its 401 and 403 became `httpConnectionFailed.httpStatusCode`. Provider messages can include URLs. Prefer a short user-facing explanation.

## Observations on 2026-12-17

Debian 13 x86-64, a four-core CPU quota, Python 3.12.14, websockets 16.0, [Codex CLI 0.172.0-alpha.2](https://github.com/openai/codex/tree/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server). Other builds shared the host. The comparison alternated which transport went first across 31 pairs. All 62 trials passed, including 62 completed turns and 62 interrupted turns. Each cell gives the median, nearest-rank p95, and minimum to maximum in milliseconds.

| Operation | Stdio | WebSocket over Unix socket |
| --- | --- | --- |
| Launch through initialization | 153.635 / 489.003 / 97.083 to 547.704 | 148.728 / 278.015 / 114.455 to 281.157 |
| Empty loaded thread list | 0.271 / 0.641 / 0.153 to 2.302 | 0.379 / 1.198 / 0.288 to 1.958 |
| Account read | 2.095 / 7.214 / 1.202 to 10.086 | 2.323 / 6.848 / 1.553 to 8.426 |
| Submit to first local delta | 67.432 / 177.099 / 46.333 to 207.493 | 68.454 / 117.137 / 48.435 to 178.781 |
| Disconnect through resume | 99.656 / 425.114 / 61.898 to 495.544 | 25.373 / 77.153 / 18.020 to 88.790 |

The loaded-list and account-read rows summarize per-trial medians of 11 calls each. The empty [loaded list](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server/src/request_processors/thread_processor.rs#L3204-L3228) approximates IPC plus dispatch. [Account read](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server/src/request_processors/account_processor/workspace_routing.rs#L311-L344) reloads configuration. In separate `strace -f -e trace=open` runs, 200 account reads produced 203 opens each for the fixture's `config.toml` and `catalog.json`, versus 3 opens each for 200 empty loaded lists. Both counts include startup. Avoid polling account state.

The socket run waits for the endpoint, performs the [WebSocket handshake](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-transport/src/transport/unix_socket.rs#L193-L233) at `ws://localhost/rpc` over the Unix socket, then sends one JSON message per frame. Reconnect retains its running process. [Stdio](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/app-server-transport/src/transport/stdio.rs#L104-L151) sends one JSON message per line. Reconnect includes orderly shutdown and process startup. This comparison tests disconnection recovery. A server crash would force both clients to relaunch.

## Recheck the CLI versions

On the same Linux host, we repeated `--compare --runs 11` with the installed CLI and the version pinned in [Mac CI](../scripts/ci-codex.sh). Each transport verified 11 completed turns and 11 interrupted turns per version, for 88 turns in all. The four storage and failure tests also passed on each CLI. The numbers below are **median / p95 in milliseconds**, with 11 observations per row. The p95 is the slowest trial. The local provider supplies deterministic text and a simulated environment. These timings cannot predict model latency.

| CLI | Transport | First local delta | Disconnect through resume |
| --- | --- | ---: | ---: |
| 0.172.0-alpha.2 | Stdio | 80.077 / 201.274 | 121.450 / 252.323 |
| 0.172.0-alpha.2 | Unix socket | 76.239 / 180.102 | 30.650 / 71.483 |
| 0.178.0 | Stdio | 79.689 / 240.287 | 109.644 / 367.514 |
| 0.178.0 | Unix socket | 71.505 / 135.849 | 39.615 / 71.198 |

The standard input and output transport works in a restricted test environment. The socket probe can fail before listening if the host isolates the [Codex daemon directory](https://github.com/openai/codex/blob/3abf31016e5dce07567454292571151829135df0/codex-rs/uds/src/daemon_directory.rs). Codex checks the directory owner and mode. The CLI selects the directory independently of `TMPDIR`, `CODEX_HOME` and the supplied socket name. We ran the comparison on the host with fresh profiles and left the directory permissions unchanged. The app requires only stdio.

## Idle child process

In 21 separate stdio trials, each process completed a local reply and listed the resulting thread. The probe then allowed one second to settle, observed the child for ten seconds, and checked that a restart, follow-up, and interrupt still worked. All 21 trials passed.

| Process metric | Median | p95 | Range |
| --- | --- | --- | --- |
| Codex RSS at window end | 56.027 MiB | 56.469 MiB | 55.414 to 56.551 MiB |
| Codex CPU, one logical core | 0.200% | 0.800% | 0.100% to 1.200% |

The probe reads Linux `VmRSS` and the change in user and system CPU ticks from `/proc`. At 100 ticks per second, one tick in ten seconds is 0.1 percentage points. These figures exclude NekoPane, Python, and any display server. They do not establish the macOS idle targets. The child alone exceeded 0.5% at p95. Launch the child on demand. When no turn or temporary thread needs it, closing stdin releases its resident memory.
