# How a question travels through NekoPane

A window, a conversation, and a Codex process have different lifetimes. Escape can hide a window while a conversation keeps receiving text. A saved conversation can outlive the process that answered it.

The [Swift package](../Package.swift) builds the menu bar executable on macOS. `NekoPaneKit` owns the AppKit panel, SwiftUI settings, and Core Animation pet. `NekoCore` contains the chat state, Markdown parser, Codex client, and SQLite storage. Its tests also run on Linux. The app launches a separately installed Codex CLI on demand.

## Open the right conversation

[GlobalHotKeys](../Sources/NekoPane/Keyboard/GlobalHotKeys.swift) registers two Carbon shortcuts. [PanelController](../Sources/NekoPane/Panel/PanelController.swift) records the frontmost app and chooses the screen under the pointer. Only the attach command calls [SelectionReader](../Sources/NekoPane/Keyboard/SelectionReader.swift). It checks Accessibility trust, secure input, the focused control's owner and role, and the selection. The user can remove the attachment before sending.

[ChatLibrary](../Sources/NekoCore/ChatLibrary.swift) selects a conversation on the main actor. Each saved conversation has a local UUID and a global or app-specific scope. Temporary conversations have no storage key. A revision check prevents an older database read from replacing a newer selection.

The delete action carries the session the user confirmed into the queued task. If they switch conversations before the task starts, the library cancels the request. Once deletion starts, it uses the original scope and UUID. A pending switch takes precedence over showing a fresh chat when the delete finishes.

[QuickPanel](../Sources/NekoPane/Panel/QuickPanel.swift) can become the key window without activating NekoPane. It uses Liquid Glass on macOS 26 with a compatible SDK and a visual effect view on earlier systems. During text composition, the input method handles Return and Escape first. Otherwise Escape closes an open command palette before it hides the panel.

## Send and save a turn

[ChatSession](../Sources/NekoCore/ChatSession.swift) accepts one active request per conversation. It adds the question, clears the draft, and moves to `waiting`. A [ChatRequest](../Sources/NekoCore/Codex/Chat.swift) carries a request UUID, optional Codex thread ID, temporary flag, message text, and optional model. The app identifier stays out of the request.

The [HistoryStore](../Sources/NekoCore/HistoryStore.swift) actor owns the SQLite connection. For saved chats, the session writes at submission, when the thread ID arrives, and at completion. A transaction updates the conversation and turn together. The latest question determines history order, so a late answer cannot move an older chat to the top. On reload, a turn still marked as generating appears interrupted. If the app exits mid-turn, the partial answer may be missing.

## Route each turn to its service

The panel chooses an `AnswerProvider` from the destination session's immutable context. ChatGPT retains the existing SQLite keys `global` and `app:<bundle>`. Other services prefix those keys with their name. Temporary contexts pair a UUID with a service. Only Codex sessions can accept a thread identifier.

[ClaudeClient](../Sources/NekoCore/Providers/ClaudeClient.swift) starts a separate Claude Code process for each question in an empty temporary directory. It writes a JSON transcript over stdin and closes input. It consumes only text deltas and reconciles the final result with the streamed answer. Cancellation targets the request's process. [OllamaClient](../Sources/NekoCore/Providers/OllamaClient.swift) uses an ephemeral URL session, reads newline-delimited JSON and requires a final completion packet. Both adapters receive only completed turns from the destination chat.

Cross-service review constructs a fresh chat containing just a draft and optional selection. Comparison requires a separate action. Each concurrent answer has its own request ID, transcript and storage key. Closing the comparison leaves each chat available under its service.

## Talk to Codex

[CodexClient](../Sources/NekoCore/Codex/CodexClient.swift) is an actor that shares one child process across conversations. [StdioTransport](../Sources/NekoCore/Codex/StdioTransport.swift) runs `codex app-server --stdio --strict-config` in a dedicated working directory. A serial queue writes newline-delimited JSON. A separate reader drains stdout. [Transport experiments](codex-probe.md) explain the process lifetime and WebSocket tradeoffs.

