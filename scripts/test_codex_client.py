#!/usr/bin/env python3
"""Run the Swift client against the installed CLI and a loopback-only model.

The relay substitutes the fixture provider and mocks the account. The CLI
owns all thread, turn, notification, cancellation, and persistence behavior.
"""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlparse

sys.dont_write_bytecode = True

from probe_codex import DELTAS, FOLLOW_UP, QUESTION, check, fixture

ROOT = Path(__file__).resolve().parents[1]


def relay(executable, home):
    args = [executable, *sys.argv[1:], "-c", 'model_provider="fixture"', "-c", 'cli_auth_credentials_store="file"']
    env = {"HOME": str(Path(home).parent / "login-home"), "CODEX_HOME": home, "LANG": "en_US.UTF-8",
           "PATH": str(Path(executable).parent) + ":" + os.environ["PATH"]}
    status = Path(home).parent / "codex-status"
    status.write_text("started")
    verified = False
    with subprocess.Popen(args, env=env, stdin=sys.stdin, stdout=subprocess.PIPE) as server:
        for raw in server.stdout:
            packet = json.loads(raw)
            result = packet.get("result", {})
            if "config" in result:
                config = result["config"]
                check(config["model_provider"] == "fixture", "The CLI did not select the test provider")
                endpoint = urlparse(config["model_providers"]["fixture"]["base_url"])
                check(endpoint.scheme == "http" and endpoint.hostname == "127.0.0.1", "Expected loopback")
                check(config["cli_auth_credentials_store"] == "file", "Expected a disposable credential store")
                verified = True
                config["model_provider"] = "openai"
                config["cli_auth_credentials_store"] = "keyring"
            elif "account" in result:
                check(verified and result["account"] is None and not result["requiresOpenaiAuth"],
                      "Expected an isolated local account")
                result["account"] = {"type": "chatgpt"}
            print(json.dumps(packet), flush=True)
        check(server.wait() == 0, "App server did not exit cleanly")
    if verified:
        status.write_text("exited")


@contextmanager
def client_fixture(root, executable, stream=None):
    home = root / "App Support"
    home.mkdir(mode=0o700)
    other = root / "login-home" / ".codex"
    other.mkdir(parents=True, mode=0o700)
    (other / "config.toml").write_text("invalid syntax if the wrong profile loads")
    (other / "AGENTS.md").write_text("UNRELATED_PROFILE_INSTRUCTION")
    script = root / "codex-fixture"
    script.write_text(f"""#!/usr/bin/env python3
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, {str(ROOT / 'scripts')!r})
from test_codex_client import relay
relay({str(Path(executable).absolute())!r}, {str(home)!r})
""")
    script.chmod(0o700)
    with fixture(home, stream) as requests:
        # Use the CLI's bundled models so only the Swift profile disallows tools.
        profile = home / "config.toml"
        lines = profile.read_text().splitlines()
        profile.write_text("\n".join(line for line in lines if not line.startswith(("model =", "model_catalog_json ="))))
        yield requests


def request_checks(requests, root, app_ids):
    payload = json.dumps(requests, ensure_ascii=False)
    return {
        "streamedWithoutStorage": all(r["stream"] and not r["store"] for r in requests),
        "noTools": not any(r.get("tools") or any(m.get("tools") for m in r["input"]) for r in requests),
        "noLocalPath": str(root) not in payload,
        "noLoginProfile": "UNRELATED_PROFILE_INSTRUCTION" not in payload,
        "noAppIdentifiers": not any(name.lower() in payload.lower() for name in app_ids),
    }


def messages(request):
    return [(m["role"], item["text"]) for m in request["input"]
            if m.get("role") in ("user", "assistant") for item in m["content"]]


def verify(requests, home, marker):
    check(len(requests) == 3, "Expected saved, resumed, and temporary turns")
    for name, passed in request_checks(requests, home.parent, ("org.example.Editor", "org.example.Browser")).items():
        check(passed, f"Codex check failed: {name}")

    for file in home.parent.glob("history.sqlite*"):
        check(marker.encode() not in file.read_bytes(), "Temporary content reached SQLite")

    check(messages(requests[0]) == [("user", QUESTION)], "Unexpected context in the first turn")
    check(messages(requests[1]) == [("user", QUESTION), ("assistant", "".join(DELTAS)), ("user", FOLLOW_UP)],
          "Lost or duplicated context after restart")
    check(messages(requests[2]) == [("user", marker)], "Temporary chat leaked saved context")
    for path in home.rglob("*"):
        if path.is_file() and not path.is_symlink():
            check(marker.encode() not in path.read_bytes(), f"Temporary text persisted in {path.name}")


def main():
    from check_suite import CORE_LOOPBACK, PANEL_LOOPBACK, check_reports

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--codex", default="codex", help="Path to the Codex CLI")
    parser.add_argument("--configuration", choices=["debug", "release"], default="debug")
    parser.add_argument("--panel", action="store_true", help="Drive the real AppKit editor on macOS")
    args = parser.parse_args()
    executable = shutil.which(args.codex)
    check(executable, "Codex CLI not found")
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        marker = "NekoPane temporary fixture 51c5a"
        (root / "questions.json").write_text(json.dumps([QUESTION, FOLLOW_UP, marker, "".join(DELTAS), DELTAS[0]]))
        with client_fixture(root, executable) as requests:
            name = PANEL_LOOPBACK if args.panel else CORE_LOOPBACK
            test = name.split(".")[-1].removesuffix("()")
            key = "NEKOPANE_PANEL_LOOPBACK" if args.panel else "NEKOPANE_TEST_LOOPBACK"
            subprocess.run(["swift", "test", "-c", args.configuration, "--filter", test,
                            "--xunit-output", root / "suite.xml"],
                           check=True, cwd=ROOT, env={**os.environ, key: str(root)})
            check_reports(root, [name])
            verify(requests, root / "App Support", marker)
    print("Verified the streamed answer, process restart, follow-up, interrupt, and temporary chat.")


if __name__ == "__main__":
    main()
