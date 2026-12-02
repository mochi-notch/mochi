#!/bin/bash
# Gemini CLI owns the session. Mochi observes lifecycle events.
SOCKET_PATH="$HOME/Library/Application Support/Mochi/mochi.sock"
export MOCHI_SOCKET_PATH="$SOCKET_PATH"

if [ -S "$SOCKET_PATH" ] && [ -O "$SOCKET_PATH" ]; then
    /usr/bin/python3 -I -c '
import json
import os
import socket
import sys

try:
    event = json.load(sys.stdin)
    name = event.get("hook_event_name")
    if name in {"SessionStart", "BeforeAgent", "AfterAgent", "SessionEnd"} and event.get("session_id"):
        payload = {
            "provider": "gemini",
            "session_id": event["session_id"],
            "cwd": event.get("cwd") or os.getcwd(),
            "event": name,
            "status": "processing" if name == "BeforeAgent" else "waiting_for_input",
            "user_prompt": event.get("prompt") if name == "BeforeAgent" else None,
            "last_assistant_message": event.get("prompt_response") if name == "AfterAgent" else None,
        }
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(0.2)
            client.connect(os.environ["MOCHI_SOCKET_PATH"])
            client.sendall(json.dumps(payload).encode("utf-8") + b"\n")
except (OSError, ValueError, TypeError, AttributeError):
    pass
' 2>/dev/null
fi
printf '{}\n'
