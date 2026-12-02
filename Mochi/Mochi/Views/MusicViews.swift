import SwiftUI

enum PanelTab: String, CaseIterable {
    case home
    case files
    case calendar
    /// CPU and memory. Opened from the chip button on the right, so not in the left switcher.
    case system

    /// The tabs in the left-hand switcher.
    static let switcherTabs: [PanelTab] = [.home, .files, .calendar]

    var symbol: String {
        switch self {
        case .home: "house"
        case .files: "tray.and.arrow.down"
        case .calendar: "calendar"
        case .system: "cpu"
        }
    }

    var label: String {
        switch self {
        case .home: String(localized: "Home")
        case .files: String(localized: "Files")
        case .calendar: String(localized: "Calendar")
        case .system: String(localized: "System")
        }
    }
}

// MARK: - Tab switcher

/// Home | Files | Calendar pill in the panel header. Resting the pointer on a tab switches to it,
/// so there's nothing to click; skimming across on the way elsewhere does nothing.
struct PanelTabSwitcher: View {
    @Binding var selection: PanelTab
    @Environment(\.panelScale) private var panelScale
    @Namespace private var highlight
    @State private var hoverTask: Task<Void, Never>?

    /// How long the pointer has to rest on a tab before it switches.
    nonisolated static let hoverDwell: Duration = .milliseconds(90)
    static let switchAnimation: Animation = .spring(response: 0.26, dampingFraction: 0.82)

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
                        .foregroundColor(selection == tab ? .white : .white.opacity(0.5))
                        .frame(width: size, height: size - 4)
                        .background {
                            if selection == tab {
                                Capsule()
                                    .fill(Color.white.opacity(0.16))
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
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .onDisappear { hoverTask?.cancel() }
    }

    private func select(_ tab: PanelTab) {
        guard selection != tab else { return }
        withAnimation(Self.switchAnimation) { selection = tab }
    }
}

// MARK: - Waveform

/// Pastel waveform bars that dance while music plays and rest as dots when paused.
/// The motion is generated (macOS doesn't let apps hear other apps' audio without
/// screen-recording permission), and the colours follow the album art.
struct WaveformView: View {
    let isPlaying: Bool
    var barCount: Int = 7
    var palette: WaveformPalette = .fallback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            GeometryReader { geometry in
                let barWidth = geometry.size.width / (CGFloat(barCount) * 2.0 - 1)
                HStack(alignment: .center, spacing: barWidth) {
                    ForEach(0..<barCount, id: \.self) { index in
                        Capsule()
                            .fill(palette.color(at: barCount > 1 ? Double(index) / Double(barCount - 1) : 0))
                            .frame(
                                width: barWidth,
                                height: max(barWidth, geometry.size.height * level(index, time: time))
                            )
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .animation(.easeOut(duration: 0.25), value: isPlaying)
        .accessibilityHidden(true)
    }

    private func level(_ index: Int, time: Double) -> CGFloat {
        guard isPlaying, !reduceMotion else { return 0 }
        let position = barCount > 1 ? Double(index) / Double(barCount - 1) : 0.5
        // Taller in the middle, like the reference waveform.
        let envelope = 0.45 + 0.55 * sin(position * .pi)
        let seed = Double(index) * 1.618
        let wobble = 0.5 + 0.5 * sin(time * (5.1 + seed.truncatingRemainder(dividingBy: 2.3)) + seed * 3.1)
        let shimmer = 0.5 + 0.5 * sin(time * (8.7 + seed.truncatingRemainder(dividingBy: 3.7)) + seed)
        let beat = pow(0.5 + 0.5 * sin(time * 2 * .pi * 2.0), 4) // ~120 bpm pulse
        let value = envelope * (0.1 + 0.55 * wobble * wobble + 0.2 * shimmer + 0.3 * beat)
        return CGFloat(min(1, max(0.08, value)))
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

/// Compact now-playing card: cover on the left; title, artist, progress and controls on the right.
struct MusicPanelView: View {
    @ObservedObject var spotify: SpotifyService = .shared

    static let artworkSize: CGFloat = 112
    static let spotifyGreen = Color(red: 0.12, green: 0.84, blue: 0.38)

    var body: some View {
        Group {
            if let track = spotify.track {
                player(for: track)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 6)
    }

    private func player(for track: SpotifyTrack) -> some View {
        HStack(alignment: .center, spacing: 16) {
            artwork

            VStack(alignment: .leading, spacing: 0) {
                Text(track.title)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .panelFont(size: 15, weight: .bold)
                Text(track.artist)
                    .foregroundColor(spotify.palette.start.opacity(0.85))
                    .lineLimit(1)
                    .panelFont(size: 13, weight: .medium)
                    .padding(.top, 2)

                progress(for: track)
                    .padding(.top, 12)

                controls
                    .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.08))
            if let image = spotify.artwork {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .foregroundColor(spotify.palette.start)
                    .panelIcon(size: 28, weight: .semibold)
            }
        }
        .frame(width: Self.artworkSize, height: Self.artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            // Small Spotify badge, like the system media widget.
            Image(systemName: "waveform")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.black)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.spotifyGreen))
                .offset(x: 5, y: 5)
        }
        .contentShape(Rectangle())
        .onTapGesture { spotify.openSpotify() }
        .help("Open Spotify")
    }

    private func progress(for track: SpotifyTrack) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let position = spotify.currentPosition(at: context.date)
            let fraction = track.durationSeconds > 0 ? position / track.durationSeconds : 0
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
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
                .panelFont(size: 11, weight: .medium)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            toggleButton("shuffle", isOn: spotify.isShuffling, action: spotify.toggleShuffle)
            Spacer()
            controlButton("backward.fill", size: 17) { spotify.previousTrack() }
            Spacer()
            controlButton(spotify.isPlaying ? "pause.fill" : "play.fill", size: 24) { spotify.togglePlayPause() }
            Spacer()
            controlButton("forward.fill", size: 17) { spotify.nextTrack() }
            Spacer()
            toggleButton("repeat", isOn: spotify.isRepeating, action: spotify.toggleRepeat)
        }
    }

    private var emptyState: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .frame(width: Self.artworkSize, height: Self.artworkSize)
                .overlay {
                    WaveformView(isPlaying: false, barCount: 7)
                        .frame(width: 56, height: 14)
                }
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing playing")
                    .foregroundColor(TerminalColors.primaryText)
                    .panelFont(size: 15, weight: .bold)
                Text("Play something in Spotify and it shows up here.")
                    .foregroundColor(TerminalColors.secondaryText)
                    .panelFont(size: 12)
                Button(action: spotify.openSpotify) {
                    Text("Open Spotify")
                        .foregroundColor(.black)
                        .panelFont(size: 12, weight: .semibold)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Self.spotifyGreen))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func controlButton(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(.white.opacity(0.92))
                .panelIcon(size: size, weight: .semibold)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggleButton(_ symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundColor(isOn ? Self.spotifyGreen : .white.opacity(0.45))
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
