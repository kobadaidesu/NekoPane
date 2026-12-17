#!/usr/bin/env python3
"""Measure a hidden NekoPane release executable in fresh, isolated processes."""

import argparse
import json
import math
import os
import platform
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import NamedTuple


SERVER_MODES = {"with-codex", "combined"}


class Process(NamedTuple):
    parent: int
    rss: int
    cpu: float
    name: str


def cpu_time(value):
    days, _, rest = value.rpartition("-")
    parts = reversed(rest.split(":"))
    return int(days or 0) * 86400 + sum(float(part) * 60**i for i, part in enumerate(parts))


def parse_ps(text):
    rows = {}
    for line in text.splitlines():
        pid, parent, rss, cpu, command = line.split(None, 4)
        rows[int(pid)] = Process(int(parent), int(rss) * 1024, cpu_time(cpu), Path(command).name)
    return rows


def snapshot():
    start = time.monotonic()
    if sys.platform == "darwin":
        text = subprocess.check_output(["ps", "-Aww", "-o", "pid=,ppid=,rss=,time=,comm="],
                                       text=True, errors="replace", env={**os.environ, "LC_ALL": "C"})
        rows = parse_ps(text)
    else:
        ticks, page = os.sysconf("SC_CLK_TCK"), os.sysconf("SC_PAGE_SIZE")
        rows = {}
        for path in Path("/proc").glob("[0-9]*/stat"):
            try:
                record = path.read_text(errors="replace")
            except (PermissionError, FileNotFoundError, ProcessLookupError):
                continue
            prefix, _, rest = record.rpartition(")")
            fields = rest.split()
            rows[int(path.parent.name)] = Process(int(fields[1]), int(fields[21]) * page,
                                                  (int(fields[11]) + int(fields[12])) / ticks,
                                                  prefix.partition("(")[2])
    return (start + time.monotonic()) / 2, rows


def descendants(rows, root):
    group = {root}
    while True:
        children = {pid for pid in rows if rows[pid].parent in group}
        if children <= group:
            return group
        group.update(children)


def profile(pid, mode, codex, seconds):
    start, before = snapshot()
    time.sleep(seconds)
    end, after = snapshot()
    tree = descendants(before, pid)
    if tree != descendants(after, pid) or not tree <= before.keys() & after.keys():
        raise RuntimeError("App exited or its process tree changed during measurement")
    if any(before[i].rss <= 0 or after[i].rss <= 0 for i in tree):
        raise RuntimeError("A process exited or has no measurable resident memory")
    if any(before[i].name != after[i].name or after[i].cpu < before[i].cpu for i in tree):
        raise RuntimeError("Process identity or CPU counters changed")
    server = {i for i in tree - {pid} if "codex" in after[i].name.lower() or
              (codex and after[i].name == codex.name)}
    if len(server) != int(mode in SERVER_MODES):
        raise RuntimeError("Unexpected server count. Pass the native Codex executable")
    groups = {"app": {pid}, "tree": tree}
    if server:
        groups["codex"] = server
    window = {i for i in before.keys() & after.keys() if before[i].name == after[i].name == "WindowServer"}
    if window:
        groups["windowserver"] = window
    result = {"seconds": end - start, "tree_size": len(tree)}
    for scope, ids in groups.items():
        cpu = sum(after[i].cpu - before[i].cpu for i in ids)
        result[scope + "_cpu_pct"] = 100 * cpu / (end - start)
        result[scope + "_rss_mb"] = sum(after[i].rss for i in ids) / 1e6
    return result


