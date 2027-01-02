# Mochi

A little world in your MacBook's notch. Mochi shows what your coding agents are doing, lets you answer Claude Code and Codex from the notch, and fits music, files, your calendar and a few handy tools into the same space.

Mochi is a personal fork of [Notchi](https://github.com/sk-ruban/notchi) by [@sk-ruban](https://github.com/sk-ruban), reworked with a new look, new features and new mascots.

## What it does

**Agents**
- A pixel island where buddies for Claude Code, Codex, Antigravity CLI and Gemini CLI react to your sessions in real time: working, waiting, sleeping, compacting, happy or upset. You can pick another buddy for each, or import a pet made for Codex.
- Using [T3 Code](https://t3.codes)? Grok Build gets its own astronaut, and every other provider signed in there, such as OpenCode, gets a robot in its own color. You can also connect T3 Code on your other machines.
- Nine island scenes (forest, grassland, water, ground, desert, village, void, mushroom grotto, winter), or let it cycle automatically.
- One row per session; click a row to open its live activity feed.
- When Claude Code or Codex asks for permission, the notch drops down with the exact command and **Deny / Always allow / Allow** buttons (Claude orange, Codex blue). It shows the full request and, before you choose *Always allow*, the exact rule that would be saved and where.
- Usage bars with reset times for Claude, Codex, Gemini and every provider signed in to T3 Code. Several accounts of one provider share a bar. Claude usage is read locally from Claude Code's status line when it's available.
- Optional emotion analysis of your prompts (Anthropic, OpenAI or Gemini) so the buddies react to your mood. It's off until you turn it on in Settings, or stays on if you had already saved an API key before 1.8.6.

**The closed notch**
- Shows the most important thing going on, in this order: approval needed → volume or brightness → usage warning → battery → timer → agent working → music. Anything else waits as small dots.
- Volume level when you change it (optionally replacing the macOS volume pop-up), a countdown timer, and a music playback animation tinted from the album art that goes flat when paused. The bars are decorative; they do not measure audio.

**Tabs** (switch by resting the pointer on them)
- **Home**: the island, your sessions, usage and a music strip for Spotify and Apple Music. The full player shows synced lyrics beside the controls; expand them (or press **L**) to see only the lyrics, and **Esc** to go back.
- **Calendar**: a month you can click through and the day's events, with **Join** for meeting links.
- **Tasks**: tasks with editable deadlines, urgency colors and completion history. Click a completed task's checkmark to reopen it. Optional read-only Google Tasks imports are currently disabled.

Click **Files** on the right to open the file shelf. You can also drag files onto the notch to keep them on the shelf or AirDrop them. Select files on the shelf to convert them, such as HEIC to JPEG or MOV to MP4.

**Settings**
- Hover timing presets and sliders, haptics, and hiding in full-screen apps.
- Choose what the closed notch shows, glass strength, which calendars to show, and which agents to connect.

Mochi runs on your Mac with no telemetry or analytics. Features that connect to online services include Spotify album art (Apple Music artwork is read locally from the app, with no network request), lyrics from [LRCLIB](https://lrclib.net), provider usage, model prices from [models.dev](https://models.dev), T3 Code servers you add, release update checks via [trymochi.org](https://trymochi.org/api/releases) (falling back to GitHub Releases or `gh` CLI when rate-limited), and optional emotion analysis, which sends up to 2,000 characters of each prompt to the provider you pick. It uses the API key you save in Mochi; with Claude and no saved key, it uses the one in Claude Code's settings. If you turn on **Bars Follow the Music** (off by default), Mochi listens to Spotify or Apple Music on this Mac to move the bars; the sound stays in memory for a few seconds and is never saved or sent. Google Tasks import is temporarily disabled. See the [Privacy Policy](https://trymochi.org/privacy).

## Requirements

- macOS 15 (Sequoia) or later, on a MacBook with a notch
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://openai.com/codex/), [Antigravity CLI](https://antigravity.google/docs/cli/install/), [Gemini CLI](https://github.com/google-gemini/gemini-cli), and/or T3 Code
- Xcode 26 to build

## Download

Download the latest release from [trymochi.org](https://trymochi.org) or [GitHub Releases](https://github.com/mochi-notch/mochi/releases).
Builds starting with v1.8.0 support Apple silicon (`arm64`) and are signed with Developer ID and notarized by Apple. Release notes include installation details and any known limitations.

See [release conventions](docs/RELEASING.md) for versioning, packaging, and the
requirements for a stable release.

## Build and run

```bash
git clone https://github.com/mochi-notch/mochi.git
cd mochi
open Mochi/Mochi.xcodeproj
```

Pick the **Mochi** scheme and run. To run the tests from the command line:

```bash
./scripts/test.sh all
```

To show only Mochi’s indicators for the volume and built-in display brightness keys,
enable **Replace macOS Volume & Brightness Pop-ups** in Settings and grant Accessibility
permission. Option–Shift adjusts brightness in quarter steps. Unsupported brightness
control falls back to macOS so the keys keep working.

### Local development loop

Run `./scripts/dev.sh install` after a change to build, update
`/Applications/Mochi.app`, and relaunch it. The app only quits after the
build succeeds. Settings keep the same bundle ID. Build output is in
`build/dev/build.log`.

Use `./scripts/dev.sh build` to build without restarting, or `./scripts/dev.sh run`
to launch from `build/dev/Mochi.app` without updating Applications. Set
`MOCHI_APP_PATH` for a different installation path.

Full Xcode builds assets from source. With only Command Line Tools, the script
compiles all Swift source and reuses the installed app's asset catalog and
localizations; asset or translation edits require Xcode. Builds use local ad hoc
signing by default, which can require granting macOS permissions again. Set
`MOCHI_SIGN_IDENTITY` to a valid local signing identity to keep signing consistent.
The XCTest suite requires full Xcode; run `./scripts/test.sh all` there.

On first launch Mochi installs small hooks for Claude Code (`~/.claude/settings.json`) and Codex (`~/.codex/hooks.json`) so it can see session activity. In Codex, approve them once with `/hooks`. Hooks and agents can be turned off any time in **Settings › Providers**.

To track Gemini through **Antigravity CLI (`agy`)**, start `agy` once, then enable **Gemini** in **Settings › Providers** and start a new Antigravity conversation. Mochi uses the Gemini mascot for Antigravity, tracks model/tool activity, and returns to idle when the turn finishes. Its status-line observer supplies quota percentages and reset times to the usage bars, detail page, and collapsed ring. Tool approvals remain in Antigravity. The integration adds a named `mochi` entry to `~/.gemini/config/hooks.json`, preserving other hooks and backing up changes. It also adds a silent status-line observer alongside the built-in display, or chains your existing custom status line; disabling the integration restores the previous configuration. Antigravity can list its active hooks with `/hooks`. See [Google’s setup guide](https://antigravity.google/docs/getting-started?tab=cli) for installation and sign-in.

For legacy Gemini CLI accounts that still have access, start the CLI once so it creates its settings directory, then enable **Gemini** in **Settings › Providers** and reopen the CLI. Mochi adds local lifecycle hooks to Gemini CLI’s settings and backs up an existing file before editing it. The integration shows session activity and uses the CLI’s existing sign-in.

## Permissions

macOS asks for these only when you use the feature:

| Permission | Used for |
| --- | --- |
| Automation (Spotify, Apple Music) | Showing what's playing and play/pause/skip |
| Calendars | The Calendar tab |
| Accessibility | Only if you turn on *Replace macOS Volume & Brightness Pop-ups* |
| System Audio Recording | Only if you turn on *Bars Follow the Music* |
| Desktop, Documents, Downloads and external drives | Cover art for local files you play in Spotify |
| Keychain | Reading your Claude Code login for usage, and storing API keys and T3 Code server logins |

## Project layout

```
Mochi/Mochi/        App source (SwiftUI + AppKit)
  Core/             Settings, paths, hit-testing
  Models/           Sessions, states, live activities
  Services/         Hooks, usage, Spotify and Apple Music, calendar, volume
  Views/            Panel, tabs, settings
  Resources/        Hook scripts and pricing data
Mochi/Tests/        Unit tests
scripts/            Test runner and art generators
```

## Credits & License

- Free, open-source software licensed under [GPL-3.0-only](LICENSE)
- [Notchi](https://github.com/sk-ruban/notchi) by [@sk-ruban](https://github.com/sk-ruban): the project Mochi is built on
- [Claude Island](https://github.com/farouqaldori/claude-island): Notchi's original design inspiration
- Third-party icons, trademark notices, and license texts are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

Claude is a trademark of Anthropic. ChatGPT and Codex are trademarks of OpenAI. Gemini is a trademark of Google. Grok Build and its logo belong to their owner. Spotify is a trademark of Spotify AB. Apple Music is a trademark of Apple Inc. Mochi is not affiliated with any of them.

## License

GPL-3.0-only, the same as Notchi. See [LICENSE](LICENSE).
