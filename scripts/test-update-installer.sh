#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-update-tests.XXXXXX")
mkdir -p build/dev/ModuleCache
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache scripts/tests/update-fixture.swift -o "$test_dir/fixture"
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache scripts/tests/update-transaction-check.swift -o "$test_dir/check"
"$test_dir/check" "$test_dir/fixture" "$PWD/Mochi/Mochi/Resources/mochi-update.sh"
