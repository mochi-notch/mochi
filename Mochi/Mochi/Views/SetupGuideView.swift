import SwiftUI

struct SetupGuideView: View {
    let finish: () -> Void
    @State private var step = 0
    @AppStorage(SpotifyService.integrationEnabledKey) private var musicEnabled = true
    @AppStorage(MochiPreferences.showLyricsKey) private var lyricsEnabled = true
    @ObservedObject private var spotify = SpotifyService.shared
    @ObservedObject private var interceptor = VolumeKeyInterceptor.shared
    @AppStorage(MochiPreferences.replaceVolumeHUDKey) private var replaceHUD = false
    private let titles = ["Meet Mochi", "Connect Your Agents", "Music", "Volume & Brightness", "You're Ready"]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Image(systemName: "sparkle").foregroundStyle(Color.accentColor)
                Text("Mochi").font(.headline)
                Spacer()
                Text("\(step + 1) of \(titles.count)").font(.callout).foregroundStyle(.secondary)
            }
            Text(titles[step]).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 12)
            }
            Divider()
            HStack {
                Button("Set Up Later", action: finish).buttonStyle(.borderless)
                Spacer()
                if step > 0 { Button("Back") { step -= 1 } }
                Button(step == titles.count - 1 ? "Start Using Mochi" : "Continue") {
                    if step == titles.count - 1 { finish() } else { step += 1 }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(minWidth: 600, minHeight: 620)
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0:
            Text("Your agents and music, a glance away.").font(.title3)
            Text("Mochi lives in your menu bar. Click or hover over the notch to open it, and use the gear to change settings.")
            Label("Open the panel with \(AppSettings.panelToggleShortcut.displayName)", systemImage: "keyboard")
            Text("Choose the integrations you want. Every step is optional, and you can reopen this guide from Settings.")
                .foregroundStyle(.secondary)
        case 1:
            Text("Enable the providers you use. After installing hooks, restart that agent and send a new prompt. Each provider has its own account requirements.")
            ProviderHealthView()
                .padding(16)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
                .environment(\.colorScheme, .dark)
            Text("Usage appears when your provider supplies it. Emotion Analysis is optional and can send prompt text to the provider you select; configure it separately in Settings.")
                .font(.callout).foregroundStyle(.secondary)
        case 2:
            Text("Mochi works with the Spotify desktop app on this Mac. Start a song in Spotify to see its artwork and playback controls in the notch.")
            Text("When Mochi controls Spotify, macOS may ask for Automation permission. Allow it to use the playback controls. No Spotify API key is needed.")
                .foregroundStyle(.secondary)
            Toggle("Enable Spotify Integration", isOn: $musicEnabled)
                .onChange(of: musicEnabled) { _, enabled in
                    if enabled { spotify.start() } else { spotify.stop() }
                }
            if musicEnabled {
                Button("Check Spotify Connection") { Task { await spotify.refresh() } }
                Text(spotify.track.map { "Connected · \($0.title)" } ?? "Waiting for a song. If prompted, allow Mochi under System Settings → Privacy & Security → Automation.")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Look Up Lyrics on LRCLIB", isOn: $lyricsEnabled)
                    .onChange(of: lyricsEnabled) { _, _ in LyricsService.shared.settingChanged() }
                Text("Lyrics lookups send the song title, artist, and album to LRCLIB.").font(.callout).foregroundStyle(.secondary)
            }
        case 3:
            Text("Replace the macOS volume and brightness pop-ups with an indicator inside the notch.")
            Text("This needs Accessibility permission to intercept the volume and brightness keys. Enable it below, then allow Mochi in System Settings. You can leave it off and use the rest of Mochi.")
                .foregroundStyle(.secondary)
            Toggle("Replace Volume & Brightness Pop-ups", isOn: Binding(
                get: { replaceHUD },
                set: { if $0 { interceptor.enable() } else { interceptor.disable() } }))
            if replaceHUD {
                Label(interceptor.status == .active ? "Key replacement is active" : "Accessibility permission is still needed",
                      systemImage: interceptor.status == .active ? "checkmark.circle" : "hand.raised")
                if interceptor.status != .active {
                    Button("Open Accessibility Settings") { interceptor.openAccessibilitySettings() }
                    Text("Enable the copy of Mochi in Applications. After an unsigned development build changes identity, you may need to remove and re-add it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        default:
            Label("Mochi is ready", systemImage: "checkmark.circle.fill").font(.title2)
            Text("Your notch is ready to use. Optional integrations can be finished whenever you need them.")
            Label("Agents: start a new local session after enabling hooks", systemImage: "terminal")
            Label(musicEnabled ? "Spotify: waiting for playback if no song is shown" : "Spotify: skipped", systemImage: "music.note")
            Label(replaceHUD ? (interceptor.status == .active ? "Key replacement: active" : "Key replacement: needs Accessibility") : "Key replacement: skipped", systemImage: "speaker.wave.2")
            Text("Find Provider Health in Settings if a session is missing. Reopen Setup Guide there to revisit these choices.")
                .foregroundStyle(.secondary)
        }
    }
}
