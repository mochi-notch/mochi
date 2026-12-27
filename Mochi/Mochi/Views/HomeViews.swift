import SwiftUI

/// Sizes for the Home tab, in unscaled points, so the panel can be exactly as tall as what it shows.
nonisolated enum HomeLayout {
    static let sessionRowHeight: CGFloat = 36
    static let maxVisibleSessions = 3
    static let emptyStateHeight: CGFloat = 40
    static let usageRowHeight: CGFloat = 40
    static let musicStripHeight: CGFloat = 44
    /// Added above the strip so the cover has the same room above and below it.
    static let musicStripTopInset: CGFloat = 4
    static let fullPlayerHeight: CGFloat = 124
    /// Lyrics on their own: about five lines, the sung one in the middle.
    static let lyricsHeight: CGFloat = 170
    static let sectionSpacing: CGFloat = 10
    static let topPadding: CGFloat = 8
    static let bottomPadding: CGFloat = 2

    /// The session list shows up to three rows, then scrolls.
    static func sessionListHeight(sessionCount: Int) -> CGFloat {
        CGFloat(min(max(sessionCount, 1), maxVisibleSessions)) * sessionRowHeight
    }

    /// Height of the hover view below the camera row.
    static func overviewHeight(
        forestClearance: CGFloat,
        sessionCount: Int,
        hasMusic: Bool,
        showingFullPlayer: Bool,
        showingLyrics: Bool = false
    ) -> CGFloat {
        // Lyrics only: sessions, usage and the forest step aside.
        if hasMusic && showingFullPlayer && showingLyrics {
            return forestClearance + topPadding + lyricsHeight + bottomPadding
        }
        var height = forestClearance + topPadding
        height += sessionCount == 0 ? emptyStateHeight : sessionListHeight(sessionCount: sessionCount)
        height += sectionSpacing + usageRowHeight
        if hasMusic {
            height += sectionSpacing + 1 + sectionSpacing
            height += showingFullPlayer ? fullPlayerHeight : musicStripHeight + musicStripTopInset
        }
        return height + bottomPadding
    }
}

/// One agent session on Home. Clicking it opens that session's feed in place.
struct HomeSessionRow: View {
    let session: SessionData
    let title: String
    let onOpen: () -> Void
    let onJump: () -> Void
    let onDismiss: () -> Void
    /// Lit like hover while the arrow keys are on this row.
    var isKeyboardHighlighted = false
    @State private var isHovered = false

    private var needsYou: Bool { !session.pendingQuestions.isEmpty }
    private var workingColor: Color { session.provider.accentColor }

    private var dotColor: Color {
        if needsYou { return MochiAccent.warning }
        if session.isProcessing { return workingColor }
        return MochiInk.tertiary
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title)
                            .foregroundColor(MochiInk.primary)
                            .lineLimit(1)
                            .panelFont(.headline, weight: .semibold)
                            .layoutPriority(1)
                        SessionAccountBadge(session: session)
                    }
                    if let preview = session.activityPreview {
                        Text(preview)
                            .foregroundColor(MochiInk.tertiary)
                            .lineLimit(1)
                            .panelFont(.caption)
                    }
                }

                Spacer(minLength: 8)

                status

                Image(systemName: "chevron.down")
                    .foregroundColor(isHovered ? MochiInk.secondary : MochiInk.quaternary)
                    .panelIcon(size: 10, weight: .semibold)
            }
            .padding(.horizontal, 8)
            .frame(height: HomeLayout.sessionRowHeight)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isHovered || isKeyboardHighlighted ? MochiFill.tertiary : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Show Activity", action: onOpen)
            Button("Jump to Terminal", action: onJump)
            Divider()
            Button("Remove Session", action: onDismiss)
        }
        .accessibilityHint(Text("Shows this session's activity"))
    }

    @ViewBuilder
    private var status: some View {
        if needsYou {
            Text("needs you")
                .foregroundColor(MochiAccent.warning)
                .panelFont(.footnote, weight: .semibold)
        } else if session.isProcessing {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(Self.elapsed(from: session.promptSubmitTime ?? session.lastActivity, to: context.date))
                    .foregroundColor(workingColor)
                    .monospacedDigit()
                    .panelFont(.body, weight: .semibold)
            }
        } else {
            Text("idle")
                .foregroundColor(MochiInk.tertiary)
                .panelFont(.footnote)
        }
    }

    nonisolated static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Slim now-playing row at the bottom of Home. Tap it for the full player.
struct MusicStripView: View {
    @ObservedObject var music: MusicService = .shared
    let onExpand: () -> Void

    var body: some View {
        if let track = music.track {
            HStack(spacing: 12) {
                Button(action: onExpand) {
                    HStack(spacing: 12) {
                        cover
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(track.title)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                    .panelFont(.headline, weight: .bold)
                                Text(track.artist)
                                    .foregroundColor(music.palette.start.opacity(0.9))
                                    .lineLimit(1)
                                    .panelFont(.body, weight: .medium)
                                WaveformView(isPlaying: music.isPlaying, barCount: 4, palette: music.palette)
                                    .frame(width: 16, height: 12)
                                    // Centred on the capital letters beside it, not standing on their baseline.
                                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                            }
                            progress(for: track)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show the full player")

                Button(action: music.previousTrack) {
                    Image(systemName: "backward.fill")
                        .foregroundColor(.white)
                        .panelIcon(size: 13, weight: .semibold)
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous track")

                Button(action: music.togglePlayPause) {
                    Image(systemName: music.isPlaying ? "pause.fill" : "play.fill")
                        .foregroundColor(.white)
                        .panelIcon(size: 15, weight: .bold)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(music.isPlaying ? "Pause" : "Play")

                Button(action: music.nextTrack) {
                    Image(systemName: "forward.fill")
                        .foregroundColor(.white)
                        .panelIcon(size: 13, weight: .semibold)
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next track")
            }
            .background(ScrollSwipeCatcher(axis: .horizontal) { swipe in
                switch swipe {
                case .left: music.nextTrack()
                case .right: music.previousTrack()
                case .up, .down: break
                }
            })
        }
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(MochiFill.secondary)
            if let image = music.artwork {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .foregroundColor(music.palette.start)
                    .panelIcon(size: 14, weight: .semibold)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .liveActivityMorph(.albumArt)
        .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
    }

    private func progress(for track: MusicTrack) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fraction = track.durationSeconds > 0
                ? music.currentPosition(at: context.date) / track.durationSeconds
                : 0
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(MochiFill.primary)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(3, geometry.size.width * fraction))
                }
            }
            .frame(height: 3)
        }
    }
}
