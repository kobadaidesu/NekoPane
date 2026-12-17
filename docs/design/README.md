# Panel reference

These are captures of the running Mac app at [8403fc1](https://github.com/kobadaidesu/NekoPane/commit/8403fc1fbea932619d498061b805a340f1bb408e). [The native panel run](https://github.com/kobadaidesu/NekoPane/actions/runs/50035366662) used Japanese system labels, an isolated profile and a scripted Go answer. `answer-panel.png` is the current light-appearance baseline. No external concept art is bundled.

| State | What to check |
| --- | --- |
| [Ready to type](input.png) | One line, no title bar, and the cat’s paws touching the panel edge |
| [Answer in light mode](answer-panel.png) | Question, readable code, Copy code, and the last line above the controls |
| [Answer in dark mode](answer-dark.png) | Equivalent layout and syntax contrast |
| [Follow-up](follow-up.png) | Both turns and an empty composer |
| [Dismiss and reopen](demo.gif) | The same two turns return after Escape |

The hosted desktop did not provide a usable screen capture. The recorder used AppKit’s `cacheDisplay` on the live panel content, composited the pet layer and used an opaque system background on a solid canvas. The images show the native text, spacing and controls. Check glass, shadow, color blending and motion on a Mac. The GIF uses scripted pauses and sampled states. Use the timing probes to measure speed.

## Record another run

Use a clean Mac desktop. Quit the normal app first. The [capture code](../../Sources/NekoPane/Diagnostics/ScreenRun.swift) is compiled only for a diagnostic build.

```sh
panel="$(scripts/diagnostics.sh)"
"$panel" --screenshots dist/evidence/demo -AppleLanguages "(ja)"
python3 scripts/demo.py dist/evidence/demo dist/demo.gif
```

The GIF command needs Python 3 and FFmpeg with `ffprobe`. It reads the frame order and durations from `capture.json` and verifies them after encoding. The source PNGs stay unchanged. Copy `answer-light.png` to `answer-panel.png` when updating the reference after review.

Inspect every exported frame for private content before sharing a new recording. The [panel workflow](../../.github/workflows/panel.yml) uses a clean desktop and a synthetic fixture.
