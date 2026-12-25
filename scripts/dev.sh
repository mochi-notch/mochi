#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
case "$mode" in
    build|run|install) ;;
    *) echo 'Usage: ./scripts/dev.sh [build|run|install]' >&2; exit 2 ;;
esac
root="$PWD"
configuration="${MOCHI_BUILD_CONFIGURATION:-Debug}"
version="$(cat VERSION)"
release_tag="$(cat RELEASE_TAG)"
python3 scripts/check-version.py
build_number="$(cat BUILD_NUMBER)"
build="$root/build/dev"
app="$build/Mochi.app"
target="${MOCHI_APP_PATH:-/Applications/Mochi.app}"
include_google_tasks_client="${MOCHI_INCLUDE_GOOGLE_TASKS_CLIENT:-0}"
google_tasks_client="${MOCHI_GOOGLE_TASKS_CLIENT_FILE:-$root/Mochi/Mochi/Resources/google-tasks-client.json}"
if [[ "$include_google_tasks_client" == 1 || -n "${MOCHI_GOOGLE_TASKS_CLIENT_FILE:-}" || "${MOCHI_REQUIRE_GOOGLE_TASKS_CLIENT:-0}" == 1 ]]; then
    if [[ -f "$google_tasks_client" ]]; then
        python3 scripts/prepare-google-tasks-client.py "$google_tasks_client"
    else
        echo 'Google Tasks client missing. Set MOCHI_GOOGLE_TASKS_CLIENT_FILE to the Desktop app JSON.' >&2
        exit 1
    fi
fi
sign_identity="${MOCHI_SIGN_IDENTITY:-}"
if [[ -z "$sign_identity" ]]; then
    if security find-identity -v -p codesigning | grep -q '"Mochi Local Development"'; then
        sign_identity="Mochi Local Development"
    else
        sign_identity="-"
        echo 'Warning: ad-hoc signing changes app identity on every rebuild. Accessibility may need reapproval. See docs/DEVELOPMENT.md.' >&2
    fi
fi
mkdir -p "$build"

if xcrun --find actool >/dev/null 2>&1; then
    xcodebuild -project Mochi/Mochi.xcodeproj -scheme Mochi -configuration "$configuration" MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build_number" \
        -derivedDataPath "$build/DerivedData" CODE_SIGNING_ALLOWED=NO build > "$build/build.log" 2>&1 || {
        tail -80 "$build/build.log"; exit 1;
    }
    rm -rf "$app"
    ditto "$build/DerivedData/Build/Products/$configuration/Mochi.app" "$app"
else
    # Command Line Tools cannot compile asset catalogs. Reuse the installed app's
    # compiled art and localizations; Swift and loose resources come from this repo.
    [[ -f "$target/Contents/Resources/Assets.car" ]] || {
        echo 'Install Xcode or provide an existing Mochi.app via MOCHI_APP_PATH.' >&2; exit 1;
    }
    echo 'Building with Command Line Tools and the installed asset catalog.'
    rm -rf "$app"
    ditto "$target" "$app"
    sources=()
    while IFS= read -r -d '' source; do sources+=("$source"); done < <(find Mochi/Mochi -name '*.swift' -print0)
    compiler_flags=(-g -D DEBUG)
    if [[ "$configuration" == Release ]]; then compiler_flags=(-O -whole-module-optimization); fi
    swiftc -sdk "${MOCHI_SDK_PATH:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}" -target "$(uname -m)-apple-macos15.0" -parse-as-library "${compiler_flags[@]}" -D MOCHI_CLI_BUILD -module-name Mochi -swift-version 5 -enable-bare-slash-regex \
        -module-cache-path "$build/ModuleCache" -default-isolation MainActor \
        -enable-upcoming-feature NonisolatedNonsendingByDefault \
        -enable-upcoming-feature InferIsolatedConformances \
        -enable-upcoming-feature MemberImportVisibility \
        -enable-upcoming-feature IsolatedDefaultValues \
        "${sources[@]}" -o "$app/Contents/MacOS/Mochi" > "$build/build.log" 2>&1 || {
        tail -80 "$build/build.log"; exit 1;
    }
    ditto Mochi/Mochi/Resources "$app/Contents/Resources"
    # The installed catalog can predate this new scene. SwiftUI also resolves
    # named images from loose bundle resources, so preserve the source PNG.
    ditto Mochi/Mochi/Assets.xcassets/WinterIsland.imageset/scene.png "$app/Contents/Resources/WinterIsland.png"
fi
# Always stage explicitly: CLT builds must not inherit another build's client
# from the installed app. Only app registration fields enter the signed bundle.
if [[ "$include_google_tasks_client" == 1 || -n "${MOCHI_GOOGLE_TASKS_CLIENT_FILE:-}" || "${MOCHI_REQUIRE_GOOGLE_TASKS_CLIENT:-0}" == 1 ]] && [[ -f "$google_tasks_client" ]]; then
    python3 scripts/prepare-google-tasks-client.py "$google_tasks_client" "$app/Contents/Resources/google-tasks-client.json"
else
    rm -f "$app/Contents/Resources/google-tasks-client.json"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :MochiReleaseTag' "$app/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :MochiReleaseTag string $release_tag" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :MochiUpdateProtocolVersion' "$app/Contents/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c 'Add :MochiUpdateProtocolVersion integer 1' "$app/Contents/Info.plist"
# A Command Line Tools build starts from the installed app's Info.plist, which can predate this key.
plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$app/Contents/Info.plist"
codesign_args=(--force --sign "$sign_identity" --entitlements Mochi/Mochi/Mochi.entitlements)
if [[ -n "${MOCHI_KEYCHAIN_PATH:-}" ]]; then
    codesign_args+=(--keychain "$MOCHI_KEYCHAIN_PATH")
fi
if [[ "$sign_identity" == Developer\ ID* ]]; then
    codesign_args+=(--options runtime --timestamp)
fi
codesign "${codesign_args[@]}" "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
[[ "$mode" == build ]] && exit 0

# Quit only after a successful build. Never replace a running executable.
if pgrep -x Mochi >/dev/null; then
    osascript -e 'tell application id "com.mktaher.mochi" to quit'
    for ((attempt=0; attempt<50; attempt++)); do
        pgrep -x Mochi >/dev/null || break
        sleep 0.1
    done
    if pgrep -x Mochi >/dev/null; then
        echo 'Mochi did not quit; leaving the installed app untouched.' >&2; exit 1
    fi
fi
if [[ "$mode" == install ]]; then
    # Retain the previous app outside Applications for a quick rollback.
    if [[ -d "$target" ]]; then
        rm -rf "$build/Mochi.previous.app"
        ditto "$target" "$build/Mochi.previous.app"
    fi
    staged="$(dirname "$target")/.Mochi-update.app"
    rm -rf "$staged"
    ditto "$app" "$staged"
    codesign --verify --strict "$staged"
    rm -rf "$target"
    mv "$staged" "$target"
    app="$target"
fi
open "$app"
echo "Launched $app"
