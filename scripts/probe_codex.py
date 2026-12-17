#!/usr/bin/env python3
"""Smoke test the installed app-server against a local streaming provider."""

import argparse
import json
import math
import os
import platform
import signal
import statistics
import subprocess
import tempfile
import threading
import time
from collections import deque
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

QUESTION = "Explain defer."
FOLLOW_UP = "Interrupt this response."
DELTAS = ["関数が ", "戻る直前に実行します。"]
CLIENT = {
    "capabilities": {"experimentalApi": True},
    "clientInfo": {"name": "nekopane_probe", "title": "NekoPane probe", "version": "1"},
}


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def milliseconds(start):
    return (time.perf_counter() - start) * 1000


def environment(home):
    return {"PATH": os.environ["PATH"], "HOME": str(home), "CODEX_HOME": str(home)}


def process_sample(pid):
    if platform.system() == "Linux":
        status = Path(f"/proc/{pid}/status").read_text().splitlines()
        rss = next(line for line in status if line.startswith("VmRSS:")).split()[1]
        fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        seconds = (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
    else:
        rss, cpu = subprocess.check_output(["ps", "-p", str(pid), "-o", "rss=,time="], text=True).split()
        seconds = sum(float(v) * 60**i for i, v in enumerate(reversed(cpu.split(":"))))
    return int(rss) / 1024, seconds


def sample_idle(pid, seconds):
    command = subprocess.check_output(["ps", "-p", str(pid), "-o", "comm="], text=True).strip()
    check("codex" in Path(command).name, "Point PATH to the native Codex binary for --idle")
    time.sleep(1)
    _, initial = process_sample(pid)
    start = time.perf_counter()
    time.sleep(seconds)
    rss, final = process_sample(pid)
    return {"idle_RSS_MiB": rss, "idle_CPU_percent": 100 * (final - initial) / (time.perf_counter() - start)}


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != "/v1/responses" or self.headers.get("Authorization"):
            return self.send_error(400)
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.requests.append(request)
        number = len(self.server.requests)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def emit(kind, **fields):
            event = {"type": "response." + kind, **fields}
            self.wfile.write(f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode())

        response = {"id": f"response_{number}"}
        item = {"id": f"msg_{number}", "type": "message", "role": "assistant"}
        emit("created", response=response)
        emit("output_item.added", item={**item, "content": []})
        if self.server.stream is None and number == 2:
            emit("output_text.delta", delta=DELTAS[0])
            self.server.release.wait(20)
            return
        stream = self.server.stream(number) if self.server.stream else DELTAS
        parts = []
        for part in stream:
            emit("output_text.delta", delta=part)
            parts.append(part)
        content = [{"type": "output_text", "text": "".join(parts)}]
        emit("output_item.done", item={**item, "content": content})
        emit("completed", response=response)


@contextmanager
def fixture(home, stream=None):
    """Without a custom stream, the second POST pauses after one delta until teardown."""
    check(not (home / "config.toml").exists() and not (home / "catalog.json").exists(),
          "Use an empty temporary home")
    with ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        server.requests = []
        server.stream = stream
        server.release = threading.Event()
        catalog = home / "catalog.json"
        model = {
            "slug": "nekopane-fixture",
            "display_name": "NekoPane fixture",
            "supported_reasoning_levels": [],
            "shell_type": "disabled",
            "visibility": "list",
            "supported_in_api": True,
            "priority": 1,
            "support_verbosity": False,
            "truncation_policy": {"mode": "tokens", "limit": 10000},
            "base_instructions": "Answer directly. Do not use tools.",
            "experimental_supported_tools": [],
            "tool_mode": "direct",
            "input_modalities": ["text"],
            "node_repl_disabled": True,
            "use_responses_lite": False,
        }
        catalog.write_text(json.dumps({"models": [model]}))
        (home / "config.toml").write_text(f"""
model = "nekopane-fixture"
model_catalog_json = {json.dumps(str(catalog))}
model_provider = "fixture"
cli_auth_credentials_store = "file"
sandbox_mode = "read-only"
approval_policy = "never"
web_search = "disabled"
check_for_update_on_startup = false
project_doc_max_bytes = 0
include_environment_context = false
include_collaboration_mode_instructions = false
include_permissions_instructions = false
include_apps_instructions = false
agents.enabled = false
history.persistence = "none"
allow_login_shell = false
analytics.enabled = false
feedback.enabled = false
skills.bundled.enabled = false
skills.include_instructions = false
tools.update_plan.enabled = false
tools.experimental_request_user_input.enabled = false

[features]
apps = false
browser_use = false
computer_use = false
enable_request_compression = false
goals = false
hooks = false
image_generation = false
memories = false
plugins = false
remote_control = false
remote_plugin = false
shell_snapshot = false
shell_tool = false
skip_host_skill_discovery = true
tool_suggest = false
unified_exec = false
view_image = false

[model_providers.fixture]
name = "Loopback"
base_url = "http://127.0.0.1:{server.server_port}/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
""")
        thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        try:
            yield server.requests
        finally:
            server.release.set()
            server.shutdown()
            thread.join()


class Client:
    def __init__(self, home, unix):
        self.home = home
        self.work = home / "empty"
        self.work.mkdir()
        self.unix = unix
        self.process = None
        self.socket = None
        self.request_id = 0
        self.events = deque()

    def connect(self):
        path = self.home / "rpc.sock"
        if not self.process:
            flags = ["--listen", f"unix://{path}"] if self.unix else ["--stdio"]
            self.process = subprocess.Popen(
                ["codex", "app-server", "--strict-config", *flags],
                cwd=self.work,
                env=environment(self.home),
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            )
        if self.unix:
            from websockets.sync.client import unix_connect

            while not path.exists():
                check(self.process.poll() is None, "App-server exited before listening")
                time.sleep(0.001)
            self.socket = unix_connect(str(path), "ws://localhost/rpc", compression=None,
                                       ping_interval=None, close_timeout=1)
        self.events.clear()
        check("userAgent" in self.call("initialize", CLIENT), "Bad initialize response")
        self.send({"method": "initialized"})

    def close(self, reconnect=False):
        if self.socket:
            self.socket.close()
            self.socket = None
            if reconnect:
                return
        if self.process:
            process = self.process
            self.process = None
            process.stdin.close()
            if self.unix and process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise
            finally:
                process.stdout.close()

    def send(self, message):
        payload = json.dumps(message)
        if self.socket:
            self.socket.send(payload)
        else:
            self.process.stdin.write((payload + "\n").encode())
            self.process.stdin.flush()

    def read(self):
        raw = self.socket.recv() if self.socket else self.process.stdout.readline()
        check(raw, "App-server closed unexpectedly")
        packet = json.loads(raw)
        check("error" not in packet, f"RPC {self.request_id} failed with {packet.get('error', {}).get('code')}")
        check("id" not in packet or "method" not in packet, "Unexpected server request")
        return packet

    def call(self, method, params):
        self.request_id += 1
        self.send({"id": self.request_id, "method": method, "params": params})
        while True:
            packet = self.read()
            if "id" in packet:
                check(packet["id"] == self.request_id, f"Incorrect ID for {method}")
                return packet["result"]
            self.events.append(packet)

    def turn(self, thread_id, prompt, interrupt):
        start = time.perf_counter()
        result = self.call("turn/start", {
            "environments": [], "threadId": thread_id, "input": [{"type": "text", "text": prompt}],
        })
        turn_id = result["turn"]["id"]
        deltas = []
        started = False
        while True:
            packet = self.events.popleft() if self.events else self.read()
            method = packet["method"]
            event = packet.get("params", {})
            if method not in {"turn/started", "turn/completed", "item/agentMessage/delta"}:
                continue
            check(event["threadId"] == thread_id, "Wrong thread")
            if method == "item/agentMessage/delta":
                check(started and event["turnId"] == turn_id and event["itemId"], "Wrong delta")
                if not deltas:
                    ttft = milliseconds(start)
                    if interrupt:
                        self.call("turn/interrupt", {"threadId": thread_id, "turnId": turn_id})
                deltas.append(event["delta"])
                continue
            check(event["turn"]["id"] == turn_id, "Wrong turn")
            if method == "turn/started":
                started = True
                continue
            check(deltas == (DELTAS[:1] if interrupt else DELTAS), "Missing, reordered or repeated text")
            expected = "interrupted" if interrupt else "completed"
            check(event["turn"]["status"] == expected, f"Expected {expected} turn")
            return ttft


def verify_requests(requests, home):
    check(len(requests) == 2, "Expected two loopback requests")
    for request in requests:
        check(request["model"] == "nekopane-fixture", "Unexpected model")
        check(request["stream"] and not request["store"], "Expected a streamed request without storage")
        check(str(home) not in json.dumps(request["input"], ensure_ascii=False), "Exposed local metadata")
        check(not request.get("tools"), "Exposed top-level tools")
        check(not any(item.get("tools") for item in request["input"]), "Exposed tools in context")
    history = [(m["role"], m["content"][0]["text"]) for m in requests[1]["input"]
               if m.get("role") in ("user", "assistant")]
    check(history == [("user", QUESTION), ("assistant", "".join(DELTAS)), ("user", FOLLOW_UP)],
          "Lost or duplicated context")


def trial(unix, idle):
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory).resolve()
        with fixture(home) as requests:
            client = Client(home, unix)
            signal.alarm(30 + idle)
            try:
                start = time.perf_counter()
                client.connect()
                cold = milliseconds(start)
                models = client.call("model/list", {"limit": 1})["data"]
                check(models[0]["model"] == "nekopane-fixture", "Missing local model")
                empty_list = []
                accounts = []
                for _ in range(11):
                    start = time.perf_counter()
                    loaded = client.call("thread/loaded/list", {"limit": 1})
                    empty_list.append(milliseconds(start))
                    check(loaded["data"] == [], "Unexpected loaded thread")
                    start = time.perf_counter()
                    account = client.call("account/read", {"refreshToken": False})
                    accounts.append(milliseconds(start))
                    check(account["account"] is None and not account["requiresOpenaiAuth"],
                          "Expected isolated fixture")

                policy = {"cwd": str(client.work), "approvalPolicy": "never", "sandbox": "read-only",
                          "baseInstructions": "Answer directly. Do not use tools.", "model": models[0]["model"]}
                thread = client.call("thread/start", {**policy, "environments": []})["thread"]
                thread_id = thread["id"]
                ttft = client.turn(thread_id, QUESTION, False)
                listed = client.call("thread/list", {"limit": 5})["data"]
                check(thread_id in [t["id"] for t in listed], "Thread absent from history")
                resources = sample_idle(client.process.pid, idle) if idle else {}

                start = time.perf_counter()
                client.close(reconnect=True)
                client.connect()
                resumed = client.call("thread/resume", {**policy, "threadId": thread_id, "excludeTurns": True})
                recover = milliseconds(start)
                check(resumed["thread"]["id"] == thread_id, "Wrong resume")
                client.turn(thread_id, FOLLOW_UP, True)
                verify_requests(requests, home)
                return dict(initialize_ms=cold, loaded_list_ms=statistics.median(empty_list),
                            account_read_ms=statistics.median(accounts),
                            first_delta_ms=ttft, reconnect_ms=recover, **resources)
            finally:
                signal.alarm(0)
                client.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=1)
    parser.add_argument("--compare", action="store_true", help="Also run UDS. Requires websockets 16.")
    parser.add_argument("--idle", type=int, default=0, help="Seconds to measure idle Codex after the first turn.")
    args = parser.parse_args()
    check(args.runs > 0, "Runs must be positive")
    check(args.idle >= 0, "Idle duration must be nonnegative")
    if args.compare:
        import websockets.sync.client
        print("websockets", websockets.__version__)
    signal.signal(signal.SIGALRM, timeout)
    print(platform.system(), platform.machine(), platform.python_version())
    with tempfile.TemporaryDirectory() as directory:
        print(subprocess.check_output(["codex", "--version"], env=environment(directory), cwd=directory,
                                      text=True, stderr=subprocess.DEVNULL).strip())
    results = {"stdio": []}
    if args.compare:
        results["unix"] = []
    for i in range(args.runs):
        for mode in results if i % 2 == 0 else reversed(results):
            results[mode].append(trial(mode == "unix", args.idle))
    for mode, samples in results.items():
        print(f"{mode} PASS {len(samples)} trials, {len(samples) * 2} verified turns")
        for metric in samples[0]:
            values = sorted(s[metric] for s in samples)
            p95 = values[math.ceil(0.95 * len(values)) - 1]
            print(f"{metric} p50={statistics.median(values):.3f} p95={p95:.3f} "
                  f"min={values[0]:.3f} max={values[-1]:.3f}")


def timeout(*args):
    raise TimeoutError("App-server trial timed out")


if __name__ == "__main__":
    main()
