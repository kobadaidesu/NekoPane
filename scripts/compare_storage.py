"""Compare non-secret local storage in disposable GitHub macOS jobs."""
import os
import json
import sys
import signal
import subprocess
import tempfile
from pathlib import Path

from probe_codex import Client, check, fixture

def exercise(location, mode):
    home = location / "profile"
    home.mkdir(mode=0o700)
    test = Client(home, False)
    test.work.chmod(0o700)
    with fixture(home):
        executable = os.environ["NEKOPANE_TEST_CODEX"]
        launch = json.loads(subprocess.check_output([
            str(Path(os.environ["RUNNER_TEMP"]) / "launch"), str(home), executable]))
        args = [executable, *launch["arguments"],
                "-c", 'openai_base_url="http://127.0.0.1:1/v1"',
                "-c", 'chatgpt_base_url="http://127.0.0.1:1/"']
        env = launch["environment"]
        check(Path(env["HOME"]).samefile(Path.home()), "Login home mismatch")
        check(Path(env["CODEX_HOME"]).samefile(home), "App profile mismatch")
        check(set(env) == {"HOME","CODEX_HOME","LANG","PATH"}, "Extra environment variable")
        check('cli_auth_credentials_store="keyring"' in args,"Unexpected backend")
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
    with tempfile.TemporaryDirectory() as temp:
        exercise(Path(temp).resolve(), "Swift profile")
