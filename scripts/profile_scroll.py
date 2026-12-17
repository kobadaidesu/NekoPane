"""Profile a synthetic scroll with a fresh diagnostic process per variation."""
import argparse
import json
import math
import re
import subprocess
import tempfile
import time
from pathlib import Path


def main_thread(sample):
    inside = False
    lines = []
    for line in sample.splitlines():
        if re.match(r"^\s*\d+\s+Thread_\w+", line):
            if inside:
                break
            inside = bool(re.search(r"\s(?:com\.apple\.)?main-thread(?:\s|$)", line))
            continue
        if line.startswith(("Total number", "Binary Images:")):
            break
        if not inside:
            continue
        match = re.match(r"^[ +!:|]+\d+ .+? \(in [\w .+-]+\)", line)
        if match and not re.search(r"[/\\]|0x[\da-fA-F]+", match[0]):
            lines.append(match[0].rstrip())
    return "\n".join(lines)


def sample_main(child, target):
    deadline = time.monotonic() + 25
    while not target.with_suffix(".json.ready").exists():
        if child.poll() is not None or time.monotonic() > deadline:
            raise RuntimeError("Diagnostic app did not reach scrolling")
        time.sleep(0.025)
    raw = target.with_suffix(".sample")
    sampled = subprocess.run(
        ["/usr/bin/sample", str(child.pid), "3", "2", "-file", str(raw)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False, timeout=30,
    )
    if sampled.returncode == 0 and raw.is_file():
        return main_thread(raw.read_text(errors="replace"))
    return ""


def trial(panel, variant):
    with tempfile.TemporaryDirectory() as work:
        target = Path(work) / "profile.json"
        with subprocess.Popen([str(panel), "--profile-scroll", str(target), variant]) as child:
            try:
                symbols = sample_main(child, target) if variant == "sampled" else ""
                if child.wait(timeout=60):
                    raise RuntimeError("Scroll diagnostic failed")
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
        data = json.loads(target.read_text())
    scroll = data["scroll"]
    hz = scroll["callbackHz"]
    if data["variant"] != variant or scroll["steps"] != 120 or not math.isfinite(hz) or hz <= 0:
        raise ValueError("Missing scroll steps or wrong variant")
    drawing = data["drawing"]
    if drawing["draws"] <= 0 or drawing["fragments"] < 0:
        raise ValueError("No drawing observations")
    if not 0 <= drawing["interiors"] <= drawing["draws"]:
        raise ValueError("Invalid interior draw count")
    if (drawing["fragments"] + drawing["interiors"] > 0) != (variant in {"sampled", "full"}):
        raise ValueError("Unexpected background work")
    if drawing["backgroundCPUms"]["n"] != drawing["draws"]:
        raise ValueError("Incomplete drawing observations")
    return data, symbols


def run(panel, folder):
    folder.mkdir(exist_ok=True, parents=True)
    metrics = folder / "scroll-profile.json"
    trace = folder / "main-thread.txt"
    if metrics.exists() or trace.exists():
        raise FileExistsError("Use a fresh output folder for the scroll profile")
    trials = []
    for kind in ("full", "noBackdrop", "noBackdrop", "full", "singleStyle", "sampled"):
        data, symbols = trial(panel, kind)
        trials.append(data)
        print(kind, round(data["scroll"]["callbackHz"], 2), "callbacks/s", data["drawing"])
        if symbols:
            trace.write_text(symbols + "\n")
    metrics.write_text(json.dumps(trials, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
