# Draw a pet for NekoPane

The built-in calico and app icon are original Core Graphics drawings under the project's MIT license. You can also use your own PNG sprite sheet.

## Make a sheet

1. Choose a frame size with a 16:9 aspect ratio. A 256 × 144 pixel frame fits the default panel at 2× resolution.
2. Draw seven rows in the order below. Give each row the same number of frames.
3. Place the resting pose in the leftmost column. Keep the paws near the panel edge, eight ninths of the way down each frame.
4. Export a single transparent PNG. Omit margins between frames.

| Row from the top | State | Suggested movement |
| --- | --- | --- |
| 1 | Idle | Blink |
| 2 | Sleeping | Breathe out |
| 3 | Listening | Prick up the ears |
| 4 | Thinking | Tilt the head |
| 5 | Responding | Curl the tail |
| 6 | Completed | Smile |
| 7 | Error | Raise an eyebrow |

A still sheet with one 256 × 144 frame per row measures 256 × 1,008 pixels. Four frames per row make a 1,024 × 1,008 sheet.

## File limits

- Each frame must be 64 to 512 pixels wide.
- Use one to eight columns. Each row plays once from left to right at eight frames per second, then returns to the first frame. Reduce Motion keeps the first frame on screen.
- Keep the whole image at or below 4,194,304 pixels and the file at or below 8 MiB.
- Select a regular PNG file on a local disk. Animated PNGs and symbolic links are unsupported.

NekoPane reads this grid directly. Convert sheets with a different layout before import. Share only artwork you have permission to distribute.
