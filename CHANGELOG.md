# Changelog

## 1.15.1 — 2027-01-02

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Changed
- Mood analysis now uses newer, cheaper models by default: Claude Haiku 5.5 and GPT-6 Luna. Claude Sonnet 5.5 is available too. If you picked another Claude model yourself, Mochi keeps it.
- OpenAI is shutting down GPT-4.1 mini on January 14 and GPT-5.4 nano on April 1. If you use either one with OpenAI, Mochi switches you to GPT-6 Luna.
- When nothing is running, Home no longer lists only three agents. Any coding agent Mochi supports shows up there.

### Fixed
- Outdated text in the Setup Guide, Provider Health and About.

## 1.15.0 — 2027-01-02

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- Grok Build joins the notch. Its T3 Code sessions get their own astronaut buddy, and its usage shows the Grok Build logo.
- Sessions from every other T3 Code provider, such as OpenCode, now show up too, each with a robot in its own color.

### Changed
- Settings now has one list of providers instead of two. Switching off one that comes from T3 Code hides its sessions, usage and warnings.

### Fixed
- Two Grok Build accounts in T3 Code were labelled Cursor.
- Chats on other T3 Code servers could show the wrong provider.

## 1.14.0 — 2027-01-02

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- Use several accounts of the same provider in T3 Code? Mochi now combines them into one usage bar showing their average, the same way T3 Code does. Open the usage page to see each account on its own.
- Every other provider signed in to T3 Code shows its usage in Mochi too, with nothing extra to sign in to. Choose which ones appear on Home in Settings.
- Mochi tells you when one of your accounts runs out, and which one still has room.

### Changed
- Limits for more than one Claude or Codex account now come from T3 Code. Without it, Mochi shows one account per provider.

## 1.13.1 — 2026-12-27

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- Local files you play in Spotify now show their cover art, and the music bars pick up its colors. Mochi reads the cover from the song's own file, or from a cover image in the same folder. If your music is in Desktop, Documents or Downloads, macOS may ask once to let Mochi read that folder.

## 1.13.0 — 2026-12-27

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

This update is about speed: Mochi does the same work with far less battery and memory.

### Changed
- Mochi uses far less battery. With nothing running, it now uses about 0.2% of one CPU core instead of 3.5%. With music playing, about 2% instead of 10%.
- Mochi uses much less memory at launch and when you open the notch.
- A second approval request in the same T3 Code chat now makes a sound, and brings the chat back if you had dismissed it.
- Approval cards now also show fields an agent wants to set to nothing, so you can see when a request clears something.
- The daily budget now includes every Claude account Mochi is on for, and spend from separate Codex homes.
- Codex setup now checks all of Mochi's hooks, including the ones for approvals. If it asks you to approve hooks again, run /hooks in Codex.

### Fixed
- **T3 Code**
  - A chat keeps its place while its subagents are still working, instead of each subagent showing up as its own chat.
  - A chat keeps showing that it needs you while an approval is open, even if a tool runs meanwhile.
  - Claude's replies now show up.
  - A chat that switches to another provider shows up correctly.
  - A chat on a connected server no longer disappears when Mochi can't read one of its updates.
  - Connecting a server no longer erases the ones you connected before if Mochi couldn't read them at launch.
- **Costs**
  - Codex costs are no longer too high. Codex sometimes logs the same usage twice, and Mochi counted both. Your recent Codex costs will be recounted and may go down.
  - GPT pro models no longer look too cheap. Their cached input was counted as free.
  - Costs no longer miss lines from logs that are still being written.
- Claude's question card stays open when another tool finishes while you're answering.
- Links to a line in a file, like `app.swift:42`, now show the file in Finder. Before, clicking them did nothing.
- Mochi no longer crashes when mood analysis gets a badly formed reply.
- Closing Settings while recording a shortcut no longer turns your shortcuts off.
- Sound names you were editing are saved when you close Settings.
- Media keys Mochi doesn't handle now reach macOS.

## 1.12.1 — 2026-12-27

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- The music bars can now move with the song. Turn on Bars Follow the Music in Settings → Music. It's off by default, because macOS asks for System Audio Recording permission first and may show a recording indicator while music plays.
  - Mochi listens only to Spotify or Apple Music, never the microphone. Nothing is recorded, saved or sent.
  - If Mochi can't hear the music, the bars keep their usual animation.
- A back button next to play and forward in the open notch.

### Changed
- The music bars and artist name now use the album cover's main colour. Black and white covers get white and silver.
- The bars in the open notch sit next to the artist name.
- Animating the music bars uses less CPU.

### Fixed
- A song without a cover no longer keeps the previous song's colours.

