#!/usr/bin/env python3
"""macOS leaks over repeated 100k replies. Exit 1 for new leaks, 2 for an invalid scan."""

import argparse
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
        [LEAKS, "-quiet", "-nostacks", "-noContent", *options, str(process.pid)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        env={**os.environ, "LC_ALL": "C"}, timeout=60,
    )
    if process.poll() is not None or result.returncode not in (0, 1):
        raise InvalidScan(f"Failed to scan the live child during {phase}")
    return result


def scan(process, phase, *options):
    result = run_tool(process, phase, *options)
    totals = SUMMARY.findall(result.stdout)
    if len(totals) != 1:
        raise InvalidScan(f"Expected one leaks summary during {phase}, got {len(totals)}")
    pid, count, size = map(int, totals[0])
    if pid != process.pid or result.returncode != int(count > 0) or (count == 0 and size != 0):
        raise InvalidScan(f"Inconsistent {phase} leaks summary")
    return {"leaks": count, "leaked_bytes": size}


def ready(process, marker, expected):
    deadline = time.monotonic() + 60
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


def trial(app, *, stack_logging=False):
    with tempfile.TemporaryDirectory() as folder:
        marker = Path(folder).resolve() / "ready.json"
        graph = marker.with_suffix(".memgraph")
        env = {key: value for key, value in os.environ.items() if not key.startswith("MallocStackLogging")}
        env["TMPDIR"] = str(marker.parent)
        if stack_logging:
            env.update(MallocStackLogging="1", MallocStackLoggingDirectory=str(marker.parent))
        process = subprocess.Popen(
            [app, "--measure-leaks", marker], start_new_session=True, env=env,
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            ready(process, marker.with_suffix(".json.warm"), 100_000)
            before = scan(process, "baseline")
            capture = run_tool(process, "graph", "-outputGraph", graph)
            if (capture.returncode or not graph.is_file() or graph.is_symlink()
                    or not graph.stat().st_size or marker.exists()):
                raise InvalidScan("Missing baseline or premature replay")
            with process.stdin:
                process.stdin.write(b"\x01")
            ready(process, marker, 1_100_000)
            after = scan(process, "final")
            added = scan(process, "diff", f"-diffFrom={graph}")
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
        return {"after_one": before, "after_eleven": after, "new_since_first": added}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Executable from scripts/diagnostics.sh")
    parser.add_argument("--stack-logging", action="store_true",
                        help="Enable malloc stack logging in the disposable child")
    args = parser.parse_args()
    if sys.platform != "darwin" or not os.access(LEAKS, os.X_OK):
        parser.error("Requires macOS with /usr/bin/leaks")
    try:
        report = trial(args.app.resolve(strict=True), stack_logging=args.stack_logging)
    except InvalidScan as error:
        parser.error(str(error))
    except (ValueError, OSError, RuntimeError, subprocess.TimeoutExpired):
        parser.error("Check the diagnostic executable, readiness markers and tool access")
    print(json.dumps(report, indent=2))
    return int(report["new_since_first"]["leaks"] > 0)


if __name__ == "__main__":
    raise SystemExit(main())
