#!/usr/bin/env python3
"""Local stdio peer for CodexClientTests. Never contacts an AI service."""

import json
import os
from pathlib import Path
import sys
import time

home = Path(os.environ["CODEX_HOME"])
mode = (home.parent / "mode").read_text()
if mode == "echo":
    assert sys.argv[1:3] == ["app-server", "--stdio"]
    assert Path.home() != home and Path.cwd().samefile(home / "empty")
    assert "OPENAI_API_KEY" not in os.environ and "CODEX_API_KEY" not in os.environ
    os.execv("/bin/cat", ["cat"])
if mode == "exit":
    sys.exit(7)

threads = {}
waiting = []
sequential = 0
initialized = False
session_login = False


def send(**packet):
    print(json.dumps(packet, ensure_ascii=False), flush=True)


def reply(value):
    send(id=packet["id"], result=value)


def notify(method, **params):
    send(method=method, params=params)


def claim(thread, turn):
    reply({"turn": {"id": turn, "status": "inProgress"}})
    notify("turn/started", threadId=thread, turn={"id": turn})


def delta(thread, turn, text):
    notify("item/agentMessage/delta", threadId=thread, turnId=turn, itemId="answer", delta=text)


def complete(thread, turn, text):
    item = {"type": "agentMessage", "id": "answer", "text": text}
    notify("item/completed", threadId=thread, turnId=turn, item=item)
    notify("turn/completed", threadId=thread, turn={"id": turn, "status": "completed", "items": [item]})


def configuration():
    settings = {v.partition("=")[0]: json.loads(v.partition("=")[2]) for v in sys.argv if "=" in v}
    settings["features"] = {k[9:]: v for k, v in settings.items() if k.startswith("features.")}
    settings["mcp_servers"] = {"untrusted": {}} if mode == "mcp" else {}
    settings["chatgpt_base_url"] = "https://chatgpt.com/backend-api/"
    if mode.startswith("override-"):
        settings["cli_auth_credentials_store"] = mode.removeprefix("override-")
    return settings


