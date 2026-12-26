#!/usr/bin/env python3
"""Gives every source file a timestamp made from its contents.

Xcode decides what to recompile by timestamp, and a fresh checkout stamps every file with the current time.
With this, a build restored from an earlier run only recompiles files that really changed.
"""

import hashlib
import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
START, SPAN = 1_000_000_000, 700_000_000  # 2001 to 2023: always in the past


def stamp(path):
    # In nanoseconds, so two versions of a file practically never share one.
    number = int.from_bytes(hashlib.sha256(path.read_bytes()).digest()[:8], "big")
    time = START * 10**9 + number % (SPAN * 10**9)
    os.utime(path, ns=(time, time))


if __name__ == "__main__":
    listed = subprocess.check_output(["git", "ls-files", "-z", "Mochi"], cwd=ROOT, text=True)
    files = [ROOT / name for name in listed.split("\0") if name]
    for file in files:
        if file.is_file() and not file.is_symlink():
            stamp(file)
    print(f"Stamped {len(files)} files.")
