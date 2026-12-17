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
        panel = result["panel"]
        display = panel["screen"]
        access = panel["accessibilitySelection"]
        if type(display) is not int or display < 0 or access not in ("matched", "denied"):
            raise RuntimeError("Invalid display or selection evidence")
        expected = {
            "documentFullScreenDuringPanel": True, "focusRestored": True, "documentUnchanged": True,
            "selectionBefore": [13, 5], "selectionAfter": [13, 5],
            "panel": {
                "screen": display, "draftLength": len("Explain defer"), "isKey": True, "visible": True,
                "isOnActiveSpace": True, "pasteboardUnchanged": True, "accessibilitySelection": access,
            },
        }
        # Compare JSON types as well as values. In Python True == 1.
        if json.dumps(result, sort_keys=True) != json.dumps(expected, sort_keys=True):
            raise RuntimeError("Unexpected full-screen evidence")
        output.write_text(json.dumps(expected, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("panel", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    run(args.panel, args.output)
