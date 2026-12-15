#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(cat VERSION)"
tag="${1:?Usage: ./scripts/release.sh vX.Y.Z}"
[[ "$tag" == "v$version" ]] || { echo 'Tag must match v<VERSION>.' >&2; exit 1; }
export MOCHI_REQUIRE_GOOGLE_TASKS_CLIENT=1
# Never distribute a build signed by the local development certificate.
export MOCHI_SIGN_IDENTITY="${MOCHI_RELEASE_SIGN_IDENTITY:--}"
MOCHI_BUILD_CONFIGURATION=Release ./scripts/dev.sh build
app="$PWD/build/dev/Mochi.app"
python3 scripts/prepare-google-tasks-client.py "$app/Contents/Resources/google-tasks-client.json"
arch="$(lipo -archs "$app/Contents/MacOS/Mochi")"
if [[ "$arch" == *arm64* && "$arch" == *x86_64* ]]; then arch=universal; fi
out="$PWD/build/releases"
stage="$out/$tag-$arch"
mkdir -p "$stage"
ditto "$app" "$stage/Mochi.app"
cp LICENSE THIRD_PARTY_NOTICES.md "$stage/"
codesign --verify --strict "$stage/Mochi.app"
zip="$out/Mochi-$tag-$arch.zip"
ditto -c -k --sequesterRsrc "$stage" "$zip"
(cd "$out" && shasum -a 256 "$(basename "$zip")" > "$(basename "$zip").sha256")
echo "Release: $tag; build $(cat BUILD_NUMBER); architecture $arch"
echo "$zip"
