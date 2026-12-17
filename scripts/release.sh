#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(cat VERSION)"
tag="${1:?Usage: ./scripts/release.sh vX.Y.Z}"
[[ "$tag" == "v$version" ]] || { echo 'Tag must match v<VERSION>.' >&2; exit 1; }
# Google Tasks integration is temporarily disabled; opt in explicitly before re-enabling.
export MOCHI_REQUIRE_GOOGLE_TASKS_CLIENT="${MOCHI_INCLUDE_GOOGLE_TASKS_CLIENT:-0}"
# Never distribute a build signed by the local development certificate.
export MOCHI_SIGN_IDENTITY="${MOCHI_RELEASE_SIGN_IDENTITY:--}"
notary_profile="${MOCHI_NOTARY_PROFILE:-}"
if [[ -n "$notary_profile" && "$MOCHI_SIGN_IDENTITY" != Developer\ ID* ]]; then
  echo 'MOCHI_NOTARY_PROFILE requires MOCHI_RELEASE_SIGN_IDENTITY set to a Developer ID Application certificate.' >&2
  exit 1
fi
MOCHI_BUILD_CONFIGURATION=Release ./scripts/dev.sh build
app="$PWD/build/dev/Mochi.app"
if [[ "${MOCHI_INCLUDE_GOOGLE_TASKS_CLIENT:-0}" == "1" ]]; then
  python3 scripts/prepare-google-tasks-client.py "$app/Contents/Resources/google-tasks-client.json"
fi
arch="$(lipo -archs "$app/Contents/MacOS/Mochi")"
if [[ "$arch" == *arm64* && "$arch" == *x86_64* ]]; then arch=universal; fi
out="$PWD/build/releases"
stage="$out/$tag-$arch"
rm -rf "$stage"
mkdir -p "$stage"
ditto "$app" "$stage/Mochi.app"
cp LICENSE THIRD_PARTY_NOTICES.md "$stage/"
codesign --verify --deep --strict "$stage/Mochi.app"
if [[ -n "$notary_profile" ]]; then
  notary_zip="$out/$tag-$arch-notarize.zip"
  rm -f "$notary_zip"
  ditto -c -k --keepParent "$stage/Mochi.app" "$notary_zip"
  xcrun notarytool submit "$notary_zip" --keychain-profile "$notary_profile" --wait
  rm -f "$notary_zip"
  xcrun stapler staple "$stage/Mochi.app"
  xcrun stapler validate "$stage/Mochi.app"
fi
zip="$out/Mochi-$tag-$arch.zip"
rm -f "$zip" "$zip.sha256"
ditto -c -k --sequesterRsrc "$stage" "$zip"
(cd "$out" && shasum -a 256 "$(basename "$zip")" > "$(basename "$zip").sha256")

dmg_stage="$out/$tag-$arch-dmg"
dmg="$out/Mochi-$tag-$arch.dmg"
rm -rf "$dmg_stage" "$dmg" "$dmg.sha256"
mkdir -p "$dmg_stage"
ditto "$stage/Mochi.app" "$dmg_stage/Mochi.app"
ln -s /Applications "$dmg_stage/Applications"
cp LICENSE THIRD_PARTY_NOTICES.md "$dmg_stage/"
hdiutil create -volname "Mochi $version" -srcfolder "$dmg_stage" -ov -format UDZO "$dmg" >/dev/null
rm -rf "$dmg_stage"
if [[ "$MOCHI_SIGN_IDENTITY" == Developer\ ID* ]]; then
  codesign --force --sign "$MOCHI_SIGN_IDENTITY" --timestamp "$dmg"
fi
if [[ -n "$notary_profile" ]]; then
  xcrun notarytool submit "$dmg" --keychain-profile "$notary_profile" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
fi
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")

echo "Release: $tag; build $(cat BUILD_NUMBER); architecture $arch"
echo "$zip"
echo "$dmg"