1. The client sends `initialize` and `initialized`, then checks `config/read` against [CodexProfile](../Sources/NekoCore/Codex/CodexProfile.swift). The profile keeps `HOME` at the user's macOS home for Keychain discovery and sets `CODEX_HOME` to NekoPane's private profile. It disables optional tools and rejects configured MCP servers.
2. The client checks `account/read` for a ChatGPT account. An explicit sign-in calls `account/login/start`. The app accepts HTTPS login URLs on `auth.openai.com` and `chatgpt.com`. Codex manages credentials in Keychain by default. The session button requests `ephemeral` storage. The client verifies the exact mode with `config/read` before login and matches completion events by connection and login ID. A stalled attempt is canceled after eleven minutes, allowing Codex’s ten-minute deadline to run first. The client checks for a simultaneous sign-in before closing the connection. Settings receives only the outcome. The client builds a text-only catalog using `model/list`.
3. The client reuses an open thread, starts one with `thread/start`, or calls `thread/resume` for a known saved ID. A lost temporary thread requires a new chat. The client checks the thread identity, ephemeral flag, approval policy, and read-only sandbox before `turn/start`. The turn requests no environments. The client declines server-initiated requests.
4. Numeric RPC IDs pair replies with pending calls. Thread and turn IDs route notifications to [LiveTurn](../Sources/NekoCore/Codex/LiveTurn.swift). [AnswerBuffer](../Sources/NekoCore/Codex/AnswerBuffer.swift) groups deltas by message ID. It reconciles final items against earlier text to avoid duplication or lost corrections.

## Read the answer

The first text changes the session to `streaming`. The visible panel processes the first chunk without waiting for a timer. For a continuous stream it schedules the next text mutation from the last one, typically every two display intervals. This targets 30–60 text updates per second while leaving time for input and scrolling. Sparse chunks can arrive after the deadline and display immediately. Actual presentation depends on layout and drawing costs.

[MarkdownStream](../Sources/NekoCore/Markdown/MarkdownStream.swift) keeps the unfinished line and open code fence. It emits complete rows and a replaceable preview. For a long unfinished line, the parser appends plain text until the line ends. [TranscriptView](../Sources/NekoPane/Transcript/TranscriptView.swift) updates the tail of a selectable TextKit 2 document. The original answer remains available for copying.

When following a reply, the view completes pending text layout before scrolling the clip view to the bottom. [Allocation measurements](../Benchmarks/leaks.md) explain that order. Scrolling up pauses automatic following. End resumes it without changing the selection.

The hidden panel skips transcript updates. It records the byte count of unread UTF-8 deltas, including any pending display batch. Reopening the same session appends that suffix from the authoritative answer and preserves the reading position. A correction replaces the current answer. A new turn begun while hidden or a different session object requires a full rebuild. The optional [pet](Pets.md) plays short animations on state changes. Its desktop sleeping pose stays still.

## Stop, recover, and quit

Stop moves the session to `stopping` and keeps partial text. A stop before submission cancels the request. Once `turn/start` is in flight, the client waits for an active turn before sending `turn/interrupt`. A disconnect fails outstanding calls. The next request can start a new child. NekoPane leaves resubmission to the user.

The [app delegate](../Sources/NekoPane/Application.swift) schedules child shutdown after 30 idle seconds when the panel and settings are hidden. Active turns, a pending login, a session-only login or a live temporary thread keep the child available. Quitting closes the child even if a conversation is open.

[ChatSession tests](../Tests/NekoCoreTests/ChatSessionTests.swift) cover context switches, drafts, and cancellation. [CodexClient tests](../Tests/NekoCoreTests/CodexClientTests.swift) exercise out-of-order replies, server exits, and policy checks. The [loopback test](../scripts/test_codex_client.py) uses the installed CLI with a simulated account and local provider. It checks the outgoing model requests and searches the disposable profile for temporary text. [Privacy](../PRIVACY.md) describes what each layer retains.
