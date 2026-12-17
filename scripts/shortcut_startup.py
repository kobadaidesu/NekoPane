"""Compare two editor ages on an isolated test desktop with keyboard posting allowed."""
from pathlib import Path
import json
import sys
import tempfile

from test_vscode import VERSION, exercise, vscode


def compare(diagnostic, target):
    if target.exists() or sys.platform != "darwin":
        raise RuntimeError("Use a fresh output path on a disposable Mac desktop")
    reports = []
    with tempfile.TemporaryDirectory(prefix="np-code-") as folder:
        code = vscode(Path(folder).resolve(), True)
        for index, settle in enumerate([0, 5, 5, 0] * 3, 1):
            with tempfile.TemporaryDirectory(prefix="np-editor-") as work:
                report = exercise(Path(work).resolve(), code, diagnostic, time_shortcuts=True, settle=settle)
            panel = report["panel"]
            if (not report["leftArrowReachedGoEditor"] or report["before"]["version"] != VERSION
                    or panel["invocation"] != "CGEvent" or panel["hotKeyEvents"] != 50
                    or panel["chunks"] != 11 or panel["turns"] != 2
                    or not settle * 1000 <= report["delayMs"] < settle * 1000 + 1000):
                raise RuntimeError(f"Incomplete comparison at editor launch {index}")
            report["settleSeconds"] = settle
            reports.append(report)
            target.write_text(json.dumps(reports, indent=2, allow_nan=False) + "\n")
            print("Launch", index, "wait", settle,
                  [sum(s["submissionMs"] > 50 for s in panel["reopens"][k]) for k in ("empty", "twoTurns")],
                  flush=True)


if __name__ == "__main__":
    compare(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]))
