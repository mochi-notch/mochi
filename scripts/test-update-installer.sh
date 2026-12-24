#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-update-tests.XXXXXX")
mkdir -p build/dev/ModuleCache
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache scripts/tests/update-fixture.swift -o "$test_dir/fixture"
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache scripts/tests/update-transaction-check.swift -o "$test_dir/check"
# Recording the copy to go back to would change the settings of the Mochi installed on this Mac.
sed 's#/usr/bin/defaults#/usr/bin/true#' Mochi/Mochi/Resources/mochi-update.sh > "$test_dir/mochi-update.sh"
"$test_dir/check" "$test_dir/fixture" "$test_dir/mochi-update.sh"
