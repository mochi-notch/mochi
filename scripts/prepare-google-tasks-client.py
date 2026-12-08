#!/usr/bin/env python3
"""Validate and stage a desktop app registration, never a user's OAuth tokens."""
import argparse
import json
import os
from pathlib import Path
import re
import tempfile


def read_client(path):
    if path.stat().st_size > 65_536:
        raise ValueError("OAuth client file is too large")
    document = json.loads(path.read_text())
    if not isinstance(document, dict) or not isinstance(document.get("installed"), dict):
        raise ValueError("Expected a Google Desktop app client JSON")
    def has_tokens(value):
        if isinstance(value, dict):
            return any(key.lower().replace("_", "") in {"accesstoken", "refreshtoken", "idtoken"}
                       or has_tokens(item) for key, item in value.items())
        if isinstance(value, list):
            return any(has_tokens(item) for item in value)
        return False
    if has_tokens(document):
        raise ValueError("Refusing a file containing user OAuth tokens")
    installed = document["installed"]
    client_id = installed.get("client_id")
    if not isinstance(client_id, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+\.apps\.googleusercontent\.com", client_id):
        raise ValueError("Invalid Google desktop client ID")
    client = {"client_id": client_id}
    secret = installed.get("client_secret")
    if secret is not None:
        if not isinstance(secret, str) or not secret:
            raise ValueError("Invalid desktop client secret")
        client["client_secret"] = secret
    return {"installed": client}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path, nargs="?")
    args = parser.parse_args()
    try:
        client = read_client(args.source)
        if args.destination:
            args.destination.parent.mkdir(parents=True, exist_ok=True)
            fd, temporary = tempfile.mkstemp(dir=args.destination.parent, prefix=".google-client-")
            try:
                with os.fdopen(fd, "w") as output:
                    json.dump(client, output, indent=2)
                    output.write("\n")
                # Desktop app registration is public bundle metadata, not a user
                # token. Other accounts running /Applications/Mochi.app need it.
                os.chmod(temporary, 0o644)
                os.replace(temporary, args.destination)
            finally:
                if os.path.exists(temporary):
                    os.unlink(temporary)
        print("Google Tasks desktop client validated" + (" and staged." if args.destination else "."))
    except (OSError, ValueError, TypeError):
        parser.exit(1, "Invalid Google Tasks client. Use the downloaded Desktop app JSON, without user tokens.\n")


if __name__ == "__main__":
    main()
