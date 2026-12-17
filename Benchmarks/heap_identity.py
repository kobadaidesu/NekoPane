"""Compare two pre-replay snapshots and one post-replay snapshot of one disposable child."""

from collections import Counter
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

from leaks import InvalidScan, LEAKS, SUMMARY, ready


def aggregate(result, pid):
    totals = SUMMARY.findall(result.stdout)
    if len(totals) != 1:
        return {"invalid": "summary"}
    found, count, size = map(int, totals[0])
    if found != pid or result.returncode != int(count > 0) or bool(count) != bool(size):
        return {"invalid": "identity_or_status"}
    sizes = Counter(map(int, re.findall(rb"(?i)\bLeak:\s+0x[0-9a-f]+\s+size=(\d+)\b", result.stdout)))
    row = {"leaks": count, "leaked_bytes": size}
    listed = sum(sizes.values())
    listed_bytes = sum(k * n for k, n in sizes.items())
    if listed != count or listed_bytes != size:
        row.update(invalid="size_list", listed=listed, listed_bytes=listed_bytes)
    else:
        row["size_counts"] = sizes
    return row


def run(app, folder, report):
    a, b, final = [folder / (name + ".memgraph") for name in ("warm_a", "warm_b", "final")]
    marker = folder / "ready.json"
    env = {k: v for k, v in os.environ.items() if not k.startswith("MallocStackLogging")}
    env["TMPDIR"] = str(folder)
    deadline = time.monotonic() + 150
    child = subprocess.Popen(
        [app, "--measure-leaks", marker], start_new_session=True, env=env,
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )

    def tool(*args):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise InvalidScan()
        return subprocess.run(
            [LEAKS, "-quiet", "-nostacks", "-noContent", *args], env={**env, "LC_ALL": "C"},
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=min(40, remaining),
        )

    def capture(graph):
        if child.poll() is not None:
            raise InvalidScan()
        try:
            result = tool("-outputGraph", graph, str(child.pid))
            if (child.poll() is not None or result.returncode or graph.is_symlink()
                    or not graph.is_file() or not graph.stat().st_size):
                raise InvalidScan()
        except (InvalidScan, OSError, subprocess.TimeoutExpired):
            report[graph.stem] = {"invalid": "capture"}
            raise

    def scan(name, target, baseline=None):
        if target == str(child.pid) and child.poll() is not None:
            raise InvalidScan()
        options = [f"-diffFrom={baseline}"] if baseline else []
        try:
            report[name] = aggregate(tool("-list", *options, target), child.pid)
        except (InvalidScan, subprocess.TimeoutExpired):
            report[name] = {"invalid": "timeout"}
        except (OSError, ValueError):
            report[name] = {"invalid": "tool"}

    try:
        ready(child, marker.with_suffix(".json.warm"), 100_000)
        capture(a)
        capture(b)
        scan("pre_send", str(child.pid), a)
        if child.poll() is not None or marker.exists():
            raise InvalidScan()
        with child.stdin:
            child.stdin.write(b"\x01")
        ready(child, marker, 1_100_000)
        capture(final)
        scan("post_send", str(child.pid), a)
        if child.poll() is not None:
            raise InvalidScan()
    finally:
        child.stdin.close()
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
                raise
    if child.returncode:
        raise InvalidScan()

    scan("warm_a", a)
    scan("warm_b", b)
    scan("final", final)
    twin = folder / "copy.memgraph"
    shutil.copyfile(a, twin)
    scan("copy_a", twin, a)
    scan("a_to_b", b, a)
    scan("b_to_a", a, b)
    scan("a_to_final", final, a)
    scan("a_to_final_repeat", final, a)
    scan("final_to_a", a, final)
    scan("b_to_final", final, b)


def main():
    report = {}
    try:
        if sys.platform != "darwin" or len(sys.argv) != 2:
            raise InvalidScan()
        with tempfile.TemporaryDirectory() as folder:
            run(Path(sys.argv[1]).resolve(strict=True), Path(folder).resolve(), report)
    except (InvalidScan, OSError, ValueError, RuntimeError, subprocess.TimeoutExpired):
        report["run"] = {"invalid": "child_or_capture"}
    print(json.dumps(report, indent=2))
    if any("invalid" in row for row in report.values()):
        return 2
    return int(any(row["leaks"] for name, row in report.items() if name not in {"warm_a", "warm_b", "final"}))


if __name__ == "__main__":
    raise SystemExit(main())
