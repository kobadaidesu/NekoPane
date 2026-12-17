#!/usr/bin/env python3
"""Require a Swift Testing result for every discovered test in the CI build."""

from collections import Counter
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET


CORE_LOOPBACK = "NekoCoreTests.installedCodexStreamsWithLocalProvider()"
PANEL_LOOPBACK = "NekoPaneTests.panelTalksThroughInstalledCodex()"


def verify(folder, listing, native):
    names = [name.replace("/", ".") for name in listing.splitlines()
             if name.startswith(("NekoCoreTests.", "NekoPaneTests."))]
    deferred = {CORE_LOOPBACK}
    if native:
        deferred.add(PANEL_LOOPBACK)
    if not deferred.issubset(names) or "NekoCoreTests.installedCodexUsesAnEmptyProfile()" not in names:
        raise RuntimeError("SwiftPM did not discover the expected test targets")
    check_reports(folder, names, deferred)


def check_reports(folder, names, deferred=frozenset()):
    expected = Counter(names)
    completed, skipped = Counter(), set()
    for file in folder.glob("*.xml"):
        try:
            report = ET.parse(file)
        except ET.ParseError as error:
            raise RuntimeError(f"Incomplete report {file.name}. The test process may have exited early.") from error
        for case in report.iter("testcase"):
            name = case.attrib["classname"] + "." + case.attrib["name"]
            if case.find("failure") is not None or case.find("error") is not None:
                raise RuntimeError(f"Failed test {name}")
            if case.find("skipped") is not None:
                skipped.add(name)
            completed[name] += 1

    if expected != completed:
        diff = list((expected - completed) + (completed - expected))
        raise RuntimeError(f"Found {sum(completed.values())}/{sum(expected.values())} results. Mismatch {diff[:5]}")
    if skipped != deferred:
        raise RuntimeError(f"Unexpected skip list {sorted(skipped)}")
    print(f"Completed {sum(completed.values()) - len(skipped)}. Deferred to loopback runs {len(skipped)}.")


def main():
    if not os.environ.get("NEKOPANE_TEST_CODEX"):
        raise SystemExit("Set NEKOPANE_TEST_CODEX to the native Codex executable.")
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        subprocess.run(["swift", "test", "--xunit-output", folder / "suite.xml"], check=True)
        listing = subprocess.check_output(["swift", "test", "list", "--skip-build"], text=True)
        verify(folder, listing, sys.platform == "darwin")


if __name__ == "__main__":
    main()
