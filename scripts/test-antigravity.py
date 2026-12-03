#!/usr/bin/env python3
"""Exercise the bundled Antigravity hook without an account or Xcode."""
import json
from pathlib import Path
import shlex
import socket
import subprocess
import tempfile
import unittest


class AntigravityHookTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="mochi-agy-", dir="/tmp")
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.socket = socket.socket(socket.AF_UNIX)
        self.addCleanup(self.socket.close)
        self.path = root / "test.sock"
        self.socket.bind(str(self.path))
        self.socket.listen()
        self.socket.settimeout(1)
        source = Path(__file__).resolve().parents[1] / "Mochi/Mochi/Resources/mochi-antigravity-hook.sh"
        text = source.read_text().replace('SOCKET_PATH="$HOME/Library/Application Support/Mochi/mochi.sock"', "SOCKET_PATH=" + shlex.quote(str(self.path)))
        self.script = root / "hook.sh"
        self.script.write_text(text)

    def run_hook(self, name, **fields):
        event = dict(hookEventName=name, conversationId="test-id", cwd="/tmp", **fields)
        if event.pop("omitEventName", False):
            event.pop("hookEventName")
        result = subprocess.run(["/bin/bash", str(self.script), name], input=json.dumps(event), text=True, capture_output=True, timeout=3)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stderr, "")
        return json.loads(result.stdout)

    def receive(self):
        client, _ = self.socket.accept()
        with client:
            chunks = []
            while True:
                chunk = client.recv(4096)
                if not chunk:
                    break
                chunks.append(chunk)
            return json.loads(b"".join(chunks))

    def test_start_work_and_idle(self):
        for name, expected, status in [("SessionStart", "SessionStart", "waiting_for_input"), ("PreInvocation", "BeforeAgent", "processing"), ("Stop", "Stop", "waiting_for_input")]:
            self.assertEqual(self.run_hook(name, invocationNum=0, lastUserInput="Explain this project", fullyIdle=True), {})
            event = self.receive()
            self.assertEqual(event["session_id"], "agy:test-id")
            self.assertEqual(event["provider"], "gemini")
            self.assertEqual(event["event"], expected)
            self.assertEqual(event["status"], status)
            self.assertEqual(event["user_prompt"], "Explain this project" if name == "PreInvocation" else None)

    def test_later_invocations_do_not_duplicate_the_prompt(self):
        self.run_hook("PreInvocation", invocationNum=2, lastUserInput="Already sent")
        event = self.receive()
        self.assertEqual(event["event"], "PostToolUse")
        self.assertIsNone(event["user_prompt"])
        self.run_hook("Stop", fullyIdle=False)
        self.assertEqual(self.receive()["status"], "processing")

    def test_tools_defer_to_default_policy_without_auto_approval(self):
        self.assertEqual(self.run_hook("PreToolUse", toolCall={"id":"tool-1", "name":"write_file", "args":{"Path":"/tmp/example", "Content":"private contents"}}), {"decision":"allow"})
        event = self.receive()
        self.assertEqual(event["tool"], "write_file")
        self.assertEqual(event["tool_use_id"], "tool-1")
        self.assertEqual(event["tool_input"], {"file_path":"/tmp/example"})
        self.run_hook("PostToolUse")
        self.assertEqual(self.receive()["event"], "PostToolUse")

    def test_older_cli_can_supply_event_name_as_an_argument(self):
        self.assertEqual(self.run_hook("PreInvocation", omitEventName=True, invocationNum=0), {})
        self.assertEqual(self.receive()["event"], "BeforeAgent")

    def test_statusline_forwards_only_quota_and_state_and_keeps_default_output(self):
        payload = {"conversation_id": "status-test", "cwd": "/tmp", "agent_state": "idle",
                   "email": "must-not-forward", "context_window": {"total_input_tokens": 123},
                   "quota": {"gemini-weekly": {"remaining_fraction": 0.75, "reset_time": "2026-12-09T00:00:00Z", "secret": "must-not-forward"}}}
        result = subprocess.run(["/bin/bash", str(self.script), "StatusLine"], input=json.dumps(payload), text=True, capture_output=True, timeout=3)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")
        event = self.receive()
        self.assertEqual(event["session_id"], "agy:status-test")
        self.assertEqual(event["antigravity_status"]["state"], "idle")
        self.assertEqual(event["antigravity_status"]["quota"]["gemini-weekly"]["remaining_fraction"], 0.75)
        self.assertNotIn("must-not-forward", json.dumps(event))
        self.assertNotIn("context_window", event)

    def test_statusline_preserves_an_existing_custom_display_even_without_mochi(self):
        self.path.unlink()
        result = subprocess.run(["/bin/bash", str(self.script), "StatusLine", "python3 -c \"import sys,json; print(json.load(sys.stdin)[\\\"agent_state\\\"])\""], input=json.dumps({"conversation_id": "id", "agent_state": "idle"}), text=True, capture_output=True, timeout=3)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "idle\n")
        self.assertEqual(result.stderr, "")

    def test_missing_app_never_blocks_tools(self):
        self.path.unlink()
        self.assertEqual(self.run_hook("PreToolUse"), {"decision":"allow"})

    def test_malformed_input_returns_empty_output_without_diagnostics(self):
        result = subprocess.run(["/bin/bash", str(self.script)], input="not json", text=True, capture_output=True, timeout=3)
        self.assertEqual(json.loads(result.stdout), {})
        self.assertEqual(result.stderr, "")


if __name__ == "__main__":
    unittest.main()
