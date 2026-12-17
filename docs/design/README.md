# Panel reference

These are captures of the running Mac app at [554dec5](https://github.com/kobadaidesu/NekoPane/commit/554dec5532a0134eaef4c07cd3de1a16efb2204a). [The native panel run](https://github.com/kobadaidesu/NekoPane/actions/runs/50043875392) used Japanese system labels, an isolated profile and a scripted Go answer. `answer-panel.png` is the current light-appearance baseline. No external concept art is bundled.

| State | What to check |
| --- | --- |
| [Ready to type](input.png) | One line, no title bar, and the cat’s paws touching the panel edge |
| [Waiting](thinking.png) | The question stays visible while the send button changes to Stop |
| [Streaming](streaming.png) | The partial Go example already has syntax colors before the closing fence arrives |
| [Answer in light mode](answer-panel.png) | Question, readable code, Copy code, and the last line above the controls |
| [Answer in dark mode](answer-dark.png) | Equivalent layout and syntax contrast |
| [Follow-up](follow-up.png) | Both turns and an empty composer |
| [Dismiss and reopen](demo.gif) | The same two turns return after Escape |
| [Command search](commands.png) | Seven complete rows on open, with focus in the search field |
| [No match](no-results.png) | Return leaves the search open and the conversation intact |
| [Attachment](attachment.png) | A scrollable selection with its own remove button |
| [Offline](offline.png) | An actionable error under the unanswered question |
| [Retry](review.png) | Check or remove the selected code before sending again |

The attachment is a fixed snippet inserted into the draft. These images verify the review and recovery UI. They cannot demonstrate a successful Accessibility read in another app.

The hosted desktop did not provide a usable screen capture. The recorder used AppKit’s `cacheDisplay` on the live panel content, composited the pet layer and used an opaque system background on a solid canvas. The images show the native text, spacing and controls. Check glass, shadow, color blending and motion on a Mac. The GIF uses scripted pauses and sampled states. Use the timing probes to measure speed.

## Settings

In [a later native run](https://github.com/kobadaidesu/NekoPane/actions/runs/50052674003), Command-comma hid the panel and opened a key Settings window. The recorder captured the content area of each tab over the system window background. The isolated profile had no CLI. The test checked that no Codex process started.

| Tab | What to check |
| --- | --- |
| [General](settings-general.png) | Per-app context is selected. The user can open macOS Accessibility settings and the local history folder. |
| [ChatGPT](settings-account.png) | The [0.1.2 capture](https://github.com/kobadaidesu/NekoPane/actions/runs/50088772220) shows the Keychain and session sign-in choices. Both stay disabled until an executable is available. |
| [Shortcuts](settings-shortcuts.png) | The two global shortcuts appear first. All 17 controls and Restore Defaults fit without scrolling. |
| [Pet](settings-pet.png) | The built-in calico rests above the panel. Keeping it on the desktop is optional. |

## Record another run

Use a clean Mac desktop. Quit the normal app first. The [capture code](../../Sources/NekoPane/Diagnostics/ScreenRun.swift) is compiled only for a diagnostic build.

```sh
panel="$(scripts/diagnostics.sh)"
"$panel" --screenshots dist/evidence/demo -AppleLanguages "(ja)"
python3 scripts/demo.py dist/evidence/demo dist/demo.gif
```

The GIF command needs Python 3 and FFmpeg with `ffprobe`. It reads the frame order and durations from `capture.json` and verifies them after encoding. The source PNGs stay unchanged. Copy `answer-light.png` to `answer-panel.png` when updating the reference after review.

Inspect every exported frame for private content before sharing a new recording. The [panel workflow](../../.github/workflows/panel.yml) uses a clean desktop and a synthetic fixture.
