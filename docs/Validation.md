# Verifying the editor round trip

The release question is whether someone can ask about selected Go code and get back to the same editing position. [The macOS run](https://github.com/kobadaidesu/NekoPane/actions/runs/50043311682) used VS Code 1.151.0 in Restricted Mode, Apple’s window server and Codex CLI 0.178.0. A temporary relay simulated the account, and a local provider supplied the model text. No ChatGPT subscription participated.

## Sign-in storage in 0.1.1

Version 0.1.0 assigned the app's private directory to both `HOME` and `CODEX_HOME`. The browser could complete sign-in while Codex failed to save the result. Version 0.1.1 restores the login home for Keychain and retains the private Codex profile.

The [storage comparison](https://github.com/kobadaidesu/NekoPane/actions/runs/50085096912) ran on macOS 26.7.3 and Intel macOS 15.8.3. With the isolated `HOME`, both hosts reported no default keychain. A noninteractive Security framework write returned `-25308` and Codex CLI 0.178.0 returned RPC error `-32603` on save. With the login home, both wrote and removed a disposable item. Codex saved a synthetic value, recognized its account type after restart, logged out and reported an empty account after another restart. No `auth.json` appeared. The [comparison code](https://github.com/kobadaidesu/NekoPane/tree/422d6fc9eaec4548781e4b1829d66233d3ddcde9/scripts/compare_storage.py) used the local API key storage path with a dummy string and loopback endpoints. Browser OAuth still needs a person.

## Development build 0.1.0

The [native test run](https://github.com/kobadaidesu/NekoPane/actions/runs/50062162613) for the [packaged revision](Release.md#check-the-distribution-files) completed **102 Swift tests** on macOS 26. The first pass completed 100 and deferred two. Each deferred test then passed separately using the real CLI with a loopback provider. The Python protocol probe verified a completed turn and an interrupted follow-up. All four storage and failure tests passed.

In the [matching panel run](https://github.com/kobadaidesu/NekoPane/actions/runs/50062218550), the VS Code report reproduced every observation in the [saved editor report](measurements/editor.json) except for the exact exit time. The probe observed Codex exit at 30.108 seconds. The full-screen report matched as well. All 15 published Japanese PNGs matched the new AppKit captures pixel for pixel, including the four settings tabs.

## What the test observed

1. The [test extension](../scripts/vscode/test.js) opened a disposable Go file and selected `defer`. Its zero-based anchor and active positions were `[5, 4]` and `[5, 9]`. The file was clean.
2. The [panel probe](../Sources/NekoPane/Diagnostics/EditorProbe.swift) posted Option-Space through Core Graphics. The registered global shortcut opened a 64-point panel in the VS Code conversation. The composer was first responder. The plain shortcut attached nothing.
3. The probe inserted a Japanese question and sent Return to the panel. The production Swift client started the real App Server. The [local provider](../scripts/test_vscode.py) released 11 chunks, waiting for the session to acknowledge each chunk. The first phrase reached the growing transcript during generation.
4. The 400-point answer included the Go code, its copyable range and the output `C → B → A`. The follow-up used the same thread. The second request contained the question, complete first answer and follow-up exactly once. No app identifier, fixture path or tool appeared in either request.
5. Panel-local Escape restored editor focus. A second system Option-Space restored both exchanges. VS Code reported the same selection and clean document at each checkpoint. After the second dismissal, a Left Arrow reached the editor and collapsed the selection while NekoPane was still running. The server then exited cleanly.

The test inserts text directly into the native view and dispatches Return and Escape locally. It observes the effects in both processes. Check `panel.hotKeyEvents` and `leftArrowReachedGoEditor` in `editor.json`. On a desktop without event-posting permission the probe can invoke the controller directly and skips the final arrow. That path cannot verify a system shortcut.

The panel workflow also passes `--time-shortcuts`. With event posting available, the report then includes **50 shortcut events**. Two open the panel for the original scenario and 48 [measure warm reopens](Benchmarks.md#option-space-with-vs-code-in-front). The [first timed run](https://github.com/kobadaidesu/NekoPane/actions/runs/50072830441) matched the three original VS Code snapshots, delivered the final Left Arrow and issued only two requests to the local provider. The saved [editor report](measurements/editor.json) shows the original two-event run.

## Switch apps without carrying a draft across

[A second macOS run](https://github.com/kobadaidesu/NekoPane/actions/runs/50050241565) repeated the conversation and inserted another app between the first Escape and the second Option-Space. The [test window](../scripts/vscode/ContextWindow.swift) used a fresh bundle identifier. The probe waited for that app to become frontmost and invoked NekoPane through its controller. The second conversation opened empty, with its own ID and no Codex thread.

The probe staged a synthetic attachment and a draft through two separate text edits, then undid the second edit. Both Undo and Redo were available before the switch back. The helper’s draft and attachment stayed in its own conversation. VS Code recovered both original exchanges, with an empty composer and no attachment, Undo or Redo from the other app. The local provider received exactly two model requests, both from the Go conversation.

The [full-screen report](measurements/full-screen.json) covers a separate document window in that run. The permission result applies to this test machine.

## Release Codex while keeping the conversation

[A repeat run](https://github.com/kobadaidesu/NekoPane/actions/runs/50055732338) added one check after the second Escape. The [editor report](measurements/editor.json) matched the earlier run on all seven app-switch checks and all three selection snapshots. The new `idle` section records what happened before the app quit.

The diagnostic released its test shortcuts and waited. The app and its Codex relay still reported a running server at 29 seconds. After **30.216 seconds** the probe observed a clean server exit with the app still running. The hidden conversation retained the same session, two exchanges, thread ID and displayed text. This time includes the interval between checks. A pending turn, visible settings, sign-in or a temporary thread can keep the server alive.

The [panel integration test](../Tests/NekoPaneTests/CodexPanelTests.swift) separately reopens a saved conversation and sends a follow-up after an explicit shutdown. A local Linux experiment combined the idle timer and a third message with stand-ins for AppKit. The real Swift client and Codex CLI delivered both earlier exchanges exactly once on restart. This passed with Swift 6.2.4 and CLI 0.172.0-alpha.2, and with Swift 6.4.4 and CLI 0.178.0. All responses came from local fixtures.

## Delete only the confirmed conversation

We reproduced a second timing problem with [a queued delete and a disposable database](../Tests/NekoCoreTests/ChatSessionTests.swift). Switching to a browser between confirming deletion and starting the task could clear the browser’s draft and selection. The test now verifies the draft, selection and both saved scopes. Returning to the editor and confirming again deletes only the editor’s conversation.

For [the follow-up check](https://github.com/kobadaidesu/NekoPane/pull/44), a second SQLite connection held an exclusive lock during deletion. A local Swift harness used the controller methods with stand-ins for AppKit. The previous code opened the requested global conversation in 0 of 10 successful deletes. With the fix it opened the expected conversation in all ten attempts and in ten more with a forced storage failure, on both Swift 6.2.4 and 6.4.4.

## Reach the relevant settings

The [Mac setup test](https://github.com/kobadaidesu/NekoPane/actions/runs/50053436706) first requested General with Command-comma. It then sent a temporary question to a client without an executable. From that error, both the Settings button and Command-comma requested the ChatGPT tab. The in-memory session still contained just the original question. No browser login or child process started.

The [four settings captures](design/README.md#settings) show a separate run with the actual window. The diagnostic checked that Settings became key. The packaged smoke test checks that the operating system sees the new window and the floating panel disappears.

## Other failure modes

| Risk | Evidence and limits |
| --- | --- |
| Focus changes in full screen | The [second process](../Sources/NekoPane/Diagnostics/FullScreenProbe.swift) kept its full-screen document, display and active Space. Its selection stayed at UTF-16 range `[13, 5]`. Accessibility was denied and the pasteboard change count stayed fixed. |
| Reading a protected field | [Policy tests](../Tests/NekoCoreTests/SelectionTests.swift) reject secure input and password roles before invoking the selection callback. Inspect the synthetic [attachment](design/attachment.png) and [review](design/review.png) separately. |
| Shortcut collision or composition | [Keyboard tests](../Tests/NekoPaneTests/ShortcutTests.swift) cover an occupied global key, persistence, both languages and marked text. [Panel tests](../Tests/NekoPaneTests/PanelTests.swift) exercise marked text during refresh, keyboard paging without moving a draft selection and hiding a running answer. |
| Late results and mixed contexts | [Session tests](../Tests/NekoCoreTests/ChatSessionTests.swift) exercise changes of app, draft history, deletion and interruption. [SQLite tests](../Tests/NekoCoreTests/HistoryTests.swift) reopen stored turns under their original scope. |
| App Server crash or lost transport | [Client tests](../Tests/NekoCoreTests/CodexClientTests.swift) cover reordered notifications, cancellation before and after submission, timeouts, large streams, process death without automatic replay and malformed data. The [protocol probe](codex-probe.md) checks both real transports. |
| Discarded temporary conversations | [Memory checks](../Benchmarks/leaks.md) verify the release of the previous session and compare allocations in the same running Mac process. |
| Incomplete Markdown or clipped replies | [Parser tests](../Tests/NekoCoreTests/MarkdownTests.swift) compare final and incremental text. [TextKit tests](../Tests/NekoPaneTests/TranscriptTests.swift) check selection, code ranges, color contrast and scrolling. [Performance results](Benchmarks.md) cover 100,000 characters, hidden delivery and reopening, and 2,000 warm invocations. |
| Shipping the wrong binary | [Distribution](Release.md) verifies both slices, checksums, the mounted image, a fresh database and an actual launch. Diagnostic commands use a separate build. |

## Checks that still need a person or a different Mac

- On a supported ChatGPT plan, sign in through the official browser page. Ask a short question, interrupt another and verify that reopening a saved turn works after restarting the app. Check Keychain behavior and sign out when finished. Never include credentials or a real conversation in a test report.
- With the Japanese input source, enter a conversion candidate during a reply. The first Return should commit it, and Escape should dismiss candidates before closing the panel. With an open palette, Escape should return to the composer.
- On two displays with different scales, switch Spaces, drag and resize the panel, move the pointer and invoke again. Disconnect the external display. Keep the editor, pet and footer on screen. [Geometry tests](../Tests/NekoCoreTests/PanelPlacementTests.swift) exercise synthetic rectangles.
- After explicitly granting Accessibility on a test account, try selected nonsensitive text in each target app, review or remove it and verify the pasteboard remains intact. Test a protected field with invented data. An app may decline to expose its selection. NekoPane leaves the source document unchanged.
- Inspect glass and blur on a real desktop in both appearances. Test Reduce Motion, Increase Contrast and VoiceOver. Use a physical ProMotion display for scanout and Instruments for energy. A display-link callback alone cannot certify 120 fps.

## Development decisions

The [phase log](decisions.tsv) records individual choices. We used [pstack’s poteto-mode](https://github.com/cursor/plugins/tree/21fd23b108e61ccfbc99f48a07a3168dbec8e052/pstack/skills/poteto-mode) during development. Independent Codex agents reviewed changes and ran controls in isolated checkouts. Pull request notes distinguish those reviews from native CI.

| Principle | Decision |
| --- | --- |
| Experience First | Escape hides the panel while the answer keeps arriving. Stop is a separate action. |
| Foundational Thinking | Give the panel, conversation and child process independent lifetimes. |
| Model the Domain | Represent saved scopes, temporary chats and turn phases explicitly. |
| Separate Before Serializing Shared State | Give parallel experiments independent checkouts, temporary homes and databases. |
| Sequence Work into Verifiable Units | Prove the protocol, editor focus and local responses separately, then combine them in the editor run. |
| Test Behavior, Not Implementation | Require the editor to receive a real navigation key after dismissal. |
| Prove It Works | Open the packaged ZIP on Intel as well as the Apple silicon build host. |
| Fix Root Causes | Count layout fragments visited by the code background, then constrain its painting to the viewport. |
| Explain the Number | Report the UI footprint, process-tree RSS, CPU interval and timing boundary separately. |
