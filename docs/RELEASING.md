# Releases

Starting with **1.6.0** (build 16), every release uses exactly MAJOR.MINOR.PATCH. Use 1.6.1 for a fix, 1.7.0 for a compatible feature, or 2.0.0 for a breaking change. Reset lower components when bumping major or minor. No suffixes, metadata, or GitHub prereleases. Leave historical tags and assets intact.

Set `VERSION` to the numeric version and `RELEASE_TAG` to `v` followed by that version. Increment `BUILD_NUMBER` for each distribution and keep all Xcode version defaults in sync. Never replace an existing asset with different code. Ship a new version.

## Checklist

1. Update versions and `CHANGELOG.md`. Run `python3 scripts/check-version.py`. Remove secrets and unrelated files from the diff.
2. Run `./scripts/test.sh all` with full Xcode, plus the relevant manual checks. Use focused checks locally when only Command Line Tools are available. Require passing Xcode CI before publishing and disclose local build limitations.
3. Run `./scripts/release.sh vX.Y.Z`. It needs the signing and notarization settings below and stops without them. It builds Release, verifies the signature, writes a ZIP and SHA-256 checksum under `build/releases/`, and prints the architecture. Command Line Tools builds reuse the installed asset catalog and localizations; use Xcode for asset or translation changes.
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

Assets: `Mochi-TAG-ARCH.dmg` (for direct installs) and `Mochi-TAG-ARCH.zip` (for the in-app updater), each with a matching `.sha256`. Use `universal` only when both arm64 and x86_64 slices are verified. Include `LICENSE` and `THIRD_PARTY_NOTICES.md` in the downloads. GitHub's source archive provides the matching GPL source.

## In-app updates

Settings → Updates checks `https://trymochi.org/api/releases` first and falls back to GitHub Releases on demand, shows notes, and downloads the matching architecture ZIP with its SHA-256 checksum. If GitHub rate-limits unauthenticated requests (or for private-repository testing), Mochi falls back to an existing GitHub CLI login (`gh auth login`); Mochi does not store GitHub credentials. Keep asset names consistent with `release.sh`.

Install and Restart validates the bundle identifier, code signature, version, architecture, minimum macOS version, and startup-confirmation protocol before staging beside the installed app. Every update must be signed by Mochi's release team, whatever signed the installed app, so an ad-hoc release cannot be installed from inside Mochi. Certificate-signed installations also require the new app to satisfy the current app's designated requirement. The checks use only tools that ship with macOS, never Apple's developer tools.

The detached installer waits for Mochi to quit, moves the current app into a unique sibling rollback bundle, installs the staged app, and relaunches it. It records that bundle as the version to restore only after the new app has started. If the app does not confirm startup within 30 seconds or exits immediately, the installer restores the previous app. Updates settings offers Restore Previous Version and Restart. Preferences, provider configuration, and session files stay outside the app bundle. Back Up Current App also supports a manual backup under `~/Library/Application Support/Mochi/Backups/`. No update bypasses Gatekeeper or elevates privileges; unwritable Applications folders require manual installation. Releases predating `MochiUpdateProtocolVersion=1` require manual installation.

## Signing and Accessibility

Use `MOCHI_RELEASE_SIGN_IDENTITY` for the `Developer ID Application` identity on the release machine and either `MOCHI_NOTARY_PROFILE` (local `xcrun notarytool store-credentials` profile) or `MOCHI_NOTARY_KEY` + `MOCHI_NOTARY_KEY_ID` + `MOCHI_NOTARY_ISSUER` (GitHub Actions CI) to submit and staple notarization automatically in `scripts/release.sh`. `.github/workflows/release.yml` runs on `v*.*.*` tag pushes (or `workflow_dispatch`) using the `release` GitHub environment secrets so maintainers can publish signed, notarized releases from GitHub without holding certificates locally. Tests and packaging run side by side on separate Macs, and nothing is published unless both pass. It marks what it publishes as the latest release, so don't rerun an older version's build once a newer one is out. When GitHub has no free Mac it gives up on a run before starting it; `.github/workflows/retry.yml` starts tag-push releases and test runs again up to five times. It leaves alone real failures, cancelled runs, and anything a newer tag or commit replaced. Rerun manually started releases yourself. Pushes to `main` whose newest commit message starts with `Release Mochi ` skip the separate Build & Test run once their `vX.Y.Z` tag shows up, because the release tests the same commit. Without the tag within two minutes, they are tested as usual. Workflow actions are pinned to full commits, which Dependabot keeps current; pass values into workflow scripts through `env:`, never by pasting `${{ }}` into them. `scripts/tests/test-release-safety.py` checks both. `dev.sh` applies `--options runtime --timestamp` automatically when signing with `Developer ID*`. Release packaging never auto-selects the local development certificate. To make a package for internal testing without the release certificate, set `MOCHI_ALLOW_ADHOC=1`: it is signed ad hoc and its file names end in `-adhoc`. Never publish one. Keep `com.mktaher.mochi` and a compatible designated requirement across updates. Compare `codesign -dr -` for the old and new bundles. Test an in-place update with Accessibility enabled and confirm the override still works. The first transition from ad-hoc signing may require another grant. Once using Developer ID, never revert to ad-hoc signing. Keep local development builds separate from installed GitHub copies.

## Production gate

Google Tasks sign-in is **temporarily disabled** (`GoogleTasksService.isIntegrationEnabled = false`, and `scripts/release.sh` omits `google-tasks-client.json` unless `MOCHI_INCLUDE_GOOGLE_TASKS_CLIENT=1` is explicitly set). Before re-enabling Google Tasks for public distribution, follow [the Google Tasks launch checklist](GOOGLE_TASKS_LAUNCH.md): public homepage/privacy policy, domain ownership, production audience, required Google verification, and a sign-in test with an account outside the test-user list.

Before public distribution, use a full-source universal Xcode build, Developer ID signing and notarization, verify Gatekeeper acceptance on a separate Mac, and test installation/upgrade, permission recovery, and provider-hook review. Do not work around macOS security checks in the release scripts.

## Which Macs GitHub Actions uses

Everything runs on GitHub's free `macos-15` Macs unless one of these repository variables (Settings → Secrets and variables → Actions → Variables) names another runner, such as `blacksmith-6vcpu-macos-15`:

- `MAC_RUNNER`: tests.
- `MAC_SIGNING_RUNNER`: building, signing, and notarizing a release. That company's Mac then handles the Developer ID certificate and the notarization key, so set it only if you trust them with those.

The runner needs Xcode at the path in `DEVELOPER_DIR`. Delete the variable to go back to GitHub's Macs.
