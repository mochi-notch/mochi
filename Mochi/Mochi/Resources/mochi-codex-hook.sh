#!/bin/bash
# Mochi Codex Hook - forwards Codex hook events to Mochi via Unix socket

SOCKET_PATH="$HOME/Library/Application Support/Mochi/mochi.sock"

[ -S "$SOCKET_PATH" ] && [ -O "$SOCKET_PATH" ] || exit 0
export MOCHI_SOCKET_PATH="$SOCKET_PATH"

/usr/bin/python3 -I -c "
import json
import os
import socket
import sys

try:
    input_data = json.load(sys.stdin)
except Exception:
    sys.exit(0)

hook_event = input_data.get('hook_event_name', '')
status_map = {
    'SessionStart': 'waiting_for_input',
    'UserPromptSubmit': 'processing',
    'PreToolUse': 'running_tool',
    'PermissionRequest': 'waiting_for_input',
    'PostToolUse': 'processing',
    'Interrupt': 'waiting_for_input',
    'Stop': 'waiting_for_input',
}

output = {
    'provider': 'codex',
    'session_id': input_data.get('session_id', ''),
    'transcript_path': input_data.get('transcript_path'),
    'cwd': input_data.get('cwd', ''),
    'event': hook_event,
    'status': status_map.get(hook_event, input_data.get('status', 'unknown')),
    'permission_mode': input_data.get('permission_mode'),
    'tool': input_data.get('tool_name'),
    'tool_input': input_data.get('tool_input') if isinstance(input_data.get('tool_input'), dict) else None,
    'tool_use_id': input_data.get('tool_use_id'),
    'interactive': True,
    # Which login this session uses: each Codex account has its own home.
    'codex_home': os.environ.get('CODEX_HOME') or os.path.expanduser('~/.codex'),
}

def process_table():
    import subprocess
    try:
        ps_output = subprocess.check_output(
            ['/bin/ps', '-axo', 'pid=,ppid=,tty=,comm='],
            text=True,
            timeout=0.5,
        )
    except Exception:
        return {}

    table = {}
    for line in ps_output.splitlines():
        parts = line.strip().split(None, 3)
        if len(parts) < 4 or not parts[0].isdigit() or not parts[1].isdigit():
            continue

        table[int(parts[0])] = {
            'ppid': int(parts[1]),
            'tty': parts[2],
            'command': os.path.basename(parts[3]).lower(),
        }

    return table

def codex_process_context():
    processes = process_table()
    pid = os.getppid()
    fallback = None
    visited = set()

    for _ in range(8):
        if pid in visited:
            break

        visited.add(pid)
        info = processes.get(pid)
        if info is None:
            break

        origin = 'cli' if info['tty'] != '??' else 'desktop'

        if 'codex' in info['command']:
            return (pid, origin)

        if fallback is None:
            # Known limitation: if Codex is hidden behind a differently named long-lived wrapper,
            # this fallback may track the wrapper/shell and leave the session visible longer.
            fallback = (pid, origin)

        if info['ppid'] <= 1 or info['ppid'] == pid:
            break

        pid = info['ppid']

    return fallback

def has_non_empty_list(value):
    return isinstance(value, list) and len(value) > 0

def input_has_attachments(data):
    for key in ('images', 'local_images', 'attachments', 'files'):
        if has_non_empty_list(data.get(key)):
            return True

    return False

def normalized_text(value):
    return value.strip() if isinstance(value, str) else ''

TRANSCRIPT_TAIL_LINES = 200
TRANSCRIPT_READ_CHUNK = 1024 * 1024

def transcript_tail_lines(path):
    # Reads backwards only as far as the last 200 lines, instead of loading a whole rollout
    # (often tens of megabytes) on every prompt. Lines can be megabytes long (inline images).
    with open(path, 'rb') as transcript:
        start = transcript.seek(0, os.SEEK_END)
        chunks = []
        newlines = 0
        # One more newline than lines needed, because the first piece read may start mid-line.
        while start > 0 and newlines <= TRANSCRIPT_TAIL_LINES:
            size = min(TRANSCRIPT_READ_CHUNK, start)
            start -= size
            transcript.seek(start)
            chunk = transcript.read(size)
            chunks.append(chunk)
            newlines += chunk.count(b'\n')
    lines = b''.join(reversed(chunks)).split(b'\n')
    if lines and lines[-1] == b'':
        lines.pop()
    if start > 0:
        lines.pop(0)
    return [line.decode('utf-8', 'replace') for line in lines[-TRANSCRIPT_TAIL_LINES:]]

def is_user_message_item(payload):
    item = payload.get('item')
    return (
        payload.get('type') == 'item_completed' and
        isinstance(item, dict) and
        item.get('type') == 'UserMessage'
    )

def transcript_user_message_attachment_state(path, normalized_prompt):
    if not path:
        return None

    try:
        lines = transcript_tail_lines(path)
    except Exception:
        return None

    for line in reversed(lines):
        try:
            event = json.loads(line)
        except Exception:
            continue

        payload = event.get('payload')
        if not isinstance(payload, dict):
            continue

        if is_user_message_item(payload):
            # Codex versions that record prompts as UserMessage items write them only after
            # UserPromptSubmit hooks finish, so waiting for this prompt can never succeed.
            return False

        if payload.get('type') != 'user_message':
            continue

        if normalized_text(payload.get('message')) != normalized_prompt:
            return None

        return (
            has_non_empty_list(payload.get('images')) or
            has_non_empty_list(payload.get('local_images'))
        )

    return None

def latest_transcript_user_message_has_attachments(path, prompt):
    normalized_prompt = normalized_text(prompt)
    if not normalized_prompt:
        return False

    for attempt in range(5):
        state = transcript_user_message_attachment_state(path, normalized_prompt)
        if state is not None:
            return state

        if attempt < 4:
            import time
            time.sleep(0.05)

    return False

if hook_event == 'PermissionRequest' and not output['tool_use_id']:
    import uuid
    output['tool_use_id'] = str(uuid.uuid4())

context = codex_process_context() if hook_event in ('SessionStart', 'UserPromptSubmit', 'PermissionRequest') else None
if context:
    output['codex_process_id'] = context[0]
    output['codex_origin'] = context[1]

prompt = input_data.get('prompt')
if prompt:
    output['user_prompt'] = prompt

if hook_event == 'UserPromptSubmit':
    output['has_attachments'] = (
        input_has_attachments(input_data) or
        latest_transcript_user_message_has_attachments(input_data.get('transcript_path'), prompt)
    )

try:
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    # A Mochi that is stuck must not hold up Codex.
    sock.settimeout(2)
    sock.connect(os.environ['MOCHI_SOCKET_PATH'])
    sock.sendall(json.dumps(output).encode())
    if hook_event == 'PermissionRequest':
        # Finish the request body while keeping the read side open for the user's decision.
        # No response (app unavailable, popup disabled, timeout) leaves approval to Codex.
        sock.shutdown(socket.SHUT_WR)
        sock.settimeout(290)
        chunks = []
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            chunks.append(chunk)
        if chunks:
            sys.stdout.write(b''.join(chunks).decode())
            sys.stdout.flush()
    sock.close()
except Exception:
    pass
"

exit 0
