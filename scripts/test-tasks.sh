#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-task-check.XXXXXX")
trap 'rm -rf "$task_dir"' EXIT
mkdir -p build/dev/ModuleCache
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor \
    -module-cache-path build/dev/ModuleCache \
    Mochi/Mochi/Services/DailyTaskStore.swift \
    Mochi/Mochi/Services/GoogleTasksAPI.swift \
    Mochi/Mochi/Services/GoogleTasksOAuth.swift \
    scripts/tests/task-check.swift -o "$task_dir/task-check"
"$task_dir/task-check"
