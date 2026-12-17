#!/usr/bin/env python3
"""macOS leaks over repeated 100k replies. Exit 1 for new leaks, 2 for an invalid scan."""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


LEAKS = Path("/usr/bin/leaks")
SUMMARY = re.compile(rb"^Process (\d+): (\d+) (?:new )?leaks? for (\d+) total leaked bytes?\.?\s*$", re.MULTILINE)


class InvalidScan(Exception):
    pass


def run_tool(process, phase, *options):
    if process.poll() is not None:
        raise InvalidScan("Diagnostic app exited before the scan")
    result = subprocess.run(
        [LEAKS, "-quiet", "-nosources", "-noContent", *options, str(process.pid)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env={**os.environ, "LC_ALL": "C"}, timeout=60,
    )
    if process.poll() is not None or result.returncode not in (0, 1):
        raise InvalidScan(f"Failed to scan the live child during {phase}")
    return result


def attribution(process, raw):
    labels = """AppKit CoreText CoreGraphics SwiftUI QuartzCore ImageIO CoreUI
        CoreFoundation Foundation objc NSString NSView NSPasteboard NSStatus
        CFString strdup malloc strdup NSApplication NSWindow NSPanel NSTable NSText
        NSFont NSImage NSGlass NSMenu NSAnimation NSLayout NSColor NSShadow NSClip
        CFDictionary Notification observer Dispatch CGS SkyLight HIToolbox libsystem
        libdispatch libxpc libswift SwiftConcurrency libswiftCore
        _Block_copy pthread locale icu CoreServices LaunchServices
        NSProgress NSAccessibility CGFont CGPath CGContext CATransaction CALayer
        NekoPaneKit NekoCore PanelController Session Transcript Composer
        Markdown PanelPerformance PetHost Temporary NekoDelegate DiagnosticRun""".split()
    roots = re.findall(rb"(?i)Leak:\s+(0x[0-9a-f]+)\s+size=(\d+)", raw)
    counts = Counter()
    patterns = Counter()
    for addr, size in roots[:12]:
        history = subprocess.run(
            ["/usr/bin/malloc_history", str(process.pid), addr.decode()],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20,
        )
        body = history.stdout
        counts[history.returncode] += 1
        names = sorted({n for n in labels if n.encode() in body}, key=lambda n: body.index(n.encode()))
        patterns[" ".join(names) or "unclassified"] += 1
    return {"sizes": Counter(int(n) for _, n in roots), "history": counts, "patterns": patterns,
            "frames": sorted({n for n in labels if n.encode() in raw}), "stack_lines": raw.count(b"Call stack")}


def scan(process, phase, *options):
    result = run_tool(process, phase, *options)
    totals = SUMMARY.findall(result.stdout)
    if len(totals) != 1:
        raise InvalidScan(f"Expected one leaks summary during {phase}, got {len(totals)}")
    pid, count, size = map(int, totals[0])
    if pid != process.pid or result.returncode != int(count > 0) or (count == 0 and size != 0):
        raise InvalidScan(f"Inconsistent {phase} leaks summary")
    result_data = {"leaks": count, "leaked_bytes": size}
    if options:
        result_data["attribution"] = attribution(process, result.stdout)
    return result_data


def ready(process, marker, expected):
    deadline = time.monotonic() + 150
    while not marker.exists():
        if process.poll() is not None or time.monotonic() >= deadline:
            raise InvalidScan("Diagnostic app did not become ready")
        time.sleep(0.02)
    data = json.loads(marker.read_bytes())
    fields = ("pid", "footprintBytes", "streamedCharacters")
    if (not isinstance(data, dict) or data.get("ready") is not True
            or any(type(data.get(key)) is not int for key in fields)
            or data["pid"] != process.pid or data["footprintBytes"] <= 0
            or data["streamedCharacters"] != expected):
        raise InvalidScan("Invalid readiness marker or incomplete synthetic answer")
    time.sleep(2)


def trial(app):
    with tempfile.TemporaryDirectory() as folder:
        marker = Path(folder).resolve() / "ready.json"
        graph = marker.with_suffix(".memgraph")
        process = subprocess.Popen(
            [app, "--measure-leaks", marker], start_new_session=True,
            env={**os.environ, "TMPDIR": str(marker.parent), "MallocStackLogging": "1",
                 "MallocStackLoggingDirectory": str(marker.parent)},
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            ready(process, marker.with_suffix(".json.warm"), 100_000)
            before = scan(process, "baseline")
            capture = run_tool(process, "graph", "-outputGraph", graph)
            if (capture.returncode or not graph.is_file() or graph.is_symlink()
                    or not graph.stat().st_size or marker.exists()):
                raise InvalidScan("Missing baseline or premature replay")
            readings = {"after_one": before}
            for name, next_file, count in (("eleven", marker.with_suffix(".json.second"), 1_100_000),
                                           ("twenty_one", marker, 2_100_000)):
                process.stdin.write(b"\x01")
                process.stdin.flush()
                ready(process, next_file, count)
                readings["after_" + name] = scan(process, name)
                readings["added_" + name] = scan(process, "diff", "-list", f"-diffFrom={graph}")
                if count == 1_100_000:
                    second = marker.with_suffix(".second.memgraph")
                    snap = run_tool(process, "graph", "-outputGraph", second)
                    if snap.returncode or not second.is_file() or second.is_symlink() or not second.stat().st_size:
                        raise InvalidScan("Missing second baseline")
                else:
                    readings["second_ten"] = scan(process, "diff", "-list", f"-diffFrom={second}")
                print(json.dumps(readings), file=sys.stderr, flush=True)
        finally:
            if not process.stdin.closed:
                process.stdin.close()
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                    raise
        if process.returncode != 0:
            raise InvalidScan("Diagnostic app did not exit cleanly")
        return readings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Executable from scripts/diagnostics.sh")
    args = parser.parse_args()
    if sys.platform != "darwin" or not os.access(LEAKS, os.X_OK):
        parser.error("Requires macOS with /usr/bin/leaks")
    try:
        report = trial(args.app.resolve(strict=True))
    except InvalidScan as error:
        parser.error(str(error))
    except (ValueError, OSError, RuntimeError, subprocess.TimeoutExpired):
        parser.error("Check the diagnostic executable, readiness markers and tool access")
    print(json.dumps(report, indent=2))
    return int(any(report[name]["leaks"] for name in ["added_eleven", "added_twenty_one", "second_ten"]))


if __name__ == "__main__":
    raise SystemExit(main())
