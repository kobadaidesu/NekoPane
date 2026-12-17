#!/usr/bin/env python3
"""Check two fresh NekoPane diagnostic processes on macOS. Exit 1 for leaks, 2 for an invalid test."""

import argparse
from collections import Counter
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

LEAKS = Path("/usr/bin/leaks")
SUMMARY = re.compile(rb"^Process (\d+): (\d+) leaks? for (\d+) total leaked bytes?\.?\s*$", re.MULTILINE)


class InvalidScan(Exception):
    pass


def allocation_summary(raw):
    groups = Counter()
    frames = Counter()
    for stack in re.findall(rb"(?im)^\s*Call stack:([^\r\n]*)", raw):
        libraries = re.findall(rb"\(([^() ]+)\) ", stack)
        known = [name.decode() for name in libraries if name in (
            b"AppKit", b"SwiftUI", b"CoreText", b"CoreGraphics", b"QuartzCore", b"Foundation",
            b"CoreFoundation", b"ImageIO", b"CoreServices", b"CoreUI", b"Security", b"CoreData",
            b"HIToolbox", b"SkyLight", b"TextInput", b"Carbon", b"LaunchServices",
            b"AppKitControl", b"NekoPane", b"libswiftCore.dylib", b"libobjc.A.dylib",
            b"libsystem_c.dylib", b"libdispatch.dylib",
        )]
        groups[" ".join(dict.fromkeys(known)) or "unclassified"] += 1
        for name in (b"NSApplication", b"NSPanel", b"NSWindow", b"NSMenu", b"NSStatus",
                     b"NSText", b"NSFont", b"NSUserDefaults", b"NSImage", b"NSView",
                     b"NekoPaneKit", b"NekoCore", b"PanelController", b"PetHost", b"NSGlass"):
            if name in stack:
                frames[name.decode()] += 1
    sizes = Counter(int(size) for size in re.findall(rb"0x[0-9a-fA-F]+ \[(\d+)\]", raw))
    return {"stacks": groups, "symbols": frames, "allocationSizes": sizes,
            "roots": raw.count(b"ROOT LEAK:"), "cycles": raw.count(b"ROOT CYCLE:")}


def scan(process):
    if process.poll() is not None:
        raise InvalidScan("Diagnostic app exited before the scan")
    result = subprocess.run(
        [LEAKS, "-quiet", "-noContent", str(process.pid)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env={**os.environ, "LC_ALL": "C"}, timeout=60,
    )
    if process.poll() is not None:
        raise InvalidScan("Diagnostic app exited during the scan")
    if result.returncode not in (0, 1):
        raise InvalidScan("macOS leaks could not inspect this child")
    totals = SUMMARY.findall(result.stdout)
    if len(totals) != 1:
        raise InvalidScan("Missing or ambiguous leaks summary")
    pid, count, size = map(int, totals[0])
    if pid != process.pid or result.returncode != int(count > 0) or (count == 0 and size != 0):
        raise InvalidScan("Inconsistent leaks summary")
    return {"leaks": count, "leaked_bytes": size, **allocation_summary(result.stdout)}


def trial(app, mode):
    with tempfile.TemporaryDirectory() as folder:
        marker = Path(folder).resolve() / "ready.json"
        process = subprocess.Popen(
            [app, "--measure-" + mode, marker], start_new_session=True,
            env={**os.environ, "MallocStackLogging": "1", "MallocStackLoggingDirectory": folder},
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            deadline = time.monotonic() + 60
            while not marker.exists():
                if process.poll() is not None or time.monotonic() >= deadline:
                    raise InvalidScan("Diagnostic app did not become ready")
                time.sleep(0.02)
            data = json.loads(marker.read_bytes())
            fields = ("pid", "footprintBytes", "streamedCharacters")
            if (not isinstance(data, dict) or data.get("ready") is not True
                    or any(type(data.get(key)) is not int for key in fields)
                    or data["pid"] != process.pid or data["footprintBytes"] <= 0):
                raise InvalidScan("Invalid readiness marker")
            characters = data["streamedCharacters"]
            if (mode != "after-stream" and characters != 0) or (mode == "after-stream" and characters < 100_000):
                raise InvalidScan("Unexpected synthetic reply length")
            time.sleep(2)
            counts = scan(process)
        finally:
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
        return {"streamed_characters": characters, **counts}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Executable from scripts/diagnostics.sh")
    parser.add_argument("--control", type=Path, help="AppKitControl executable")
    args = parser.parse_args()
    if sys.platform != "darwin" or not os.access(LEAKS, os.X_OK):
        parser.error("Requires macOS with /usr/bin/leaks")
    report = {}
    targets = [(args.app, mode) for mode in ("idle", "after-stream")]
    if args.control:
        targets += [(args.control, mode) for mode in ("bare", "status", "idle")]
    for app, mode in targets:
        key = ("control-" if app == args.control else "") + mode
        try:
            report[key] = trial(app.resolve(strict=True), mode)
        except InvalidScan as error:
            parser.error(f"{key} failed. {error}")
        except (ValueError, OSError, RuntimeError, subprocess.TimeoutExpired):
            parser.error(f"{mode} failed. Check the diagnostic executable, readiness marker and tool access")
    print(json.dumps(report, indent=2))
    return int(any(row["leaks"] for row in report.values()))


if __name__ == "__main__":
    raise SystemExit(main())
