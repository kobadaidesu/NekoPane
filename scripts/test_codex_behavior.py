#!/usr/bin/env python3
"""Check storage and failure behavior of the installed CLI in a fresh test home."""

import json
import signal
import tempfile
import unittest
import uuid
from contextlib import ExitStack
from pathlib import Path
from unittest.mock import patch

from probe_codex import Client, Provider, QUESTION, fixture, timeout


class TestServer(unittest.TestCase):
    def setUp(self):
        old = signal.signal(signal.SIGALRM, timeout)
        self.addCleanup(signal.signal, signal.SIGALRM, old)
        signal.alarm(30)
        self.addCleanup(signal.alarm, 0)
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.home = Path(stack.enter_context(tempfile.TemporaryDirectory())).resolve()
        self.requests = stack.enter_context(fixture(self.home))
        self.client = Client(self.home, False)
        self.addCleanup(self.client.close)
        self.client.connect()

    def start(self, ephemeral):
        thread = self.client.call("thread/start", {
            "ephemeral": ephemeral, "cwd": str(self.client.work), "environments": [],
            "sandbox": "read-only", "approvalPolicy": "never",
        })["thread"]
        self.assertIs(thread["ephemeral"], ephemeral)
        return thread["id"]

    def check_storage(self, ephemeral):
        thread = self.start(ephemeral)
        self.client.turn(thread, str(uuid.uuid4()), False)
        expected = [] if ephemeral else [thread]
        listed = self.client.call("thread/list", {"limit": 5})["data"]
        self.assertEqual([item["id"] for item in listed], expected)
        self.client.close()
        self.client.connect()
        listed = self.client.call("thread/list", {"limit": 5})["data"]
        self.assertEqual([item["id"] for item in listed], expected)

    def test_temporary_thread_stays_out_of_history(self):
        self.check_storage(True)

    def test_saved_thread_survives_restart(self):
        self.check_storage(False)

    def wait_for(self, method):
        while True:
            events = self.client.events
            packet = events.popleft() if events else self.client.read()
            if packet["method"] == method:
                return packet["params"]

    def test_another_thread_can_answer_while_one_is_streaming(self):
        first, second = self.start(True), self.start(True)
        self.client.turn(first, "First conversation", False)
        pending = self.client.call("turn/start", {
            "threadId": second, "environments": [],
            "input": [{"type": "text", "text": "Second conversation"}],
        })["turn"]["id"]
        self.assertEqual(self.wait_for("item/agentMessage/delta")["turnId"], pending)
        self.client.turn(first, "Follow up", False)
        self.client.call("turn/interrupt", {"threadId": second, "turnId": pending})
        interrupted = self.wait_for("turn/completed")
        self.assertEqual((interrupted["threadId"], interrupted["turn"]["id"]), (second, pending))
        self.assertEqual(interrupted["turn"]["status"], "interrupted")
        self.assertEqual(len(self.requests), 3)
        for request, first_chat in zip(self.requests, [True, False, True]):
            context = json.dumps(request["input"])
            self.assertEqual("First conversation" in context, first_chat)
            self.assertNotEqual("Second conversation" in context, first_chat)

    def test_provider_failures(self):
        def reject(handler):
            handler.rfile.read(int(handler.headers["Content-Length"]))
            if not status:
                handler.close_connection = True
                return
            handler.send_response(status)
            handler.send_header("Content-Type", "application/json")
            handler.end_headers()
            handler.wfile.write(json.dumps({"error": {"message": "Fixture status"}}).encode())

        for status in [401, 403, 429, 500, 503, 0]:
            with self.subTest(status=status), patch.object(Provider, "do_POST", reject):
                thread = self.start(True)
                turn = self.client.call("turn/start", {
                    "threadId": thread, "environments": [], "input": [{"type": "text", "text": QUESTION}],
                })["turn"]["id"]
                event = self.wait_for("turn/completed")
                self.assertEqual((event["threadId"], event["turn"]["id"]), (thread, turn))
                self.assertEqual(event["turn"]["status"], "failed")
                error = event["turn"]["error"]
                info = error["codexErrorInfo"]
                if status in [401, 403, 503]:
                    self.assertEqual(info["httpConnectionFailed"]["httpStatusCode"], status)
                elif status == 429:
                    self.assertEqual(info["responseTooManyFailedAttempts"]["httpStatusCode"], status)
                elif status == 500:
                    self.assertEqual(info, "internalServerError")
                else:
                    self.assertIn("disconnected", error["message"])


if __name__ == "__main__":
    unittest.main()
