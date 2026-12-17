#!/usr/bin/env python3
"""Verify Codex session-only storage with a dummy value and no browser login."""

import os
import signal
import subprocess
import tempfile
from pathlib import Path

from probe_codex import Client, check, fixture, timeout

MARKER = "not-a-key-only-a-storage-test"
LOOPBACK = "http://127.0.0.1:1/"


def check_files(root):
    for path in root.rglob("*"):
        check(path.name != "auth.json", "Codex created an auth file")
        if not path.is_symlink() and path.is_file():
            try:
                check(MARKER.encode() not in path.read_bytes(), "Codex wrote the test value to disk")
            except FileNotFoundError:
                pass


def exercise(root):
    home, profile, tmp = root / "home", root / "profile", root / "tmp"
    for folder in (home, profile, tmp):
        folder.mkdir(mode=0o700)
    env = {"HOME": str(home), "CODEX_HOME": str(profile), "TMPDIR": str(tmp),
           "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"}
    args = [os.environ["NEKOPANE_TEST_CODEX"], "app-server", "--stdio", "--strict-config",
            "-c", 'cli_auth_credentials_store="ephemeral"', "-c", 'model_provider="openai"',
            "-c", f'openai_base_url="{LOOPBACK}v1"', "-c", f'chatgpt_base_url="{LOOPBACK}"']
    client = Client(profile, False)
    client.work.chmod(0o700)

    def account():
        return client.call("account/read", {"refreshToken": False})["account"]

    with fixture(profile) as requests:
        for logout in (False, True):
            process = client.process = subprocess.Popen(
                args, cwd=client.work, env=env, stdin=subprocess.PIPE,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            try:
                signal.alarm(20)
                client.connect()
                config = client.call("config/read", {"includeLayers": False})["config"]
                check(config["cli_auth_credentials_store"] == "ephemeral", "Expected session-only storage")
                check(config["model_provider"] == "openai" and config["openai_base_url"] == LOOPBACK + "v1"
                      and config["chatgpt_base_url"] == LOOPBACK, "Expected loopback endpoints")
                check(account() is None, "A new process inherited a login")
                client.call("account/login/start", {"type": "apiKey", "apiKey": MARKER})
                current = account()
                check(current and current["type"] == "apiKey", "Login unavailable in the same process")
                check_files(root)
                if logout:
                    client.call("account/logout", {})
                    check(account() is None, "Logout left an active account")
            finally:
                signal.alarm(0)
                client.close()
            check(process.returncode == 0, "Codex did not exit cleanly")
            check_files(root)
        check(not requests, "Login unexpectedly requested a model response")


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, timeout)
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory).resolve())
    print("Verified session-only storage, signed-out restart and logout.")
