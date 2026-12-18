# NekoPane

[日本語](README.ja.md) · [Demo](docs/design/demo.gif) · [Privacy](PRIVACY.md) · [Contributing](CONTRIBUTING.md)

Ask a question from your editor, read the full answer, and press **Esc** to go back to typing. NekoPane is a native macOS menu bar app. Choose ChatGPT through the [Codex App Server](https://learn.chatgpt.com/docs/app-server), Claude through Claude Code, or an installed Ollama model.

![A calico rests on the native panel above a Japanese question about Go defer, a highlighted example and its output.](docs/design/answer-panel.png)

[Light and dark captures](docs/design/) use a scripted reply and an opaque background. On your desktop the panel uses Liquid Glass on macOS 26 and a system blur on earlier versions.

## Start on your Mac

The app targets **macOS 14 or later** on Apple silicon and Intel. Building from source requires a newer macOS that can run **Xcode 26**. Check [Apple’s compatibility table](https://developer.apple.com/support/xcode/) for your Xcode version. For ChatGPT, you need a plan with Codex access and the [official Codex CLI](https://developers.openai.com/codex/cli). CI exercises Codex `0.178.0`. Experimental App Server fields can change between releases.

```sh
git clone https://github.com/kobadaidesu/NekoPane.git
cd NekoPane
scripts/build.sh
open dist/NekoPane.app
```

Install only the service you plan to use. For Claude or Ollama, skip the ChatGPT sign-in and follow [the setup steps below](#choose-an-ai).

1. Click the cat in the menu bar and open [**Settings → ChatGPT**](docs/design/settings-account.png). If the CLI is missing, click **Choose…** and select the trusted `codex` executable. Prefer the native binary if a Node.js launcher works only in Terminal.
2. Click **Sign in with ChatGPT** and finish in your browser. Return to Settings and click **Refresh** if needed. Codex keeps a separate login for NekoPane in Keychain. Your plan’s limits apply.
3. In VS Code, press **⌥ Space** and ask “In what order do deferred calls run in Go?” Press **Return**, then ask a follow-up. Scroll up to read earlier lines while the rest arrives. Press **Esc** to return to your editor. Open the panel again to continue.

If the browser shows `persist_failed` with `A default keychain could not be found`, quit NekoPane from the menu bar and install 0.1.2 or later. Check the version in the cat menu. In **Settings → ChatGPT**, choose **Sign in for this session** if your organization permits it. Complete the new browser sign-in. Codex keeps the login in memory and stays running while hidden. Sign out or quit to clear it. If Codex restarts, sign in again. Your history settings stay the same.

The [build guide](docs/Release.md) covers universal ZIP and DMG files. Development builds use an ad hoc signature. Gatekeeper may block downloaded copies. Build locally from a checkout you trust.

## Choose an AI

Press **⌥ Space**, then choose an AI using the button beside Send or a shortcut. NekoPane remembers the last service. Each service keeps its own drafts and conversation history in every mode.

| Shortcut | Service | Setup |
| --- | --- | --- |
| ⌘ 1 | ChatGPT | Sign in through **Settings → ChatGPT**. |
| ⌘ 2 | Claude | Install [Claude Code](https://code.claude.com/docs/en/setup) and sign in from Terminal. Check **Settings → Claude / Ollama** if the executable is missing. Use a version supporting `--safe-mode`. |
| ⌘ 3 | Ollama | Start [Ollama](https://ollama.com/download/mac) and select an installed model. The default is `qwen3:4b`. Use `ollama list` to check names or `ollama pull qwen3:4b` to download that model. |

**⇧ ⌘ M** opens the service and model picker. **⇧ ⌘ R** uses the draft, or the last question when the draft is empty. Choose another service to review the question and its attachment in a new chat, edit or remove the attachment, then press Return. Switching with the number keys alone sends nothing.

For two answers, choose **Compare ChatGPT and Claude** and review the contents. Click **Send to both** to submit two separate requests. Return alone sends to ChatGPT. Responses appear side by side or stacked in a narrow panel. Switch to either service to continue its conversation. Each provider's usage limits and costs apply.

## Pick up where you left off

Choose a mode in **⌘ K** or the menu bar.

| Mode | What comes back |
| --- | --- |
| Per-app context · default | Return to VS Code after translating a page in Safari and find your Go chat. Windows with the same app identifier share a conversation. |
| Global context | Continue one conversation across apps with a separate history. |
| Temporary chat | Keep one in-memory chat across apps until you start another, change modes or quit. Provider retention rules still apply. |

Select text and press **⌥ ⇧ Space** to attach it. This optional action needs Accessibility permission and support from the source app. Review the attachment or remove it before sending. If the app hides the selection, paste it manually. NekoPane leaves the original document alone.

The panel grows into a scrollable, selectable transcript with Markdown headings, lists, links and highlighted code blocks. **Copy code** copies one block. **⌘ Return** copies the latest answer. Drag or resize the panel, pin it, or customize the [optional pet](docs/Pets.md) in Settings.

## Keyboard shortcuts

| Default | Action |
| --- | --- |
| ⌥ Space | Show or hide from any app |
| ⌥ ⇧ Space | Open with selected text |
| Return | Send |
| ⇧ Return | Insert a line break |
| Esc | Dismiss the palette or hide the panel |
| ⌘ Return | Copy the answer and hide |
| ⌘ N | Start a conversation |
| ⌘ P | Pin or unpin |
| ⌘ ↑ / ⌘ ↓ | Visit an older or newer conversation in this context |
| ⌘ K | Search commands or open conversation history |
| ⌘ 1 / 2 / 3 | Switch to ChatGPT, Claude or Ollama |
| ⇧ ⌘ M | Choose a service or model |
| ⇧ ⌘ R | Review a question for another AI or compare answers |
| ⌘ , | Open settings |
| ⌘ . | Stop generating and keep the partial answer |
| Page Up / Page Down | Read a page at a time without moving the cursor in your draft |
| Home / End | Go to the start or end of the conversation. End resumes following new text. |

On a MacBook, use **fn + ↑ / ↓** for a page and **fn + ← / →** for the start and end. When a long draft needs its own scrollbar, these keys scroll the draft.

Change any binding in [**Settings → Shortcuts**](docs/design/settings-shortcuts.png). If another app owns a global shortcut, an exclamation mark replaces the cat in the menu bar and the Shortcuts pane opens. Record a different combination there. NekoPane leaves other apps’ settings intact. The input method gets Return and Esc first during composition. Hiding the panel lets an answer finish in the background.

## What leaves the Mac

The app identifier chooses a local conversation. NekoPane never reads your screen or imports ChatGPT conversations or memories. The selected service receives the question and any attachment. ChatGPT continues its Codex thread. Claude Code and Ollama receive completed turns from the same conversation with each follow-up. Check the destination before you send.

Saved chats, including attachments, live in a **plain-text SQLite database** under `~/Library/Application Support/NekoPane`. Codex can keep its own records. Signing out leaves local history on the Mac. Start a new chat when switching accounts. See [Privacy](PRIVACY.md) for deletion and retention, and [Security](SECURITY.md) for the trust boundaries.

## Work on NekoPane

[Contribute](CONTRIBUTING.md) · [Architecture](docs/Architecture.md) · [Validation](docs/Validation.md) · [Performance](docs/Benchmarks.md) · [Protocol experiments](docs/codex-probe.md) · [Research](docs/Research.md) · [Decisions](docs/decisions.tsv) · [MIT license](LICENSE)

NekoPane is an independent open-source project. OpenAI does not publish or endorse it.
