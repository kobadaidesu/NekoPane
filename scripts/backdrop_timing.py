"""Isolate backdrop fills during initial layout and two display-paced scrolls."""
import argparse
import json
import subprocess
import tempfile
from pathlib import Path


def validate(data, variant):
    if (data["variant"] != variant or data["sourceCharacters"] != 100_000
            or data["codeRoundTrip"] is not True or data["endMarkerVisible"] is not True
            or len(data["passes"]) != 2):
        raise ValueError("Missing comparison or invalid transcript")

    def check_drawing(drawing, enabled):
        blocks = drawing["blocks"]
        if (drawing["fill"] is not enabled or drawing["fills"] != (blocks if enabled else 0)
                or not 0 < blocks <= drawing["fragments"]
                or not 0 < drawing["draws"] == drawing["backgroundCPUms"]["n"]):
            raise ValueError("Missing paragraph walk or incorrect fill count")

    check_drawing(data["setup"], variant in ("fillBoth", "fillSetup"))
    for result in data["passes"]:
        check_drawing(result["drawing"], variant in ("fillBoth", "fillScroll"))
        scroll = result["scroll"]
        worst = scroll["longestGap"]
        if (scroll["steps"] != 120 or scroll["startPt"] != 4800 or scroll["stepPt"] != 48
                or not 1 <= worst["afterStep"] <= 120
                or worst["callbackIntervalMs"] != scroll["callbackIntervalMs"]["max"]
                or len(scroll["over50msSteps"]) != scroll["callbackIntervalMs"]["over50ms"]):
            raise ValueError("Incomplete display intervals")
        for key in ("callbackIntervalMs", "mainThreadCPUPerIntervalMs", "scrollAndLayoutWallMs", "scrollAndLayoutCPUms"):
            if scroll[key]["n"] != 120:
                raise ValueError("Incomplete scroll timing")


def run(panel, folder):
    folder.mkdir(exist_ok=True, parents=True)
    output = folder / "backdrop-timing.json"
    if output.exists():
        raise FileExistsError("Use a fresh output folder for this comparison")
    trials = []
    # Each order and its reverse balance every pair. Each condition starts at least once.
    a, b, c, d = "fillBoth", "fillSetup", "fillScroll", "fillNeither"
    for order in ((a, b, d, c), (b, c, a, d), (c, a, b, d)):
        for sequence in (order, reversed(order)):
            for variant in sequence:
                with tempfile.TemporaryDirectory() as work:
                    target = Path(work) / "trial.json"
                    subprocess.run([str(panel), "--profile-scroll", str(target), variant], check=True, timeout=80)
                    data = json.loads(target.read_text())
                validate(data, variant)
                trials.append(data)
                gaps = [p["scroll"]["longestGap"] for p in data["passes"]]
                print(len(trials), variant, [(g["afterStep"], round(g["callbackIntervalMs"], 2)) for g in gaps],
                      flush=True)
    output.write_text(json.dumps(trials, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
