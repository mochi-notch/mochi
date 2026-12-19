import SwiftUI

enum PanelTab: String, CaseIterable {
    case home
    case files
    case calendar
    case tasks
    /// The tabs in the left-hand switcher.
    static let switcherTabs: [PanelTab] = [.home, .calendar, .files]

    var symbol: String {
        switch self {
        case .home: "house"
        case .files: "tray.and.arrow.down"
        case .calendar: "calendar"
        case .tasks: "checklist"
        }
    }

    var label: String {
        switch self {
        case .home: String(localized: "Home")
        case .files: String(localized: "Files")
        case .calendar: String(localized: "Calendar")
        case .tasks: String(localized: "Tasks")
        }
    }
}

// MARK: - Tab switcher

/// Tab pill in the panel header. Resting the pointer on a tab switches to it,
/// so there's nothing to click; skimming across on the way elsewhere does nothing.
struct PanelTabSwitcher: View {
    @Binding var selection: PanelTab
    var availableWidth: CGFloat
    @Environment(\.panelScale) private var panelScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight
    @State private var hoverTask: Task<Void, Never>?

    /// How long the pointer has to rest on a tab before it switches.
    nonisolated static let hoverDwell: Duration = .milliseconds(90)
    static let switchAnimation: Animation = MochiMotion.standard

    static func buttonWidth(availableWidth: CGFloat, preferredWidth: CGFloat) -> CGFloat {
        let count = CGFloat(PanelTab.switcherTabs.count)
        let gapsAndPadding = (count - 1) * 2 + 4
        return min(preferredWidth, max(0, (availableWidth - gapsAndPadding) / count))
    }

