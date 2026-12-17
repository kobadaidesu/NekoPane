"""Compare four paint methods on the same synthetic code block in fresh processes."""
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

    def check_drawing(drawing, scrolling):
        fills = drawing["rectangles"] + drawing["rounded"] + drawing["layers"]
        expected = fills if variant == "paintInterior" and scrolling else 0
        tiles = fills if variant == "paintLayer" else 0
        if (drawing["rectangles"] != expected or drawing["layers"] != tiles
                or not 0 <= drawing["interiors"] <= fills
                or not 0 < fills <= drawing["fragments"] or len(drawing["edges"]) != fills
                or not 0 < drawing["draws"] == drawing["backgroundCPUms"]["n"]
                or not 0 <= drawing["contiguous"] <= drawing["laidOut"] <= drawing["matching"] <= drawing["adjacent"]):
            raise ValueError("Missing paragraph walk or incorrect paint method")
        return fills

    check_drawing(data["setup"], False)
    for result in data["passes"]:
        if check_drawing(result["drawing"], True) != result["drawing"]["draws"]:
            raise ValueError("Expected one code background per timed draw")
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
    output = folder / "backdrop-layers.json"
    if output.exists():
        raise FileExistsError("Use a fresh output folder for this comparison")
    trials = []
    a, b, c, d = "paintRounded", "paintInterior", "paintBacking", "paintLayer"
    for order in ((a, b, d, c), (b, c, a, d), (c, a, b, d)):
        for sequence in (order, reversed(order)):
            for variant in sequence:
                with tempfile.TemporaryDirectory() as work:
                    target = Path(work) / "trial.json"
                    subprocess.run([str(panel), "--profile-scroll", str(target), variant], check=True, timeout=80)
                    data = json.loads(target.read_text())
                trials.append(data)
                output.write_text(json.dumps(trials, indent=2, allow_nan=False) + "\n")
                validate(data, variant)
                print(len(trials), variant, [round(p["scroll"]["longestGap"]["callbackIntervalMs"], 2)
                                             for p in data["passes"]], flush=True)
    geometry = {(t["screenMaximumHz"], t["backingScale"], t["viewportWidthPt"], t["viewportHeightPt"])
                for t in trials}
    if len(geometry) != 1:
        raise ValueError("Display or transcript size changed between trials")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