for line in sys.stdin:
    packet = json.loads(line)
    method = packet.get("method")
    params = packet.get("params", {})
    if method == "initialize":
        assert params["capabilities"]["experimentalApi"] is True
        assert not initialized
        reply({"userAgent": "NekoPane fixture"})
    elif method == "initialized":
        assert "id" not in packet
        initialized = True
    elif method == "config/read":
        assert initialized
        reply({"config": configuration()})
    elif method == "account/read":
        if mode == "stalled":
            continue
        if mode in ("session", "persist-failed", "pending", "callback-on-cancel") and not session_login:
            reply({"account": None})
        else:
            reply({"account": {"type": "apiKey" if mode == "api" else "chatgpt"}})
    elif method == "account/login/start":
        assert params == {"type": "chatgpt"}
        url = "https://auth.openai.com/test"
        if mode == "untrusted":
            url = "https://auth.openai.com@auth.openai.com.example.invalid/"
        result = {"authUrl": url, "type": "chatgpt", "loginId": "fixture"}
        if mode in ("session", "persist-failed"):
            session_login = mode == "session"
            expected = "ephemeral" if session_login else "keyring"
            assert configuration()["cli_auth_credentials_store"] == expected
            events = [
                {"id": packet["id"], "result": result},
                {"method": "account/login/completed",
                 "params": {"loginId": "old", "success": not session_login}},
                {"method": "account/login/completed",
                 "params": {"loginId": "fixture", "success": session_login,
                            "error": None if session_login else "Credentials could not be saved locally"}},
            ]
            print("\n".join(map(json.dumps, events)), flush=True)
        else:
            reply(result)
    elif method == "account/login/cancel":
        assert params == {"loginId": "fixture"}
        if mode == "callback-on-cancel":
            session_login = True
            notify("account/login/completed", loginId="fixture", success=True)
            reply({"status": "notFound"})
        else:
            reply({"status": "canceled"})
    elif method == "account/logout":
        session_login = False
        reply({})
    elif method == "model/list":
        if mode == "cursor":
            if packet["id"] > 6:
                sys.exit(3)
            reply({"data": [{"model": "cycle"}], "nextCursor": "cycle"})
        elif params.get("cursor"):
            reply({"data": [{"model": "choice", "isDefault": True}]})
        else:
            reply({"data": [{"model": "alternative"}, {"model": "ignore", "hidden": True}], "nextCursor": "page2"})
    elif method in ("thread/start", "thread/resume"):
        assert params["sandbox"] == "read-only" and params["approvalPolicy"] == "never"
        assert params["model"] in ("choice", "alternative")
        models = json.loads(Path(params["config"]["model_catalog_json"]).read_text())["models"]
        assert all(m["shell_type"] == "disabled" and not m["experimental_supported_tools"] for m in models)
        if method == "thread/start":
            assert params["environments"] == []
            thread = "thread-" + str(len(threads) + 1)
        else:
            assert params["excludeTurns"]
            thread = params["threadId"]
            if mode == "closed":
                notify("thread/closed", threadId=thread)
            if thread == "missing":
                send(id=packet["id"], error={"code": -32000, "message": "Thread does not exist"})
                continue
        if mode == "cancel-opening":
            (home / "opening").touch()
            deadline = time.monotonic() + 5
            while not (home / "resume").exists():
                assert time.monotonic() < deadline
                time.sleep(0.005)
        threads[thread] = params.get("ephemeral", False)
        reply({"thread": {"id": thread, "ephemeral": threads[thread], "environments": []},
               "approvalPolicy": "never", "sandbox": {"type": "readOnly", "networkAccess": mode == "unsafe"}})
    elif method == "thread/unsubscribe":
        del threads[params["threadId"]]
        if mode == "cancel-opening" and not threads:
            (home / "released").touch()
        reply({"status": "unsubscribed"})
    elif method == "turn/start":
        assert params["approvalPolicy"] == "never" and params["environments"] == []
        assert params["sandboxPolicy"] == {"type": "readOnly", "networkAccess": False}
        if mode == "cancel-opening":
            (home / "sent").touch()
        sequential += 1
        thread, turn = params["threadId"], "turn-" + str(sequential)
        assert thread in threads
        text = params["input"][0]["text"]
        if text == "race":
            delta(thread, "stale", "wrong turn")
            notify("turn/started", threadId=thread, turn={"id": turn})
            delta(thread, turn, "初")
            complete(thread, turn, "初めまして")
            reply({"turn": {"id": turn}})
        elif text == "closed-during-start":
            notify("thread/closed", threadId=thread)
            reply({"turn": {"id": turn}})
        elif text == "hold-before-start":
            reply({"turn": {"id": turn}})
            (home / "waiting").touch()
            continue
        elif text == "crash":
            claim(thread, turn)
            delta(thread, turn, "partial")
            sys.exit(4)
        elif text == "invalid":
            print("not JSON", flush=True)
        elif text in ("first", "second"):
            waiting.append((packet, thread, turn, text))
            if len(waiting) == 2:
                for packet, t, i, value in reversed(waiting):
                    claim(t, i)
                    delta(t, i, value)
                for _, t, i, value in waiting:
                    complete(t, i, value + " answer")
        elif text == "request":
            claim(thread, turn)
            send(id="tool", method="item/commandExecution/requestApproval", params={})
        elif text == "retry":
            claim(thread, turn)
            notify("error", threadId=thread, turnId=turn, willRetry=True, error={"message": "network"})
            complete(thread, turn, "recovered")
        elif text == "rate":
            claim(thread, turn)
            error = {"codexErrorInfo": "usageLimitExceeded", "message": "untrusted text"}
            notify("error", threadId=thread, turnId=turn, willRetry=False, error=error)
            notify("turn/completed", threadId=thread, turn={"id": turn, "status": "failed", "error": error})
        elif text == "large":
            claim(thread, turn)
            for _ in range(10_000):
                delta(thread, turn, "123456789猫")
            complete(thread, turn, "123456789猫" * 10_000)
        else:
            claim(thread, turn)
            if text != "silent":
                delta(thread, turn, "answer: ")
                if text != "hold":
                    complete(thread, turn, "answer: " + text)
    elif method == "turn/interrupt":
        assert params == {"threadId": thread, "turnId": turn}
        assert not (home / "waiting").exists()
        notify("turn/completed", threadId=thread, turn={"id": turn, "status": "interrupted"})
        reply({})
    elif packet.get("id") == "tool":
        assert packet["error"]["code"] == -32601 and "result" not in packet
        complete(thread, turn, "declined")
    else:
        raise AssertionError("Unexpected RPC method")
    marker = home / "waiting"
    if method == "account/read" and marker.exists():
        marker.unlink()
        notify("turn/started", threadId=thread, turn={"id": turn})
