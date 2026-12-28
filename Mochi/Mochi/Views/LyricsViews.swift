import SwiftUI

/// When the music player shows only lyrics. Shared by NotchContentView (panel height, forest,
/// Escape) and ExpandedPanelView (what Home draws) so the two can't disagree.
nonisolated enum LyricsPresentation {
    static func isShowing(fullPlayer: Bool, lyricsRequested: Bool, hasTrack: Bool, state: LyricsState) -> Bool {
        fullPlayer && lyricsRequested && hasTrack && (state.hasLyrics || state == .loading)
    }

    /// Opening grows the panel with the panel spring; closing settles like any panel exit.
    @MainActor
    static func animation(opening: Bool, reduceMotion: Bool) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        return opening ? MochiMotion.panel : MochiMotion.panelExit
    }
}

/// The lyrics beside the player, or on their own when expanded. One view for both sizes, so
/// expanding is the same lines getting wider rather than one view swapping for another.
struct LyricsColumnView: View {
    @ObservedObject var music: MusicService = .shared
    @ObservedObject var lyrics: LyricsService = .shared
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    var body: some View {
        Group {
            switch lyrics.state {
            case .synced(let lines):
                let shouldSync = music.isPlaying && !isAnimationPaused
                SyncedLyricsView(lines: lines)
                    .task(id: shouldSync) {
                        await Self.keepPositionInSync(music: music, isAnimationPaused: isAnimationPaused)
                    }
            case .plain(let lines):
                PlainLyricsView(lines: lines)
            case .loading:
                LyricsLoadingView()
            case .instrumental:
                LyricsMessageView(symbol: "music.note", text: "Instrumental")
            case .idle, .unavailable:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The position the player's notification gave drifts over a song; reading it again every few
    /// seconds keeps the highlight on the word being sung.
    static func keepPositionInSync(
        music: MusicService,
        isAnimationPaused: Bool,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard !isAnimationPaused else { return }
        while !Task.isCancelled, music.isPlaying {
            await music.refresh()
            do {
                try await sleep(.seconds(5))
            } catch {
                return
            }
        }
    }
}

// MARK: - Synced

struct SyncedLyricsView: View {
    let lines: [LyricLine]
    @ObservedObject var music: MusicService = .shared
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    /// Highlight a line slightly before its timestamp so it lands as the line starts, not after.
    static let lead: Double = 0.25

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1, paused: !music.isPlaying || isAnimationPaused)) { context in
            let position = music.currentPosition(at: context.date)
            LyricLinesView(
                lines: lines,
                currentIndex: LRCParser.index(at: position + Self.lead, in: lines),
                isPlaying: music.isPlaying,
                onSeek: { music.seek(to: $0) }
            )
        }
    }
}

/// The lines in a column, moved so the sung line sits in the middle, fading out at the top and bottom.
struct LyricLinesView: View {
    let lines: [LyricLine]
    let currentIndex: Int?
    let isPlaying: Bool
    var onSeek: (Double) -> Void = { _ in }

    @Environment(\.panelScale) private var panelScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Measured line heights, since long lines wrap.
    @State private var heights: [Int: CGFloat] = [:]
    /// The line kept in the middle. Lags `currentIndex` only by the scroll animation.
    @State private var centeredIndex = 0
    @State private var highlightedIndex: Int?

