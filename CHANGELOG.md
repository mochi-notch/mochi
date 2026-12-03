# Changelog

## Unreleased

### Added
- Gemini mascot support for Antigravity CLI (`agy`), including working, tool activity, quota percentages, and reset times.

### Fixed
- Antigravity status-line updates reconcile the mascot with the current idle or working state.
- Session retirement offers 1, 2, 5, 10, and 15 minute options and counts from task completion, without waiting for the sleep animation.
- Codex automatic reviews pass through without a notch prompt. Manual approval controls appear only for a confirmed human reviewer; unknown routing falls back to Codex.
- Pausing in the notch immediately flattens the waveform and preserves the song position. Older Spotify reads can no longer turn the notch back to playing.

## Unreleased

### Added
- Synced lyrics in the full music player, with an expand button (or **L**) for a lyrics-only view. Lyrics come from LRCLIB and can be turned off in Settings › Music.

## 1.1.0-beta.1 — 2026-12-01

### Added
- Inline volume and brightness indicators, including optional replacement of both macOS popups.
- Brief song-change previews and album art in an unused right notch slot.
- Codex approval cards with Allow and Deny, plus actual Codex chat titles and rename tracking.
- A build/relaunch script, version conventions, and repeatable release packaging.

### Fixed
- Closed-notch height follows the menu bar; volume and hover no longer grow vertically.
- The music waveform stays visible while an agent works.
- Usage connection status reflects available Codex data instead of requiring an active session.
- Automatic brightness changes no longer reopen or prolong the indicator.
- Removed the Source Code button from Settings.