    var body: some View {
        let buttonScale: CGFloat = panelScale > 1 ? 17 / 16 : 1
        let size = PanelHeaderButton.baseSize * buttonScale
        HStack(spacing: 2) {
            ForEach(PanelTab.switcherTabs, id: \.self) { tab in
                Button {
                    hoverTask?.cancel()
                    select(tab)
                } label: {
                    Image(systemName: tab.symbol)
                        .font(.system(size: 14 * buttonScale, weight: .medium))
                        .foregroundColor(selection == tab ? .white : MochiInk.secondary)
                        .frame(width: Self.buttonWidth(availableWidth: availableWidth, preferredWidth: size), height: size - 4)
                        .background {
                            if selection == tab {
                                Capsule()
                                    .fill(MochiFill.primary)
                                    .matchedGeometryEffect(id: "tab-highlight", in: highlight)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hoverTask?.cancel()
                    guard inside, selection != tab else { return }
                    hoverTask = Task { @MainActor in
                        try? await Task.sleep(for: Self.hoverDwell)
                        guard !Task.isCancelled else { return }
                        select(tab)
                    }
                }
                .help(tab.label)
                .accessibilityLabel(tab.label)
            }
        }
        .padding(2)
        .mochiGlassControl(in: Capsule(), fallback: MochiFill.secondary)
        .onDisappear { hoverTask?.cancel() }
    }

    private func select(_ tab: PanelTab) {
        guard selection != tab else { return }
        withAnimation(reduceMotion ? nil : Self.switchAnimation) { selection = tab }
    }
}

// MARK: - Waveform

/// Playback animation, not an audio spectrum. The colours follow album art.
/// Pause renders a static baseline immediately; no system audio is captured.
struct WaveformView: View {
    let isPlaying: Bool
    var barCount: Int = 7
    var palette: WaveformPalette = .fallback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    var body: some View {
        Group {
            if isPlaying && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 20, paused: isAnimationPaused)) { context in
                    bars(at: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                // Render outside the paused timeline, which can retain its last animated frame.
                bars(at: 0)
            }
        }
        .transaction { transaction in
            if !isPlaying || reduceMotion { transaction.animation = nil }
        }
        .accessibilityHidden(true)
    }

    private func bars(at time: Double) -> some View {
        GeometryReader { geometry in
            let count = max(1, barCount)
            let barWidth = geometry.size.width / (CGFloat(count) * 2 - 1)
            HStack(alignment: .center, spacing: barWidth) {
                ForEach(0..<count, id: \.self) { index in
                    Capsule()
                        .fill(palette.color(at: count > 1 ? Double(index) / Double(count - 1) : 0))
                        .frame(width: barWidth, height: WaveformLevels.height(
                            index: index, count: count, time: time, availableHeight: geometry.size.height,
                            isPlaying: isPlaying, reduceMotion: reduceMotion
                        ))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

}

/// Two soft colours the waveform fades between, picked from the album art.
nonisolated struct WaveformPalette: Equatable, Sendable {
    var start: Color
    var end: Color

    /// Peach to lavender, matching the panel accents.
    static let fallback = WaveformPalette(
        start: Color(red: 1.0, green: 0.78, blue: 0.70),
        end: Color(red: 0.76, green: 0.71, blue: 1.0)
    )

    func color(at fraction: Double) -> Color {
        let f = min(1, max(0, fraction))
        let a = NSColor(start).usingColorSpace(.deviceRGB) ?? .white
        let b = NSColor(end).usingColorSpace(.deviceRGB) ?? .white
        return Color(
            red: a.redComponent + (b.redComponent - a.redComponent) * f,
            green: a.greenComponent + (b.greenComponent - a.greenComponent) * f,
            blue: a.blueComponent + (b.blueComponent - a.blueComponent) * f
        )
    }
}

// MARK: - Music tab

/// Now-playing card: cover on the left; title, artist, progress and controls on the right.
/// When the track has lyrics they get the right half, and `isLyricsExpanded` gives them the whole card.
struct MusicPanelView: View {
    @ObservedObject var music: MusicService = .shared
    @ObservedObject var lyrics: LyricsService = .shared
    var isLyricsExpanded = false
    var onToggleLyrics: () -> Void = {}
    /// Back to the small strip. nil hides the button.
    var onCollapse: (() -> Void)?

    static let artworkSize: CGFloat = 112
    /// Smaller cover when the lyrics take half the card.
    static let compactArtworkSize: CGFloat = 52
    static let spotifyGreen = Color(red: 0.12, green: 0.84, blue: 0.38)
    static let appleMusicRed = Color(red: 0.98, green: 0.18, blue: 0.28)

    /// The brand colour of a player, used for its badge and the shuffle/repeat accent.
    static func accent(for source: MusicSource?) -> Color {
        source == .appleMusic ? appleMusicRed : spotifyGreen
    }

    private var playerAccent: Color { Self.accent(for: music.track?.source ?? music.activeSource) }

    /// The player a tap on the artwork or the empty-state button opens.
    private var playerToOpen: MusicSource {
        music.activeSource ?? music.installedSources.first ?? .spotify
    }

    private var openPlayerLabel: LocalizedStringKey {
        playerToOpen == .appleMusic ? "Open Apple Music" : "Open Spotify"
    }

    var body: some View {
        Group {
            if let track = music.track {
                // While the next song's lyrics load, keep whichever layout the last song had,
                // so neither songs with lyrics nor songs without them flash the other layout.
                if lyrics.state.hasLyrics
                    || (lyrics.state == .loading && (isLyricsExpanded || lyrics.previousTrackHadLyrics)) {
                    playerWithLyrics(for: track)
                } else {
                    player(for: track)
                        .overlay(alignment: .topTrailing) { collapseButton }
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 6)
    }

    private func player(for track: MusicTrack) -> some View {
        HStack(alignment: .center, spacing: 16) {
            artwork(size: Self.artworkSize)

            VStack(alignment: .leading, spacing: 0) {
                Text(track.title)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .panelFont(.title, weight: .bold)
                Text(track.artist)
                    .foregroundColor(music.palette.start.opacity(0.85))
                    .lineLimit(1)
                    .panelFont(.headline, weight: .medium)
                    .padding(.top, 2)

                progress(for: track)
                    .padding(.top, 12)

                controls
                    .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Player on the left, lyrics on the right. Expanded, the player slides out and the
    /// same lyrics column widens to fill the card.
    private func playerWithLyrics(for track: MusicTrack) -> some View {
        HStack(alignment: .center, spacing: 14) {
            if !isLyricsExpanded {
                compactPlayer(for: track)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .leading)))

                Rectangle()
                    .fill(MochiFill.separator)
                    .frame(width: 1)
                    .padding(.vertical, 8)
                    .transition(.opacity)
            }

            LyricsColumnView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if lyrics.state.hasLyrics {
                        LyricsToggleButton(isExpanded: isLyricsExpanded, action: onToggleLyrics)
                    }
                }
        }
    }

    private func compactPlayer(for track: MusicTrack) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                artwork(size: Self.compactArtworkSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .panelFont(.title, weight: .bold)
                    Text(track.artist)
                        .foregroundColor(music.palette.start.opacity(0.85))
                        .lineLimit(1)
                        .panelFont(.headline, weight: .medium)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                collapseButton
            }

            progress(for: track)
                .padding(.top, 8)

            controls
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private var collapseButton: some View {
        if let onCollapse {
            Button(action: onCollapse) {
                Image(systemName: "chevron.down")
                    .foregroundColor(MochiInk.secondary)
                    .panelIcon(size: 10, weight: .semibold)
                    .frame(width: 24, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back to the small player")
        }
    }

    private func artwork(size: CGFloat) -> some View {
        let radius = size >= Self.artworkSize ? 14 : 10
        return ZStack {
            RoundedRectangle(cornerRadius: CGFloat(radius), style: .continuous)
                .fill(MochiFill.secondary)
            if let image = music.artwork {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .foregroundColor(music.palette.start)
                    .panelIcon(size: size >= Self.artworkSize ? 28 : 18, weight: .semibold)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: CGFloat(radius), style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            // Small badge for the active player, like the system media widget.
            let badge: CGFloat = size >= Self.artworkSize ? 22 : 16
            Image(systemName: "waveform")
                .font(.system(size: badge * 0.45, weight: .bold))
                .foregroundColor(.black)
                .frame(width: badge, height: badge)
                .background(RoundedRectangle(cornerRadius: badge * 0.27, style: .continuous).fill(playerAccent))
                .offset(x: badge * 0.23, y: badge * 0.23)
        }
        .contentShape(Rectangle())
        .onTapGesture { music.openActivePlayer() }
        .help(openPlayerLabel)
        .liveActivityMorph(.albumArt)
    }

    private func progress(for track: MusicTrack) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = music.currentPosition(at: context.date)
            let fraction = track.durationSeconds > 0 ? position / track.durationSeconds : 0
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(MochiFill.primary)
                        Capsule()
                            .fill(Color.white)
                            .frame(width: max(6, geometry.size.width * fraction))
                    }
                }
                .frame(height: 5)
                HStack {
                    Text(Self.time(position))
                    Spacer()
                    Text(Self.time(track.durationSeconds))
                }
                .foregroundColor(TerminalColors.secondaryText)
                .monospacedDigit()
                .panelFont(.footnote, weight: .medium)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            toggleButton("shuffle", isOn: music.isShuffling, action: music.toggleShuffle)
            Spacer()
            controlButton("backward.fill", size: 17) { music.previousTrack() }
            Spacer()
            controlButton(music.isPlaying ? "pause.fill" : "play.fill", size: 24) { music.togglePlayPause() }
            Spacer()
            controlButton("forward.fill", size: 17) { music.nextTrack() }
            Spacer()
            toggleButton("repeat", isOn: music.isRepeating, action: music.toggleRepeat)
        }
    }

    private var emptyState: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(MochiFill.tertiary)
                .frame(width: Self.artworkSize, height: Self.artworkSize)
                .overlay {
                    WaveformView(isPlaying: false, barCount: 7)
                        .frame(width: 56, height: 14)
                }
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing playing")
                    .foregroundColor(TerminalColors.primaryText)
                    .panelFont(.title, weight: .bold)
                Text("Play something in Spotify or Apple Music and it shows up here.")
                    .foregroundColor(TerminalColors.secondaryText)
                    .panelFont(.body)
                Button(action: music.openActivePlayer) {
                    Text(openPlayerLabel)
                        .foregroundColor(.black)
                        .panelFont(.body, weight: .semibold)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Self.accent(for: playerToOpen)))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func controlButton(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(MochiInk.primary)
                .panelIcon(size: size, weight: .semibold)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleButton(_ symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(isOn ? playerAccent : MochiInk.tertiary)
                .panelIcon(size: 14, weight: .semibold)
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
