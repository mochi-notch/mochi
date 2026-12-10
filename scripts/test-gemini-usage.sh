#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-gemini-check.XXXXXX")
trap 'rm -rf "$check_dir"' EXIT
mkdir -p build/dev/ModuleCache
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache \
    Mochi/Mochi/Models/ISO8601Timestamps.swift Mochi/Mochi/Models/UsageQuota.swift \
    Mochi/Mochi/Services/GeminiQuotaHistory.swift scripts/tests/gemini-quota-history-check.swift \
    -o "$check_dir/check"
"$check_dir/check"