    static let fontSize: CGFloat = 17
    static let lineSpacing: CGFloat = 8
    /// Jumps further than this (seeking, skipping back) snap instead of scrolling through every line.
    static let maxAnimatedJump = 3

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: Self.lineSpacing * panelScale) {
                ForEach(lines) { line in
                    lineView(line)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            heights[line.id] = height
                        }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: proxy.size.width)
            .offset(y: proxy.size.height / 2 - centerY(of: centeredIndex))
        }
        .mask { Self.fadeMask }
        .opacity(isPlaying ? 1 : 0.8)
        .animation(MochiMotion.standard, value: isPlaying)
        .onAppear {
            centeredIndex = currentIndex ?? 0
            highlightedIndex = currentIndex
        }
        .onChange(of: currentIndex) { oldIndex, newIndex in
            move(from: oldIndex, to: newIndex)
        }
        .onChange(of: lines) { _, _ in
            heights = [:]
            centeredIndex = currentIndex ?? 0
            highlightedIndex = currentIndex
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(currentIndex.flatMap { lines.indices.contains($0) ? lines[$0].text : nil } ?? "")
    }

    private func lineView(_ line: LyricLine) -> some View {
        Text(verbatim: line.isBreak ? "♪" : line.text)
            .panelFont(size: Self.fontSize, weight: .bold)
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .opacity(Self.opacity(distance: distance(of: line.id)))
            .contentShape(Rectangle())
            .onTapGesture { onSeek(line.time) }
    }

    private func distance(of index: Int) -> Int {
        // Before the first line nothing is sung yet, so even the middle line is dimmed.
        guard let highlightedIndex else { return abs(index - centeredIndex) + 1 }
        return abs(index - highlightedIndex)
    }

    nonisolated static func opacity(distance: Int) -> Double {
        switch distance {
        case 0: 1
        case 1: 0.45
        case 2: 0.25
        default: 0.12
        }
    }

    private func centerY(of index: Int) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        let index = min(max(index, 0), lines.count - 1)
        let fallback = Self.fontSize * 1.25 * panelScale
        let above = (0..<index).reduce(CGFloat(0)) { $0 + (heights[$1] ?? fallback) }
        return above + CGFloat(index) * Self.lineSpacing * panelScale + (heights[index] ?? fallback) / 2
    }

    private func move(from oldIndex: Int?, to newIndex: Int?) {
        let target = newIndex ?? 0
        let isLongJump = abs(target - (oldIndex ?? 0)) > Self.maxAnimatedJump
        if reduceMotion || isLongJump {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                centeredIndex = target
                highlightedIndex = newIndex
            }
        } else {
            withAnimation(MochiMotion.standard) {
                centeredIndex = target
                highlightedIndex = newIndex
            }
        }
    }

    static let fadeMask = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.28),
            .init(color: .black, location: 0.72),
            .init(color: .clear, location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
}

// MARK: - Other states

/// Lyrics without timestamps: shown whole and scrollable, nothing highlighted.
struct PlainLyricsView: View {
    let lines: [String]

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: LyricLinesView.lineSpacing) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line.isEmpty ? " " : line)
                        .panelFont(size: LyricLinesView.fontSize, weight: .bold)
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 12)
        }
        .mask { LyricLinesView.fadeMask }
        .overlay(alignment: .bottom) {
            Text("Not synced")
                .foregroundColor(MochiInk.tertiary)
                .panelFont(.caption, weight: .medium)
        }
    }
}

struct LyricsLoadingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        VStack(spacing: 10) {
            ForEach([0.55, 0.8, 0.45], id: \.self) { fraction in
                GeometryReader { proxy in
                    Capsule()
                        .fill(MochiFill.secondary)
                        .frame(width: proxy.size.width * fraction)
                        .frame(maxWidth: .infinity)
                }
                .frame(height: 12)
            }
        }
        .padding(.horizontal, 12)
        .opacity(isDim ? 0.5 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { isDim = true }
        }
        .accessibilityLabel(Text("Loading lyrics"))
    }
}

struct LyricsMessageView: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .panelIcon(size: 13, weight: .semibold)
            Text(text)
                .panelFont(.headline, weight: .semibold)
        }
        .foregroundColor(MochiInk.secondary)
    }
}

/// The expand / collapse corner button over the lyrics.
struct LyricsToggleButton: View {
    let isExpanded: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .foregroundColor(isHovered ? MochiInk.primary : MochiInk.tertiary)
                .panelIcon(size: 10, weight: .bold)
                .frame(width: 22, height: 22)
                .background(Circle().fill(isHovered ? MochiFill.primary : MochiFill.secondary))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(MochiMotion.quick, value: isHovered)
        .help(isExpanded ? Text("Back to the player (L)") : Text("Show only lyrics (L)"))
        .accessibilityLabel(isExpanded ? Text("Back to the player") : Text("Show only lyrics"))
    }
}