## 1.11.1 — 2026-12-27

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Fixed
- Subagents running in T3 Code on this Mac now show up. Each one gets its own mascot while it works, and leaves when it finishes. This already worked for connected servers.
- The session list shows how many subagents are working for a chat on this Mac, too.
- A Claude task handed off in T3 Code no longer appears as a separate chat with a confusing name, and no longer plays the finished sound.

## 1.11.0 — 2026-12-26

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- Convert files right on the file shelf. Hover over a file, or select several, and choose Convert.
  - Photos (HEIC, PNG, JPEG, WebP, TIFF) become JPEG, PNG or HEIC.
  - Videos (MOV, MP4, M4V) become MP4, or an M4A with only the sound.
  - Audio (WAV, MP3, M4A, AIFF, FLAC) becomes M4A or FLAC.
- The new file is saved next to the original, which is never changed. If the name is taken, a number is added.
- Select several files on the shelf with Command-click, Shift-click or Command-A. Then convert, AirDrop, remove or drag them out together.

### Changed
- Clicking a file on the shelf now selects it. Double-clicking still opens it.
- Esc cancels choosing a format first, then clears the selection, then closes the panel.

## 1.10.0 — 2026-12-26

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- The Gemini tab now shows cost, tokens, your top model and a daily chart, just like Claude and Codex. It counts replies from Antigravity, including ones run through T3 Code. Costs are estimates at public API prices. Without token data, the tab keeps its quota chart.
- The All tab includes Gemini.

### Changed
- The Session and Weekly bars look the same on the Claude, Codex and Gemini tabs, and stay in place when you switch between them.
- Usage charts grow to fill the panel.
- Gemini's estimated cost counts toward your daily budget alert.
- Codex's Extra usage line is hidden when the balance is $0.00.

### Fixed
- The daily budget alert no longer counts yesterday's spend just after midnight.

## 1.9.2 — 2026-12-25

This maintenance release improves how quickly we can deliver updates. Mochi’s features and settings are unchanged.

## 1.9.1 — 2026-12-25

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Changed
- With two Codex accounts, each one gets its own full usage bar on Home, with its countdown, just like Claude and Antigravity. Hover over a bar to see the account's name.
- When four usage bars share the row, small symbols replace the Fast and Extra Usage labels.

## 1.9.0 — 2026-12-25

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- See chats running on your other machines through T3 Code. Connect a server in Settings → Providers → T3 Code servers. Mochi can only read its chats.
- Every subagent working on a connected server gets its own mascot, and leaves when it finishes.
- The session list shows which server a chat runs on and how many subagents are working for it.

### Fixed
- The icon next to the title in Settings no longer has a gray shape behind it.

## 1.8.9 — 2026-12-24

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Changed
- Codex sessions running in T3 Code use the thread's title from T3 Code.

### Fixed
- Claude sessions running in T3 Code show the thread's title instead of a folder name and your first message.

## 1.8.8 — 2026-12-23

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Added
- Codex sessions show which account they run under when you have more than one.
- Usage warnings at 80% and 95% cover every Codex account and name the one running low.

### Changed
- With more than one Codex account, Home shows a usage bar for each, and the Codex usage tab shows their limits side by side.
- Your main Codex account is named Personal or Business after its plan.
- A usage bar says "Not started" when the last window has ended and the next one hasn't begun.

### Fixed
- T3 Code sessions that use an additional Codex account now appear in Mochi.

## 1.8.7 — 2026-12-23

**Can't update from inside Mochi?** If you see "App verification or staging failed", download the DMG below and install it by hand once. Later updates will work from inside Mochi again.

### Changed
- Mochi installs an update only if it's signed by Mochi's own publisher.
- Update downloads no longer go to your Downloads folder, and copies left over from earlier updates are removed. The version you can go back to is kept.
- Music settings now say what lyrics lookups send to LRCLIB.

### Fixed
- Updating and restoring the previous version now work on Macs without the newest Apple developer tools.
- If an update is interrupted or the new version doesn't start, your current version stays or is put back.
- Mochi keeps following a session after a damaged character in its transcript, and no longer misses a reply that was half written.
- Claude sessions are found in project folders with spaces, underscores or other special characters in their path.
- Sending Claude or Codex a long prompt no longer hangs when Mochi is stuck.
- Allowing a Claude request sends it back exactly as Claude wrote it.
- Codex support works when your home folder's path contains a space or other special characters.
- T3 Code sessions keep updating after T3 Code replaces its database log.

## 1.8.6 — 2026-12-23

### Added
- Usage limits for more than one Codex account. Pick an account on the Codex usage tab; the notch usage bar and ring follow the account your session is using. Accounts set up in T3 Code keep their names.

### Changed
- Mood analysis now sends prompts only when you switch it on. It stays on if you already saved a key for your selected provider, and Claude Code's key is used only if you choose it.
- Provider addresses must use https, except for servers on this Mac.

