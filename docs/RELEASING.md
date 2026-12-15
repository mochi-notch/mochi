# Releases

Starting with **1.6.0** (build 16), every release uses exactly MAJOR.MINOR.PATCH. Use 1.6.1 for a fix, 1.7.0 for a compatible feature, or 2.0.0 for a breaking change. Reset lower components when bumping major or minor. No suffixes, metadata, or GitHub prereleases. Leave historical tags and assets intact.

Set `VERSION` to the numeric version and `RELEASE_TAG` to `v` followed by that version. Increment `BUILD_NUMBER` for each distribution and keep all Xcode version defaults in sync. Never replace an existing asset with different code. Ship a new version.

## Checklist

1. Update versions and `CHANGELOG.md`. Run `python3 scripts/check-version.py`. Remove secrets and unrelated files from the diff.
2. Run `./scripts/test.sh all` with full Xcode, plus the relevant manual checks. Use focused checks locally when only Command Line Tools are available. Require passing Xcode CI before publishing and disclose local build limitations.
3. Run `./scripts/release.sh vX.Y.Z`. It builds Release, verifies the signature, writes a ZIP and SHA-256 checksum under `build/releases/`, and prints the architecture. Command Line Tools builds reuse the installed asset catalog and localizations; use Xcode for asset or translation changes.
4. Inspect the ZIP, embedded version/build, architecture, and notes. The release must match the committed source. Commit and push to `mochi-notch/mochi` before tagging.
5. Publish with `gh release create TAG ZIP CHECKSUM --repo mochi-notch/mochi --target COMMIT --title 'Mochi X.Y.Z' --notes-file NOTES`. Use the numeric version in the title.
6. Verify the release URL and downloadable assets. Retain the local rollback copy when updating Applications.

## Release-note format

Use only sections that have content. Keep bullets short and describe behavior, not the development process.

```markdown
## Added
- User-visible feature.

## Fixed
- User-visible fix.

## Download
- Apple silicon (arm64), macOS 15 or later.
- Signing/notarization status and any required setup or known limitation.
```

Assets: `Mochi-TAG-ARCH.zip` and the matching `.sha256`. Use `universal` only when both arm64 and x86_64 slices are verified. Include `LICENSE` and `THIRD_PARTY_NOTICES.md` in the download. GitHub's source archive provides the matching GPL source.

## In-app updates

Settings → Updates checks published GitHub releases on demand, shows notes, and downloads the matching architecture ZIP with its SHA-256 checksum. Private-repository testing can use an existing GitHub CLI login (`gh auth login`); Mochi does not store GitHub credentials. Public releases require no login. Keep asset names consistent with `release.sh`.

Install and Restart validates the bundle identifier, code signature, version, architecture, minimum macOS version, and startup-confirmation protocol before staging beside the installed app. Certificate-signed installations require the update to satisfy the current app's designated requirement. Early ad-hoc builds rely on the verified GitHub download and checksum; this is not a substitute for Developer ID signing/notarization.

The detached installer waits for Mochi to quit, moves the current app into a unique sibling rollback bundle, installs the staged app, and relaunches it. If the app does not confirm startup within 30 seconds or exits immediately, the installer restores the previous app. Updates settings offers Restore Previous Version and Restart. Preferences, provider configuration, and session files stay outside the app bundle. Back Up Current App also supports a manual backup under `~/Library/Application Support/Mochi/Backups/`. No update bypasses Gatekeeper or elevates privileges; unwritable Applications folders require manual installation. Releases predating `MochiUpdateProtocolVersion=1` require manual installation.

## Signing and Accessibility

Use `MOCHI_RELEASE_SIGN_IDENTITY` for the Developer ID Application identity on the release machine. Release packaging defaults to ad-hoc signing for internal testing and does not auto-select the local development certificate. Keep `com.mktaher.mochi` and a compatible designated requirement across updates. Compare `codesign -dr -` for the old and new bundles. Test an in-place update with Accessibility enabled and confirm the override still works. The first transition from ad-hoc signing may require another grant. Once using Developer ID, never revert to ad-hoc signing. Keep local development builds separate from installed GitHub copies.

## Production gate

Google Tasks sign-in uses one registered Mochi desktop client bundled at build
time. Release packaging requires that client. Follow [the Google Tasks launch
checklist](GOOGLE_TASKS_LAUNCH.md): public homepage/privacy policy, domain ownership,
production audience, required Google verification, and a sign-in test with an
account outside the test-user list. A bundled testing client does not establish
public readiness.

Before public distribution, use a full-source universal Xcode build, Developer ID signing and notarization, verify Gatekeeper acceptance on a separate Mac, and test installation/upgrade, permission recovery, and provider-hook review. Do not work around macOS security checks in the release scripts.
