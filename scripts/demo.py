"""Assemble a looping GIF from NekoPane's --screenshots folder using FFmpeg and ffprobe."""
import argparse
import itertools
import json
import struct
import subprocess
import tempfile
from pathlib import Path


def read_capture(folder):
    frames = json.loads((folder / "capture.json").read_text(encoding="utf-8"))
    sizes = set()
    playlist = []
    delays = []
    for frame in frames:
        ms = frame["holdMs"]
        if ms == 0 and "file" not in frame:
            continue
        name = f"frames/{len(delays):03d}.png"
        if frame.get("file") != name or not isinstance(ms, int) or ms % 10 or not 20 <= ms <= 655_350:
            raise ValueError(f"Expected {name} with a GIF-compatible holdMs")
        with (folder / name).open("rb") as photo:
            header = photo.read(24)
        if len(header) != 24 or not header.startswith(b"\x89PNG\r\n\x1a\n"):
            raise ValueError(f"Invalid PNG at {name}")
        sizes.add(struct.unpack(">II", header[16:24]))
        delays.append(ms // 10)
        playlist.append(f"file file:{name}\noption framerate 100\nduration {ms}ms\n")
    if len(sizes) != 1:
        raise ValueError("Expected a nonempty recording with one canvas size")
    return "".join(playlist), delays, sizes.pop()


def assemble(folder, output):
    playlist, delays, size = read_capture(folder)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        gif = Path(work).absolute() / "demo.gif"
        subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "pipe,file",
            "-f", "concat", "-safe", "0", "-i", "pipe:0", "-filter_complex",
            "split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=none:diff_mode=rectangle",
            "-fps_mode", "passthrough", "-loop", "0", "-final_delay", str(delays[-1]), gif,
        ], cwd=folder, input=playlist, text=True, check=True)
        report = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-show_entries", "stream=time_base,duration_ts,width,height:frame=pts",
            "-of", "json", gif,
        ]))
        stream = report["streams"][0]
        times = [frame["pts"] for frame in report["frames"]] + [stream["duration_ts"]]
        if stream["time_base"] != "1/100" or times != list(itertools.accumulate(delays, initial=0)):
            raise ValueError("Encoded GIF timing differs from capture.json")
        if (stream["width"], stream["height"]) != size:
            raise ValueError("Encoded GIF dimensions differ from the captured frames")
        gif.replace(output)
    print(f"{output}  {size[0]}×{size[1]}  {len(delays)} frames  "
          f"{sum(delays) / 100:.2f} s  {output.stat().st_size} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Directory containing capture.json and frames")
    parser.add_argument("output", type=Path, help="GIF file to create or replace")
    args = parser.parse_args()
    if args.output.suffix.lower() != ".gif":
        parser.error("Expected a .gif output file")
    assemble(args.folder, args.output)
