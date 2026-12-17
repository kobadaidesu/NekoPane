#!/usr/bin/env python3
"""Check focus and selection through an isolated VS Code extension test on macOS."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import signal
import subprocess
import tempfile
import time
import uuid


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


def build_context_app(root):
    (root / "context-home").mkdir(mode=0o700)
    app = root / "Context.app"
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    identifier = f"org.nekopane.tests.Context.{uuid.uuid4().hex}"
    metadata = {
        "CFBundleIdentifier": identifier, "CFBundleExecutable": "Context", "CFBundleName": "Context",
        "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "NSPrincipalClass": "NSApplication",
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(metadata))
    subprocess.run([
        "/usr/bin/xcrun", "swiftc", "-swift-version", "6", "-target", f"{platform.machine()}-apple-macosx14.0",
        EXTENSION / "ContextWindow.swift", "-o", contents / "MacOS/Context",
    ], check=True, timeout=90)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", app], check=True)
    return identifier


def run_probe(root, diagnostic, env, codex):
    command = [diagnostic, "--editor-probe", root / "panel.json"]
    if codex is None:
        subprocess.run(command, cwd=root, env=env, check=True, timeout=45)
        return

    from test_codex_client import check, client_fixture, messages, request_checks

    def wait_for(path):
        deadline = time.monotonic() + 8
        while not path.is_file():
            check(time.monotonic() < deadline, "The panel did not acknowledge the Go stream")
            time.sleep(0.01)

    conversation = root / "go.json"
    seen = []

    def stream(number):
        wait_for(conversation)
        go = json.loads(conversation.read_text())
        if number == 2:
            yield go["reply"]
            return
        check(number == 1, "Unexpected extra Go turn")
        for index, part in enumerate(go["parts"]):
            marker = root / f"seen-{index}"
            check(not marker.exists(), "Chunk acknowledged before delivery")
            yield part
            wait_for(marker)
            seen.append(part)

    with client_fixture(root, codex, stream) as requests:
        subprocess.run(command, cwd=root, env={**env, "NEKOPANE_EDITOR_CODEX": "1"}, check=True, timeout=85)
        check(len(requests) == 2, "Expected two Go turns through the local provider")
        app_ids = ("com.microsoft.VSCode", "Visual Studio Code", "org.nekopane.tests.Context")
        evidence = request_checks(requests, root, app_ids)
        go = json.loads(conversation.read_text())
        first = [("user", go["prompt"])]
        follow_up = [*first, ("assistant", "".join(go["parts"])), ("user", go["followUp"])]
        evidence.update({
            "firstChunkDisplayedBeforeCompletion": len(seen) > 1 and seen == go["parts"],
            "exactQuestion": messages(requests[0]) == first,
            "followUpWithExactGoAnswer": messages(requests[1]) == follow_up,
            "serverExited": (root / "codex-status").read_text() == "exited",
        })
        for name, passed in evidence.items():
            check(passed, f"Codex check failed: {name}")
        return evidence


def check_reopens(panel):
    timings = panel.get("reopens", {})
    if panel.get("hotKeyEvents") != 50 or not isinstance(timings, dict) or set(timings) != {"empty", "twoTurns"}:
        raise RuntimeError("Expected 2 original shortcuts and 48 timed reopens")
    for samples in timings.values():
        if not isinstance(samples, list) or len(samples) != 24:
            raise RuntimeError("Incomplete shortcut comparison")
        for sample in samples:
            if not isinstance(sample, dict) or set(sample) != {"handlerMs", "keyMs", "submissionMs"} or not all(
                type(value) in (int, float) and math.isfinite(value) for value in sample.values()
            ) or not 0 < sample["handlerMs"] <= sample["keyMs"] <= sample["submissionMs"]:
                raise RuntimeError("Invalid shortcut timing")


def exercise(root, code, diagnostic, codex=None, switch_app=False, time_shortcuts=False, settle=0):
    context_id = build_context_app(root) if switch_app else None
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
            if time_shortcuts:
                env["NEKOPANE_TIME_SHORTCUTS"] = "1"
            if context_id:
                env["NEKOPANE_CONTEXT_ID"] = context_id
            start = time.monotonic()
            if settle:
                time.sleep(settle)
            ready_delay_ms = (time.monotonic() - start) * 1000
            if editor.poll() is not None:
                raise RuntimeError("VS Code exited before starting NekoPane")
            evidence = run_probe(root, diagnostic, env, codex)
            if editor.wait(timeout=35) != 0:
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
    if evidence is not None:
        report["codex"] = evidence
        idle = json.loads((root / "idle.json").read_text())
        flags = {"liveAt29Seconds", "conversationPreserved", "hidden"}
        if not isinstance(idle, dict) or idle.keys() != flags | {"exitObservedSeconds"}:
            raise RuntimeError("Unexpected idle report")
        elapsed = idle["exitObservedSeconds"]
        if (not isinstance(elapsed, (int, float)) or not 30 <= elapsed < 40
                or not all(idle[key] is True for key in flags)):
            raise RuntimeError("Missing clean idle shutdown before NekoPane quit")
        report["idle"] = idle
    if switch_app:
        checks = report["panel"].get("appSwitch", {})
        required = {"differentChatID", "differentAppContext", "noOtherTurns", "originalRestored",
                    "draftIsolated", "attachmentIsolated", "undoCleared"}
        if checks.keys() != required or not all(value is True for value in checks.values()):
            raise RuntimeError("Missing per-app isolation evidence")
    if not report["before"] == report["after"] == report["reopened"]:
        raise RuntimeError("The editor state changed")
    panel = report["panel"]
    if codex is None and time_shortcuts:
        report["delayMs"] = ready_delay_ms
    if time_shortcuts and panel["invocation"] == "CGEvent":
        check_reopens(panel)
    elif panel["hotKeyEvents"] != (2 if panel["invocation"] == "CGEvent" else 0) or "reopens" in panel:
        raise RuntimeError("Unexpected shortcut count or timing method")
    report["leftArrowReachedGoEditor"] = (root / "caret").exists() if report["panel"]["hotKeyEvents"] else None
    if report["leftArrowReachedGoEditor"] is False:
        raise RuntimeError("Input focus did not return to the Go editor")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("diagnostic", type=Path, help="NekoPane built with -DNEKOPANE_DIAGNOSTICS")
    parser.add_argument("--download-if-missing", action="store_true", help="Use a temporary Microsoft-signed copy")
    parser.add_argument("--codex", type=Path, help="Use a native Codex CLI with a disposable loopback provider")
    parser.add_argument("--switch-app", action="store_true", help="Visit a second, disposable Cocoa app before reopening")
    parser.add_argument("--time-shortcuts", action="store_true", help="Time 48 more Option-Space events if permitted")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if platform.system() != "Darwin":
        parser.error("A macOS desktop session is required")
    if args.codex is not None and not (args.codex.is_file() and os.access(args.codex, os.X_OK)):
        parser.error("Expected an executable Codex CLI")
    with tempfile.TemporaryDirectory(prefix="np-editor-") as tmp:
        root = Path(tmp).resolve()
        code = vscode(root, args.download_if_missing)
        report = exercise(root, code, args.diagnostic.resolve(strict=True), args.codex, args.switch_app, args.time_shortcuts)
    result = json.dumps(report, indent=2, sort_keys=True)
    print(result)
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(result + "\n")


if __name__ == "__main__":
    main()
