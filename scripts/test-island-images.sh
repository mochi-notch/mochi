#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d "${TMPDIR:-/private/tmp}/mochi-island-check.XXXXXX")
trap 'rm -rf "$check_dir"' EXIT
fixture="$check_dir/SceneCheck.app/Contents"
mkdir -p "$fixture/MacOS" "$fixture/Resources" build/dev/ModuleCache
cp Mochi/Mochi/Assets.xcassets/WinterIsland.imageset/scene.png "$fixture/Resources/WinterIsland.png"
swiftc -parse-as-library -module-cache-path build/dev/ModuleCache \
    Mochi/Mochi/Views/IslandBackgroundImage.swift scripts/tests/island-image-resource-check.swift \
    -o "$fixture/MacOS/Check"
"$fixture/MacOS/Check"
