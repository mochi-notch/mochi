#!/usr/bin/env bash
# Everything GitHub checks before a change or a release counts as good.
# The small checks run next to the app's tests, which spend much of their time waiting.
set -euo pipefail
cd "$(dirname "$0")/.."

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT
names=() pids=()
start() {
    local name="$1"
    shift
    "$@" > "$logs/${#pids[@]}" 2>&1 &
    names+=("$name")
    pids+=("$!")
}

start "Task checks" bash scripts/test-tasks.sh
start "Google client checks" python3 scripts/tests/test-google-tasks-client.py
start "Release safety checks" python3 scripts/tests/test-release-safety.py

failed=0
./scripts/test.sh all || failed=1

for i in "${!pids[@]}"; do
    result=passed
    wait "${pids[$i]}" || { result=FAILED; failed=1; }
    echo "===> ${names[$i]}: $result"
    cat "$logs/$i"
done
exit "$failed"