### Fixed
- Claude sessions in T3 Code no longer show a second mascot.
- Clicking a usage bar opens that provider's usage instead of another one's.
- Codex session and weekly limits are no longer mixed up, and usage follows a custom Codex home folder.
- Claude Code's locally saved usage appears only for the default account.
- Files on the shelf stay there when their drive is disconnected, and saved tasks that can't be read are backed up.

## 1.8.4 — 2026-12-22

### Changed
- Approval cards show everything a request includes: the text an edit removes and adds, extra options, and Codex's actual command alongside its summary. Hidden or text-reversing characters are spelled out.
- A new approval card ignores Allow for a moment, so a click or shortcut meant for something else can't approve it. Deny always works right away.
- Links to files on your Mac are shown in Finder instead of being opened, and links other than web pages are blocked.

### Fixed
- An answer now goes only to the request on screen, and Escape no longer cancels a request you can't see.
- Approval cards stay up when a subagent or another tool finishes, and go away when the agent stops waiting.
- Mochi no longer plays the finished sound each time a subagent finishes.
- Mochi leaves Claude and Codex settings files alone when it can't read them, and keeps Codex's config valid however its features are written. If it can't edit the file safely, Settings tells you what to add.
- Turning Mochi off for Claude also removes its status line.
- File links are labeled with the file they actually point to.
- Calendar's Join button only opens secure meeting links.

## 1.8.3 — 2026-12-19

### Fixed
- Turning volume all the way down with the volume keys now mutes audio instead of leaving it faintly audible, and turning it back up unmutes automatically.

## 1.8.2 — 2026-12-19

### Changed
- Files now has its own tab beside Home and Calendar, and Tasks moved to a button in the top-right corner of the panel.

## 1.8.1 — 2026-12-17

### Fixed
- The app icon now fills its full shape on macOS 26 instead of appearing shrunk inside a grey frame.

## 1.8.0 — 2026-12-17

### Added
- Mochi builds are now signed with Developer ID and notarized by Apple for macOS Gatekeeper verification.
- Website (`trymochi.org`), Privacy Policy, License (`GPL-3.0-only`), and Third-Party Notices links in **Settings → About**.
- DMG drag-to-Applications installer (`Mochi-v1.8.0-arm64.dmg`) alongside the in-app updater archive (`Mochi-v1.8.0-arm64.zip`).

### Changed
- Temporarily disabled Google Tasks sign-in and sync ahead of public OAuth verification. Local tasks and deadlines continue working on your Mac.
- In-app update checks query `trymochi.org/api/releases` first and fall back to GitHub Releases and an existing GitHub CLI (`gh`) login when rate-limited.

## 1.7.3 — 2026-12-16

### Fixed
- Mochi no longer quits unexpectedly on macOS 15 when an agent session ends.

## 1.7.2 — 2026-12-16

### Changed
- Mochi uses much less CPU and energy while it sits in the notch. Idle mascots bob for a minute and then rest, and their gentle motion uses fewer frames. Working mascots move as before.
- The music waveform and spinners stop animating while your display sleeps or the notch is hidden.
- Mochi no longer wakes up for every click and scroll on your Mac. It listens for clicks outside the notch only while the panel is open.
- Background checks pause while your Mac or display sleeps, run less often when nothing is happening, and usage refreshes as soon as you wake your Mac.

### Fixed
- Sessions end as soon as their agent process quits, instead of after a delay.

## 1.7.1 — 2026-12-15

### Fixed
- After you answer an approval in the notch, the panel opens to its full height instead of stopping halfway.

## 1.7.0 — 2026-12-15

### Added
- Apple Music works like Spotify in the notch: artwork, playback controls, shuffle and repeat, seeking and synced lyrics. Mochi follows whichever player is playing.
- Settings → Music has separate Spotify and Apple Music toggles, so you can turn either one off without affecting the other.

## 1.6.0 — 2026-12-15

### Changed
- Mochi now displays three-part versions and checks one release channel. The beta toggle has been removed.

## 1.5.0-beta.8 — 2026-12-15

### Fixed
- Opening Gemini usage and hovering over the seven-day chart stays responsive as history fills up. Hover still shows the original readings.
- Shifting reset estimates at 0% usage no longer split the chart into separate lines or fill history with duplicate readings.

## 1.5.0-beta.7 — 2026-12-11

### Added
- Calendar gives a light haptic tap when changing months, choosing a date, or jumping to Today with Haptic Feedback enabled.

### Fixed
- Calendar arrows flank the month and year. The Today button below the grid jumps back to the current date.
- Month navigation updates the selected day and its agenda. Choosing a date resets the agenda scroll position.
- Six-week months fit at smaller panel sizes, and VoiceOver announces full dates and the selected day.

