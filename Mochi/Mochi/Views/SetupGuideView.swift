import SwiftUI

struct SetupGuideView: View {
    let finish: () -> Void
    @State private var step = 0
    @AppStorage(MusicSource.spotify.integrationEnabledKey) private var spotifyEnabled = true
    @AppStorage(MusicSource.appleMusic.integrationEnabledKey) private var appleMusicEnabled = true
    @AppStorage(MochiPreferences.showLyricsKey) private var lyricsEnabled = true
    @ObservedObject private var music = MusicService.shared
    @ObservedObject private var interceptor = VolumeKeyInterceptor.shared
    @AppStorage(MochiPreferences.replaceVolumeHUDKey) private var replaceHUD = false
    /// One switch for both players. It reads as on while either player is on.
    private var musicEnabled: Bool { spotifyEnabled || appleMusicEnabled }
    private var musicBinding: Binding<Bool> {
        Binding(
            get: { musicEnabled },
            set: { enabled in
                for source in MusicSource.allCases { music.setEnabled(enabled, for: source) }
                if enabled { music.start() } else { music.stop() }
            })
    }
    private var musicStatus: String {
        guard let track = music.track else {
            return String(localized: "Waiting for a song. If prompted, allow Mochi under System Settings → Privacy & Security → Automation.")
        }
        return String(localized: "Connected · \(track.source.displayName) · \(track.title)")
    }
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
            Text("Enable the providers you use. After installing hooks, restart that agent and send a new prompt. Each provider has its own account requirements. If you use T3 Code, its other providers show up on their own.")
            ProviderHealthView()
                .padding(16)
                .background(Color.black, in: RoundedRectangle(cornerRadius: 12))
                .environment(\.colorScheme, .dark)
            Text("Usage appears when your provider supplies it. Emotion Analysis is optional and can send prompt text to the provider you select; configure it separately in Settings.")
                .font(.callout).foregroundStyle(.secondary)
        case 2:
            Text("Mochi works with the Spotify and Apple Music desktop apps on this Mac. Start a song in either one to see its artwork and playback controls in the notch.")
            Text("When Mochi controls Spotify or Apple Music, macOS may ask for Automation permission. Allow it to use the playback controls. No account or API key is needed.")
                .foregroundStyle(.secondary)
            Toggle("Enable Music Integration", isOn: musicBinding)
            if musicEnabled {
                Button("Check Music Connection") { Task { await music.refresh() } }
                Text(musicStatus)
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("Look Up Lyrics on LRCLIB", isOn: $lyricsEnabled)
                    .onChange(of: lyricsEnabled) { _, _ in LyricsService.shared.settingChanged() }
                Text("Lyrics lookups send the song title, artist, album, and length to LRCLIB.").font(.callout).foregroundStyle(.secondary)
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
                    Text("Enable the copy of Mochi in Applications. If it’s already on but the keys don’t work, remove it and add it again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        default:
            Label("Mochi is ready", systemImage: "checkmark.circle.fill").font(.title2)
            Text("Your notch is ready to use. Optional integrations can be finished whenever you need them.")
            Label("Agents: start a new local session after enabling hooks", systemImage: "terminal")
            Label(musicEnabled ? "Music: waiting for playback if no song is shown" : "Music: skipped", systemImage: "music.note")
            Label(replaceHUD ? (interceptor.status == .active ? "Key replacement: active" : "Key replacement: needs Accessibility") : "Key replacement: skipped", systemImage: "speaker.wave.2")
            Text("Find Provider Health in Settings if a session is missing. Reopen Setup Guide there to revisit these choices.")
                .foregroundStyle(.secondary)
        }
    }
}
