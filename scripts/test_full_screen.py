"""Launch the synthetic document with Launch Services so it owns the active Space."""
import argparse
import json
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path


def run(panel, output):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        app = root / "Document.app"
        contents = app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy2(panel, contents / "MacOS" / "Document")
        metadata = {
            "CFBundleExecutable": "Document",
            "CFBundleName": "Document",
            "CFBundleIdentifier": "org.nekopane.tests.FullScreen",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
            "NSPrincipalClass": "NSApplication",
        }
        (contents / "Info.plist").write_bytes(plistlib.dumps(metadata))
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)], check=True)
        report = root / "focus.json"
        log = root / "errors.txt"
        subprocess.run([
            "/usr/bin/open", "-n", "-W", "--stderr", str(log), str(app),
            "--args", "--full-screen-probe", str(report),
        ], check=True, timeout=120)
        if not report.is_file():
            if log.exists():
                for line in log.read_text(errors="replace").splitlines():
                    if line.startswith("Diagnostic failed."):
                        print(line.replace(str(root), "<fixture>")[:500])
            raise RuntimeError("Missing full-screen result")
        result = json.loads(report.read_text())
        evidence = result["panel"]
        if not (result["documentFullScreenDuringPanel"] and result["focusRestored"]
                and result["documentUnchanged"] and result["selectionBefore"] == result["selectionAfter"] == [13, 5]
                and all(evidence[key] for key in ["isKey", "visible", "isOnActiveSpace"])):
            raise RuntimeError("Incomplete full-screen evidence")
        if (evidence.get("accessibilitySelection") not in ("matched", "denied")
                or evidence.get("pasteboardUnchanged") is not True):
            raise RuntimeError("Incomplete selection evidence")
        output.write_bytes(report.read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
