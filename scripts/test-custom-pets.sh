#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_pet="${1:?Usage: bash scripts/test-custom-pets.sh /path/to/codex-pet-folder}"
task_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-pet-check.XXXXXX")
mkdir -p build/dev/ModuleCache
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache \
    scripts/tests/pet-check-types.swift Mochi/Mochi/Models/CodexPet.swift \
    Mochi/Mochi/Services/CodexPetLibrary.swift scripts/tests/pet-library-check.swift \
    -o "$task_dir/check"
"$task_dir/check" "$task_pet"
