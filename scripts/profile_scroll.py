"""Sample only the child diagnostic app. Keep counts and symbols for the main thread."""
import argparse
import json
import re
import subprocess
import tempfile
import time
from pathlib import Path


def main_thread(sample):
    inside = False
    lines = []
    for line in sample.splitlines():
        if not inside:
            inside = "Thread_" in line and ("main-thread" in line or "com.apple.main-thread" in line)
            continue
        if "Thread_" in line or line.startswith(("Total number", "Binary Images:")):
            break
        match = re.match(r"^[ +!:|]+\d+ .+? \(in [\w .+-]+\)", line)
        if match and "/" not in match[0] and "\\" not in match[0]:
            lines.append(match[0].rstrip())
    return "\n".join(lines)


def run(panel, folder):
    folder.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory() as work:
        target = Path(work) / "profile.json"
        with subprocess.Popen([str(panel), "--profile-scroll", str(target)]) as child:
            try:
                deadline = time.monotonic() + 25
                while not target.with_suffix(".json.ready").exists():
                    if child.poll() is not None or time.monotonic() > deadline:
                        raise RuntimeError("Diagnostic app did not reach scrolling")
                    time.sleep(0.025)
                raw = Path(work) / "sample.txt"
                sampled = subprocess.run(
                    ["/usr/bin/sample", str(child.pid), "3", "2", "-file", str(raw)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=30,
                )
                if sampled.returncode == 0 and raw.is_file():
                    symbols = main_thread(raw.read_text(errors="replace"))
                    if symbols:
                        (folder / "main-thread.txt").write_text(symbols + "\n")
                if child.wait(timeout=210):
                    raise RuntimeError("Scroll diagnostic failed")
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
                if target.is_file():
                    (folder / "scroll-profile.json").write_bytes(target.read_bytes())
    for trial in json.loads((folder / "scroll-profile.json").read_text()):
        print(trial["variant"], round(trial["scroll"]["callbackHz"], 2), "callbacks/s", trial["drawing"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
