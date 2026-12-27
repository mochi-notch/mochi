# Working on Mochi

Mochi is a macOS notch companion built with SwiftUI and AppKit. Keep changes focused and preserve the user's settings, provider configuration, and session data.

## Code map

- `Mochi/Mochi/NotchContentView.swift`: collapsed slots, transient indicators, expanded panel.
- `Services/NotchPanelManager.swift`: geometry, hover, expansion, hit testing.
- `Services/SessionStore.swift` and `MochiStateMachine.swift`: sessions and approval lifecycle.
- `Services/*ProviderAdapter.swift`, `*HookInstaller.swift`, and `Resources/*hook.sh`: provider integrations.
- `Mochi/Tests`: XCTest coverage. Paths above are relative to `Mochi/Mochi` unless otherwise stated.

## Development

- Run `./scripts/dev.sh build` to compile without restarting the installed app.
- Run `./scripts/dev.sh install` after changes to build, update `/Applications/Mochi.app`, and relaunch. Do not keep copies of the previous app; official releases are the way back. Do not rebuild twice when a verified build can be installed directly.
- Full Xcode is preferred. The Command Line Tools fallback reuses the installed app's compiled assets/localizations and builds for the current Mac's architecture. It cannot verify asset changes or run XCTest.
- Run `./scripts/test.sh all` with Xcode. Add regression coverage for behavioral fixes; use focused checks when Xcode is unavailable and disclose that limit.
- Check menu-bar alignment, hover/click behavior, music and mascot coexistence, and approval dismissal for relevant UI changes. Respect Reduce Motion.
- Never auto-approve agent operations or trust new Codex hooks on the user's behalf. Preserve provider-specific response schemas and fall back to the provider when Mochi cannot handle a request.
- Avoid logging prompts, API keys, auth tokens, or full provider settings.

## Versions and releases

Starting at 1.6.0, use only MAJOR.MINOR.PATCH. Bump patch for fixes, minor for compatible features, major for breaking changes. Reset lower components to zero on a major or minor bump. Use matching `vX.Y.Z` Git tags and regular GitHub releases. Never use suffixes, build metadata, or prereleases. Increment the internal build number separately for each release. Run `python3 scripts/check-version.py` before packaging.

Follow `docs/RELEASING.md`. `VERSION`, `BUILD_NUMBER`, and `RELEASE_TAG` are authoritative; keep the Xcode project's defaults in sync. Release notes describe user-visible changes, not implementation history. Never claim an unrun check passed or label an ad hoc build as notarized.

Only commit, push, tag, or publish when requested. Do not rewrite shared history. GitHub destination: `mochi-notch/mochi`.
