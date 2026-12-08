# Releases

Use semantic versions: patch for fixes, minor for compatible features, major for breaking changes. Increment `BUILD_NUMBER` for each distributed build. `VERSION` contains three numbers, for example `1.1.0`; `RELEASE_TAG` contains the full name, including any beta suffix. Keep the app target's `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, and `MochiReleaseTag` defaults in sync. The app displays the full tag while retaining a numeric macOS bundle version.

Until production readiness, publish GitHub prereleases tagged `vX.Y.Z-beta.N`. The bundle keeps `X.Y.Z` as its display version and the numeric build number distinguishes builds. The first release under this process is `v1.1.0-beta.1`, build 2. Never replace an existing release asset with different code; increment the beta/build instead.

## Checklist

1. Update versions and `CHANGELOG.md`. Remove secrets and unrelated files from the diff.
2. Run `./scripts/test.sh all` with full Xcode, plus the relevant manual checks. If Xcode is unavailable, a beta may use focused checks; disclose this in its notes. Stable releases require a clean full-source Xcode build and passing CI.
3. Run `./scripts/release.sh vX.Y.Z-beta.N`. It builds Release, verifies the signature, writes a ZIP and SHA-256 checksum under `build/releases/`, and prints the architecture. Command Line Tools builds reuse the installed asset catalog and localizations; use Xcode for asset or translation changes.
4. Inspect the ZIP, embedded version/build, architecture, and notes. The release must match the committed source. Commit and push to `mktaher/mochi` before tagging.
5. Publish with `gh release create TAG ZIP CHECKSUM --repo mktaher/mochi --target COMMIT --title 'Mochi TAG' --notes-file NOTES --prerelease`. Omit `--prerelease` only for stable releases.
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

## Production gate

Google Tasks sign-in uses one registered Mochi desktop client bundled at build
time. Stable packaging requires that client. Follow [the Google Tasks launch
checklist](GOOGLE_TASKS_LAUNCH.md): public homepage/privacy policy, domain ownership,
production audience, required Google verification, and a sign-in test with an
account outside the test-user list. A bundled testing client does not establish
public readiness.

Before stable distribution, use a full-source universal Xcode build, Developer ID signing and notarization, verify Gatekeeper acceptance on a separate Mac, and test installation/upgrade, permission recovery, and provider-hook review. Do not work around macOS security checks in the release scripts.
