#!/usr/bin/env python3
"""Check focus and selection through an isolated VS Code extension test on macOS."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import signal
import subprocess
import tempfile
import time


EXTENSION = Path(__file__).resolve().parent / "vscode"
VERSION = "1.151.0"
ARCHIVES = {
    "arm64": ("darwin-arm64", "8c989517a3b48e8e76e27265c82bfe37b4817919aa67d6303aa5a0e7531a6624"),
    "x86_64": ("darwin", "26ef6851ce3059962830f876eb754a768a588c423e4c33ef89e20e842d25e027"),
}


def vscode(root, download):
    app = Path("/Applications/Visual Studio Code.app")
    if not app.is_dir():
        if not download:
            raise RuntimeError("Install VS Code or pass --download-if-missing")
        target, checksum = ARCHIVES[platform.machine()]
        archive = root / "editor.zip"
        subprocess.run([
            "/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
            "--proto", "=https", "--retry", "2", "--max-time", "180", "--output", archive,
            f"https://update.code.visualstudio.com/{VERSION}/{target}/stable",
        ], check=True)
        digest = hashlib.sha256()
        with archive.open("rb") as stream:
            for block in iter(lambda: stream.read(1 << 20), b""):
                digest.update(block)
        if digest.hexdigest() != checksum:
            raise RuntimeError("VS Code archive checksum mismatch")
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, root], check=True)
        app = root / app.name
    requirement = 'anchor apple generic and identifier "com.microsoft.VSCode" and certificate leaf[subject.OU] = "UBF8T346G9"'
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", f"-R={requirement}", app], check=True)
    with (app / "Contents/Info.plist").open("rb") as info:
        return app / "Contents/MacOS" / plistlib.load(info)["CFBundleExecutable"]


def exercise(root, code, diagnostic):
    for folder in ["sample", "profile/User", "extensions", "home"]:
        (root / folder).mkdir(parents=True)
    file = root / "sample/main.go"
    file.write_bytes((EXTENSION / "main.go").read_bytes())
    settings = {
        "security.workspace.trust.startupPrompt": "never", "telemetry.telemetryLevel": "off",
        "workbench.startupEditor": "none", "extensions.ignoreRecommendations": True,
        "chat.disableAIFeatures": True, "git.enabled": False, "extensions.autoUpdate": False,
        "workbench.welcomePage.walkthroughs.openOnInstall": False, "update.mode": "none",
    }
    (root / "profile/User/settings.json").write_text(json.dumps(settings))
    env = {
        "HOME": str(root / "home"), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh",
        "LANG": "en_US.UTF-8", "TMPDIR": str(root), "NEKOPANE_EDITOR_DIR": str(root),
    }
    args = [
        code, "--new-window", "--skip-welcome", "--skip-release-notes", "--disable-updates",
        "--disable-crash-reporter", "--disable-telemetry", "--force-disable-user-env",
        "--use-inmemory-secretstorage", "--disable-gpu",
        "--user-data-dir", root / "profile", "--extensions-dir", root / "extensions",
        f"--extensionDevelopmentPath={EXTENSION}", f"--extensionTestsPath={EXTENSION / 'test.js'}",
        root / "sample", file,
    ]
    def report_failure():
        stage = root / "stage"
        print("Last editor stage:", stage.read_text() if stage.exists() else "extension test has not started")
        for log in (root / "profile/logs").glob("*/window*/exthost/exthost.log"):
            for entry in log.read_text(errors="replace").splitlines()[-60:]:
                if "[error]" in entry or "extension test" in entry.lower():
                    print(entry.replace(str(root), "<temp>")[:300])

    with subprocess.Popen(args, cwd=root, env=env, start_new_session=True) as editor:
        try:
            deadline = time.monotonic() + 90
            while not (root / "before.json").exists():
                if editor.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("VS Code did not open the test selection")
                time.sleep(0.05)
            env["NEKOPANE_EDITOR_PID"] = str(editor.pid)
            subprocess.run([diagnostic, "--editor-probe", root / "panel.json"],
                           cwd=root, env=env, check=True, timeout=45)
            if editor.wait(timeout=15) != 0:
                raise RuntimeError("The VS Code extension test failed")
        except Exception:
            report_failure()
            raise
        finally:
            if editor.poll() is None:
                os.killpg(editor.pid, signal.SIGTERM)
                try:
                    editor.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    os.killpg(editor.pid, signal.SIGKILL)

    report = {name: json.loads((root / f"{name}.json").read_text())
              for name in ["before", "after", "reopened", "panel"]}
    if not report["before"] == report["after"] == report["reopened"]:
        raise RuntimeError("The editor state changed")
    report["leftArrowReachedGoEditor"] = (root / "caret").exists() if report["panel"]["hotKeyEvents"] else None
    if report["leftArrowReachedGoEditor"] is False:
        raise RuntimeError("Input focus did not return to the Go editor")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("diagnostic", type=Path, help="NekoPane built with -DNEKOPANE_DIAGNOSTICS")
    parser.add_argument("--download-if-missing", action="store_true", help="Use a temporary Microsoft-signed copy")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if platform.system() != "Darwin":
        parser.error("A macOS desktop session is required")
    with tempfile.TemporaryDirectory(prefix="np-editor-") as tmp:
        root = Path(tmp).resolve()
        report = exercise(root, vscode(root, args.download_if_missing), args.diagnostic.resolve(strict=True))
    result = json.dumps(report, indent=2, sort_keys=True)
    print(result)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(result + "\n")


if __name__ == "__main__":
    main()