## 1.5.0-beta.6 — 2026-12-10

### Fixed
- Claude usage keeps updating when Claude Code isn't running in a terminal, instead of freezing on old numbers.
- Clicks on the open notch stay in Mochi on macOS 26, instead of reaching the app behind it.

## 1.5.0-beta.5 — 2026-12-10

### Changed
- On macOS 26, the notch panel uses Liquid Glass shaped to the notch, with its edge highlight and darkening built into the glass. The header buttons and tab switcher are glass controls too. Reduce Transparency keeps the solid look.

## 1.5.0-beta.4 — 2026-12-10

### Changed
- Open the File Shelf from the Files button on the right side of the notch. Command-2 and dragging files onto the notch still open the shelf.
- Removed the CPU and memory panel.

## 1.5.0-beta.3 — 2026-12-10

### Added
- Settings open in their own window, with a sidebar of pages and standard Mac switches, sliders and menus. It follows light and dark mode.

### Fixed
- Codex approvals are recognized correctly after Codex rewrites its session file, instead of using a stale result.
- Avoided a crash on macOS 15 when some background services shut down.

## 1.5.0-beta.2 — 2026-12-10

### Fixed
- Winter renders on a fresh launch when its image is bundled outside the asset catalog, instead of appearing blank.

## 1.5.0-beta.1 — 2026-12-10

### Added
- Gemini quota dashboard with remaining limits, selectable 5-hour/weekly history, and last-updated status. Seven-day history is collected locally while Mochi runs.
- Battery and charging indicators, usage-limit and daily-budget alerts, keyboard shortcuts for approvals and sessions, an oldest-first approval queue, and the Winter island scene.

### Fixed
- Gemini chart hover details stay inside the chart without shifting the panel layout.

## 1.4.0-beta.2 — 2026-12-08

### Fixed
- Installed version labels include the full beta name, and update comparisons recognize later betas of the same version.
- New local tasks default to 11:59 PM in the local time zone.
- Installation failures appear in an alert instead of being hidden above release notes. Renamed app bundles in Applications can update, and unwritable folders get an actionable error.

## 1.4.0-beta.1 — 2026-12-08

### Added
- Tasks tab with editable date/time deadlines, optional unscheduled tasks, and urgency colors based on time remaining.
- Optional read-only Google Tasks imports with a bundled sign-in client. This beta requires the Google account to be on Mochi's test-user list.
- Completion history with a checkmark to reopen completed tasks.

### Fixed
- Google refreshes preserve local deadlines, completions, reopened tasks, and dismissals.
- Imported Google dates stay on the correct local calendar day, with a configurable time instead of a midnight cutoff.

## 1.3.0-beta.1 — 2026-12-08

### Added
- Independent mascot selectors for Codex, Claude, and Antigravity/Gemini.
- Custom Codex pet imports with previews, local copies, and recoverable removal.
- Ember for Claude and Spark for Antigravity/Gemini, alongside the existing provider-specific mascots.

### Fixed
- Imported pets have extra headroom in the notch so ears and animation poses fit without clipping.
- Pet animations respect Reduce Motion and pause when the display is asleep or the panel is occluded.

## 1.2.0-beta.2 — 2026-12-07

### Added
- Live session tracking for T3 Code threads across Antigravity, Codex, and Claude, including thread titles, prompts, tool activity, replies, waiting state, and click-to-focus.

### Fixed
- Antigravity usage bars and the collapsed quota ring now sync from `agy usage` even when sessions run via T3 Code without the CLI status line.

## 1.2.0-beta.1 — 2026-12-04

### Added
- Optional first-run setup for providers, Spotify, and volume/brightness permissions; reopen it from Settings.
- Provider Health with live activity, setup checks, and integration repair.
- In-app release notes, verified downloads, automatic installation, and rollback if startup fails.
- Gemini mascot support for Antigravity CLI (`agy`), including working, tool activity, quota percentages, and reset times.
- Synced lyrics in the full music player, with an expand button (or **L**) for a lyrics-only view. Lyrics come from LRCLIB and can be turned off in Settings › Music.

### Fixed
- Antigravity status-line updates reconcile the mascot with the current idle or working state.
- Session retirement offers 1, 2, 5, 10, and 15 minute options and counts from task completion, without waiting for the sleep animation.
- Codex automatic reviews pass through without a notch prompt. Manual approval controls appear only for a confirmed human reviewer; unknown routing falls back to Codex.
- Pausing in the notch immediately flattens the waveform and preserves the song position. Older Spotify reads can no longer turn the notch back to playing.
- Local development builds can reuse a signing certificate to preserve Accessibility permission across rebuilds.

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