def trial(mode, args):
    with tempfile.TemporaryDirectory() as folder:
        marker = Path(folder).resolve() / "ready.json"
        command = [args.app, "--measure-" + mode, marker]
        if mode in SERVER_MODES:
            command.append(args.codex)
        start = time.monotonic()
        process = subprocess.Popen(command, stdout=subprocess.DEVNULL, start_new_session=True)
        try:
            while not marker.exists():
                if process.poll() is not None:
                    raise RuntimeError(f"{mode} exited before readiness with code {process.returncode}")
                if time.monotonic() - start > 60:
                    raise TimeoutError(f"{mode} missing readiness marker after 60 s")
                time.sleep(0.001)
            ready_ms = 1000 * (time.monotonic() - start)
            data = json.loads(marker.read_text())
            if data["ready"] is not True or data["pid"] != process.pid or data["footprintBytes"] <= 0:
                raise RuntimeError(f"{mode} produced an invalid readiness marker")
            if mode in {"after-stream", "combined"} and data["streamedCharacters"] < 100_000:
                raise RuntimeError("Incomplete synthetic stream")
            time.sleep(args.settle)
            metrics = profile(process.pid, mode, args.codex, args.seconds)
            if mode in {"first-frame", "preloaded-frame"}:
                if type(data["firstFrameMs"]) not in (float, int) or not 0 < data["firstFrameMs"] <= ready_ms:
                    raise RuntimeError("Missing or invalid first invocation")
                metrics["first_invoke_to_flush_ms"] = data["firstFrameMs"]
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
                    raise
        if process.returncode != 0:
            raise RuntimeError(f"{mode} did not exit cleanly, code {process.returncode}")
        return {"mode": mode, "ready_ms": ready_ms, "app_footprint_ready_mb": data["footprintBytes"] / 1e6,
                **metrics}


def describe(values):
    ordered = sorted(values)
    n = len(ordered)
    return {"n": n, "p50": statistics.median(ordered), "p95": ordered[math.ceil(n * .95) - 1],
            "min": ordered[0], "max": ordered[-1]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--codex", type=Path, help="Also measure with the specified native server binary")
    parser.add_argument("--after-stream", action="store_true", help="Also render a synthetic answer and hide")
    parser.add_argument("--compare-preload", action="store_true", help="Compare eager loading and a cold first panel")
    parser.add_argument("--runs", type=int, default=11, help="Fresh processes per mode")
    parser.add_argument("--settle", type=float, default=2, help="Seconds between readiness and measurement")
    parser.add_argument("--seconds", type=float, default=10, help="Idle time per process")
    parser.add_argument("--output", type=Path, help="Write raw trials and summary JSON to this file")
    args = parser.parse_args()
    if sys.platform not in ("darwin", "linux"):
        parser.error("Use macOS or Linux")
    if args.runs < 1 or not (0 < args.seconds < math.inf and 0 <= args.settle < math.inf):
        parser.error("Use positive runs and seconds, and nonnegative settle time")
    args.app = args.app.resolve(strict=True)
    modes = ["idle"]
    if args.compare_preload:
        modes.extend(["preloaded", "first-frame", "preloaded-frame"])
    if args.codex:
        args.codex = args.codex.resolve(strict=True)
        modes.append("with-codex")
    if args.after_stream:
        modes.append("after-stream")
        if args.codex:
            modes.append("combined")
    samples, summary = [], {}
    host = {"system": platform.system(), "version": platform.mac_ver()[0] or platform.release(),
            "arch": platform.machine(), "cpus": os.cpu_count(), "initial_load": os.getloadavg()}
    for index in range(args.runs):
        for mode in modes if index % 2 == 0 else reversed(modes):
            print(f"Trial {index + 1}/{args.runs} {mode}", file=sys.stderr, flush=True)
            samples.append(trial(mode, args))
    for mode in modes:
        group = [row for row in samples if row["mode"] == mode]
        fields = sorted(set().union(*group) - {"mode"})
        summary[mode] = {key: describe(row[key] for row in group if key in row) for key in fields}
    report = {"host": host, "settle_seconds": args.settle, "seconds": args.seconds, "runs": args.runs,
              "units": "MB = 1000000 bytes. CPU = percent of one core.", "summary": summary, "samples": samples}
    text = json.dumps(report, indent=2, allow_nan=False)
    if args.output:
        args.output.write_text(text + "\n")
    print(text)


if __name__ == "__main__":
    main()
