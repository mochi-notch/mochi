#!/bin/bash
# Observe Antigravity lifecycle activity. Tool permissions stay with Antigravity.
SOCKET_PATH="$HOME/Library/Application Support/Mochi/mochi.sock"
export MOCHI_SOCKET_PATH="$SOCKET_PATH"

/usr/bin/python3 -I -c '
import json
import os
import socket
import subprocess
import time
import sys

reply = {}
try:
    raw = sys.stdin.read()
    event = json.loads(raw)
    name = event.get("hookEventName") or (sys.argv[1] if len(sys.argv) > 1 else None)
    if name == "StatusLine":
        conversation = event.get("conversation_id") or event.get("session_id")
        if isinstance(conversation, str) and conversation:
            quotas = event.get("quota")
            filtered = None
            if isinstance(quotas, dict):
                filtered = {key: {field: value.get(field) for field in ("remaining_fraction", "reset_time", "disabled") if field in value}
                            for key, value in quotas.items() if isinstance(value, dict)}
            payload = {"provider": "gemini", "session_id": "agy:" + conversation,
                       "cwd": event.get("cwd") or "", "event": "StatusLine", "status": "processing",
                       "antigravity_status": {"state": event.get("agent_state", ""), "quota": filtered, "observedAt": time.time()}}
            try:
                with socket.socket(socket.AF_UNIX) as client:
                    client.settimeout(0.2)
                    client.connect(os.environ["MOCHI_SOCKET_PATH"])
                    client.sendall(json.dumps(payload).encode("utf-8") + b"\n")
            except OSError:
                pass
        # Preserve an existing custom status line and its output. Without one, stay silent
        # so Antigravity can keep drawing its built-in status line.
        if len(sys.argv) > 2 and sys.argv[2]:
            try:
                subprocess.run(["/bin/sh", "-c", sys.argv[2]], input=raw, text=True, timeout=3, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.TimeoutExpired):
                pass
        sys.exit(0)
    if name == "PreToolUse":
        # "allow" delegates to remaining hooks and the default permission policy.
        # It is deliberately NOT Antigravity\x27s "auto_approve" decision.
        reply = {"decision": "allow"}
    mapped = {"SessionStart": "SessionStart", "PreInvocation": "BeforeAgent",
              "PreToolUse": "PreToolUse", "PostToolUse": "PostToolUse", "Stop": "Stop"}.get(name)
    if name == "PreInvocation" and event.get("invocationNum", 0) != 0:
        mapped = "PostToolUse"  # Still working; do not duplicate the user prompt.
    if name == "Stop" and event.get("fullyIdle") is False:
        mapped = "PostToolUse"  # Background work is still active.
    conversation = event.get("conversationId")
    if mapped and isinstance(conversation, str) and conversation:
        tool = event.get("toolCall") or {}
        if not isinstance(tool, dict):
            tool = {}
        args = tool.get("args") or {}
        if not isinstance(args, dict):
            args = {}
        # Only forward display metadata, never full file writes or arbitrary arguments.
        tool_input = {}
        for source, target in [("CommandLine", "command"), ("Path", "file_path"), ("toolSummary", "description")]:
            if isinstance(args.get(source), str):
                tool_input[target] = args[source][:2000]
        workspaces = event.get("workspacePaths") or []
        cwd = event.get("cwd") or (workspaces[0] if isinstance(workspaces, list) and workspaces else "")
        payload = {
            "provider": "gemini", "session_id": "agy:" + conversation,
            "cwd": cwd, "event": mapped,
            "status": "waiting_for_input" if mapped in {"SessionStart", "Stop"} else "processing",
            "user_prompt": event.get("lastUserInput") if mapped == "BeforeAgent" else None,
            "tool": tool.get("name"), "tool_use_id": tool.get("id"),
            "tool_input": tool_input or None,
        }
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(0.2)
            client.connect(os.environ["MOCHI_SOCKET_PATH"])
            client.sendall(json.dumps(payload).encode("utf-8") + b"\n")
except (OSError, ValueError, TypeError, AttributeError, IndexError):
    pass
if len(sys.argv) < 2 or sys.argv[1] != "StatusLine":
    print(json.dumps(reply))
' "$1" "$2" 2>/dev/null
