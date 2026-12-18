# Privacy in NekoPane

The AI name beside Send identifies the destination for Return. Changing services keeps separate histories, selections and drafts. A follow-up can include previous questions, quoted selections and answers in the same conversation.

- **ChatGPT** uses your separately installed Codex CLI to communicate with OpenAI. Codex manages thread continuity.
- **Claude** runs your Claude Code CLI. NekoPane sends completed turns and the current question over standard input and requests no CLI session persistence. The CLI handles authentication and the connection to its provider. Organization policies and provider logs can still apply.
- **Ollama** receives completed turns and the current question at `http://127.0.0.1:11434/api/chat`. The picker can request installed model names from `/api/tags`. NekoPane refuses redirects and common cloud model suffixes. The process listening on that port controls further processing. Check the server and model before sending sensitive data.

**Ask another AI** opens a fresh draft with just the question and its attachment. **Send to both** submits that reviewed material to ChatGPT and Claude in separate fresh chats. Each account's billing and retention rules apply. NekoPane never forwards the other service's answer in this flow.

## What opening the panel does

The app looks up the frontmost application to restore focus and choose a conversation. The app's bundle identifier stays on your Mac. Opening the panel requires no Accessibility permission. NekoPane does not capture the screen, monitor typing in other apps, or import ChatGPT history or memory.

**Ask about selected text** uses macOS Accessibility to read the selection in the focused control. The app checks for Secure Input and rejects fields marked as protected or password fields. These checks depend on what the source app reports. Check the preview before sending. Choose **Remove attachment** beside the preview or in the command palette to discard it. Attaching text leaves the clipboard alone. **Copy answer** and **Copy code** replace the system clipboard.

## How long conversations last

| Mode | What you get when you reopen the panel |
| --- | --- |
| **Per-app context** | The current chat for that app. All windows and documents with the same bundle identifier share it. A missing identifier starts a fresh temporary chat. |
| **Global context** | One current chat across apps, with its own saved history. |
| **Temporary chat** | One in-memory chat per service across apps until you start a new chat, switch modes, or quit. NekoPane skips its history database. For ChatGPT, it also requests an ephemeral Codex thread. |

Hiding the panel keeps the draft and any attachment in memory. An answer can continue in the background. **Stop generating** interrupts the turn.

With an empty draft, **Regenerate** and **Retry** immediately resend a question that had no attachment. If you attached text, **Review question and selection…** and **Retry** restore both parts to the draft. You can edit the question or remove the attachment before choosing **Send**. Earlier turns still contain any text already sent. To exclude those turns, start a new conversation.

The selected provider’s privacy and retention terms still apply to temporary and stopped turns.

## What's on your Mac

Open **Settings > General > Show Local History Folder** to see the app's files.

- `history.sqlite` stores saved questions, attached text, answers, titles, app identifiers, thread identifiers, and turn status in plain text. The app can save a question even if the request fails.
- `Codex` holds the CLI's separate profile. Codex can retain its own saved sessions and logs.
- `Pet.png` holds a copy of an imported [sprite sheet](docs/Pets.md). Switching to Calico can leave that file in place.

macOS preferences hold the selected model, conversation mode, shortcuts, panel width, pet settings, and any CLI path you choose. Codex manages the profile's ChatGPT credentials in Keychain by default.

**Sign in for this session** explicitly selects Codex's in-memory credential store. Codex stays running while the panel is hidden. Signing out of this session, quitting NekoPane or stopping the Codex process clears the in-memory login. This leaves any previous Keychain login alone. Your chat history follows the conversation mode you chose. NekoPane rejects unexpected credential storage modes, including file storage.

Opening **Settings > ChatGPT** can start Codex to check your account and available models. Sign-in opens your browser. NekoPane has no analytics service and disables Codex analytics in its profile.

## Removing a conversation

Open the saved conversation after generation ends. In the command palette, choose **Delete local conversation…** and confirm with **Delete**. This removes the conversation from NekoPane's database. Codex records, backups, clipboard copies, and provider records may remain.

**Settings > ChatGPT > Sign out** leaves local history intact. NekoPane groups chats by service and context within your macOS account. If you change ChatGPT accounts, a follow-up may send earlier messages under the new account. Start a new chat before sending under another account. Use separate macOS accounts if you share a Mac.
