"""Compare two paint methods on the same synthetic code block in fresh processes."""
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

    def check_drawing(drawing):
        fills = drawing["rectangles"] + drawing["rounded"]
        expected = drawing["interiors"] if variant == "paintRect" else 0
        if (drawing["rectangles"] != expected or not 0 <= drawing["interiors"] <= fills
                or not 0 < fills <= drawing["fragments"]
                or not 0 < drawing["draws"] == drawing["backgroundCPUms"]["n"]):
            raise ValueError("Missing paragraph walk or incorrect paint method")
        return fills

    check_drawing(data["setup"])
    for result in data["passes"]:
        if check_drawing(result["drawing"]) != result["drawing"]["draws"]:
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
    output = folder / "backdrop-paint.json"
    appearance = folder / "backdrop-appearance.json"
    if output.exists() or appearance.exists():
        raise FileExistsError("Use a fresh output folder for this comparison")
    trials = []
    pair = ("paintRounded", "paintRect")
    for index in range(8):
        for variant in pair if index % 2 == 0 else reversed(pair):
            with tempfile.TemporaryDirectory() as work:
                target = Path(work) / "trial.json"
                subprocess.run([str(panel), "--profile-scroll", str(target), variant], check=True, timeout=80)
                data = json.loads(target.read_text())
            validate(data, variant)
            trials.append(data)
            print(len(trials), variant,
                  [(p["drawing"]["rectangles"], round(p["scroll"]["longestGap"]["callbackIntervalMs"], 2))
                   for p in data["passes"]], flush=True)
    output.write_text(json.dumps(trials, indent=2, allow_nan=False) + "\n")
    subprocess.run([str(panel), "--profile-scroll", str(appearance), "paintCheck"], check=True, timeout=90)
    comparisons = json.loads(appearance.read_text())
    if len(comparisons) != 4 or not all(r["interior"] > 0 and r["boundary"] > 0 for r in comparisons):
        raise ValueError("Incomplete background comparison")
    geometry = {(t["screenMaximumHz"], t["backingScale"], t["viewportWidthPt"], t["viewportHeightPt"])
                for t in trials}
    if len(geometry) != 1:
        raise ValueError("Display or transcript size changed between trials")
    if not all(p["drawing"]["rectangles"] and p["drawing"]["extensions"]
               for t in trials if t["variant"] == "paintRect" for p in t["passes"]):
        raise ValueError("No rectangle or continuation in a candidate pass")
    if not all(r["identical"] == 55 and not r["differences"] for r in comparisons):
        raise ValueError("Paint differs from full block reference")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
