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
notary_auth=()
if [[ -n "${MOCHI_NOTARY_PROFILE:-}" ]]; then
  notary_auth=(--keychain-profile "$MOCHI_NOTARY_PROFILE")
elif [[ -n "${MOCHI_NOTARY_KEY:-}" || -n "${MOCHI_NOTARY_KEY_ID:-}" || -n "${MOCHI_NOTARY_ISSUER:-}" ]]; then
  [[ -n "${MOCHI_NOTARY_KEY:-}" && -n "${MOCHI_NOTARY_KEY_ID:-}" && -n "${MOCHI_NOTARY_ISSUER:-}" ]] || {
    echo 'Set MOCHI_NOTARY_KEY, MOCHI_NOTARY_KEY_ID, and MOCHI_NOTARY_ISSUER together.' >&2
    exit 1
  }
  notary_auth=(--key "$MOCHI_NOTARY_KEY" --key-id "$MOCHI_NOTARY_KEY_ID" --issuer "$MOCHI_NOTARY_ISSUER")
fi
if [[ ${#notary_auth[@]} -gt 0 && "$MOCHI_SIGN_IDENTITY" != Developer\ ID* ]]; then
  echo 'Notarization requires MOCHI_RELEASE_SIGN_IDENTITY set to a Developer ID Application certificate.' >&2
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
if [[ ${#notary_auth[@]} -gt 0 ]]; then
  notary_zip="$out/$tag-$arch-notarize.zip"
  rm -f "$notary_zip"
  ditto -c -k --keepParent "$stage/Mochi.app" "$notary_zip"
  xcrun notarytool submit "$notary_zip" "${notary_auth[@]}" --wait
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
  dmg_codesign=(--force --sign "$MOCHI_SIGN_IDENTITY" --timestamp)
  if [[ -n "${MOCHI_KEYCHAIN_PATH:-}" ]]; then
    dmg_codesign+=(--keychain "$MOCHI_KEYCHAIN_PATH")
  fi
  codesign "${dmg_codesign[@]}" "$dmg"
fi
if [[ ${#notary_auth[@]} -gt 0 ]]; then
  xcrun notarytool submit "$dmg" "${notary_auth[@]}" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
fi
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")

echo "Release: $tag; build $(cat BUILD_NUMBER); architecture $arch"
echo "$zip"
echo "$dmg"
