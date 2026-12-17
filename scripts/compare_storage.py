"""Compare non-secret local storage in disposable GitHub macOS jobs."""
import os
import sys
import signal
import subprocess
import tempfile
from pathlib import Path

from probe_codex import Client, check, fixture

def exercise(location, mode):
    home = location / "profile"
    home.mkdir(mode=0o700)
    test = Client(home,False)
    with fixture(home):
        args = [os.environ["NEKOPANE_TEST_CODEX"], "app-server", "--stdio", "--strict-config",
                "-c", 'model_provider="openai"', "-c", 'openai_base_url="http://127.0.0.1:1/v1"',
                "-c", 'chatgpt_base_url="http://127.0.0.1:1/"', "-c", 'cli_auth_credentials_store="keyring"']
        env = {"PATH": "/usr/bin:/bin", "CODEX_HOME": str(home), "LANG":"en_US.UTF-8"}
        if mode == "login": env["HOME"] = os.environ["HOME"]
        if mode == "isolated": env["HOME"] = str(home)
        for stage in ("store","reopen","verify"):
            print(mode,stage,flush=True)
            test.process = subprocess.Popen(args,cwd=test.work,env=env,stdin=subprocess.PIPE,
                                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            try:
                signal.alarm(10)
                test.connect()
                config=test.call("config/read",{"includeLayers":False})["config"]
                check(config["cli_auth_credentials_store"]=="keyring" and config["openai_base_url"].startswith("http://127.0.0.1:"),"test config")
                account=test.call("account/read",{"refreshToken":False})["account"]
                if stage=="reopen":
                    check(account and account["type"]=="apiKey","Test value did not persist")
                    test.call("account/logout",{})
                else:
                    check(account is None,"Expected blank account")
                    if stage=="store":
                        print(mode,"write",flush=True)
                        test.call("account/login/start",{"type":"apiKey","apiKey":"not-a-key-only-a-storage-test"})
                check(not (home/"auth.json").exists(),"Unexpected file")
            finally:
                signal.alarm(0)
                test.close()
        print(mode,"round trip passed")

def stop(*args):
    raise TimeoutError("Keychain operation timed out")

if __name__=="__main__":
    check(sys.platform=="darwin" and os.environ.get("GITHUB_ACTIONS")=="true"
          and os.environ.get("RUNNER_ENVIRONMENT")=="github-hosted", "Use a disposable macOS runner")
    signal.signal(signal.SIGALRM, stop)
    for mode in ["login","isolated","absent"]:
        try:
            with tempfile.TemporaryDirectory() as temp:
                exercise(Path(temp).resolve(), mode)
        except (RuntimeError,TimeoutError,subprocess.TimeoutExpired) as err:
            print(mode, type(err).__name__, str(err) if isinstance(err,RuntimeError) else "timed out")
