import SwiftUI

// MARK: - Closed-notch slots

/// Right wing while Claude or Codex waits on you: "Allow?" (or "Reply?") in the agent's colour.
struct ApprovalWingView: View {
    let provider: AgentProvider
    let isPermission: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @State private var glow = false

    /// Reduce Motion gets a static glow that still reads as "needs you".
    private var glowOpacity: Double { reduceMotion ? 0.35 : (glow ? 0.55 : 0.15) }
    private var glowRadius: CGFloat { reduceMotion ? 4 : (glow ? 6 : 2) }

    var body: some View {
        // Size stays 9: the wing width is a fixed constant (liveWingWidth) that "Allow?" at 10 would crowd.
        Text(isPermission ? "Allow?" : "Reply?")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.black.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(provider.accentColor))
            .shadow(color: provider.accentColor.opacity(glowOpacity), radius: glowRadius)
            .scaleEffect(reduceMotion || arrived ? 1 : 0.6)
            .opacity(arrived ? 1 : 0)
            .fixedSize()
            .onAppear {
                if reduceMotion {
                    withAnimation(.easeOut(duration: 0.15)) { arrived = true }
                } else {
                    withAnimation(MochiMotion.attention, completionCriteria: .logicallyComplete) {
                        arrived = true
                    } completion: {
                        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
                    }
                }
            }
            .accessibilityLabel(Text("\(provider.displayName) needs your answer"))
    }
}

/// Left wing for the volume: a speaker and the level as a number ("Off" when muted).
struct VolumeWingIcon: View {
    let level: Float
    let isMuted: Bool

    private var isSilent: Bool { isMuted || level <= 0.001 }

    var body: some View {
        HStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: isSilent ? "speaker.fill" : (level < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(isSilent ? .white.opacity(0.45) : .white)
                    .contentTransition(.symbolEffect(.replace))
                if isSilent {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .black))
                        .foregroundColor(MochiAccent.warning)
                        .offset(x: 3, y: 1)
                }
            }
            Text(isSilent ? String(localized: "Off") : "\(Int((level * 100).rounded()))")
                .font(.system(size: PanelTextStyle.body.rawValue, weight: .semibold))
                .foregroundColor(isSilent ? .white.opacity(0.45) : .white)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
        }
        .animation(MochiMotion.quick, value: level)
        .accessibilityLabel(Text(isSilent ? "Volume off" : "Volume \(Int((level * 100).rounded())) percent"))
    }
}

/// Right wing for the volume: the level bar, empty when muted.
struct VolumeWingBar: View {
    let level: Float
    let isMuted: Bool

    private var fill: CGFloat { isMuted ? 0 : CGFloat(max(0, min(1, level))) }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(isMuted ? 0.12 : 0.2))
                if fill > 0 {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(7, geometry.size.width * fill))
                }
            }
            .animation(MochiMotion.quick, value: fill)
        }
        .frame(height: 7)
        .accessibilityHidden(true)
    }
}

/// Left wing for the timer: a ring that drains, or a check mark once it's done.
struct TimerWingRing: View {
    @ObservedObject var timer: FocusTimer = .shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if timer.isShowingDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MochiAccent.lavender)
            } else {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: timer.fractionRemaining(at: context.date))
                        .stroke(timer.isPaused ? Color.white.opacity(0.5) : MochiAccent.lavender, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 14, height: 14)
            }
        }
        .accessibilityHidden(true)
    }
}

struct TimerWingText: View {
    @ObservedObject var timer: FocusTimer = .shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = timer.remaining(at: context.date)
            Text(timer.isShowingDone ? String(localized: "Done") : FocusTimer.format(remaining))
                .font(.system(size: PanelTextStyle.footnote.rawValue, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(timer.isShowingDone ? MochiAccent.lavender : (remaining < 60 ? MochiAccent.peach : .white))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

// MARK: - Approval drop-down

/// What the panel shows when Claude or Codex asks for permission: the request and the answers,
/// in the agent's own colour (Claude orange, Codex blue).
struct ApprovalPeekView: View {
    let session: SessionData
    let canAnswerHere: Bool
    let onAnswer: (Int) -> Void
    let onOpenFeed: () -> Void

    @State private var hoveredIndex: Int?

    private var question: PendingQuestion? { session.pendingQuestions.first }
    private var tint: Color { session.provider.accentColor }
    private var providerName: String { session.provider == .codex ? "Codex" : session.provider.displayName }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text("\(providerName) needs approval")
                    .foregroundColor(.white)
                    .panelFont(.title, weight: .semibold)
                Spacer()
                Button(action: onOpenFeed) {
                    Text("Details")
                        .foregroundColor(.white.opacity(0.55))
                        .panelFont(.footnote, weight: .medium)
                }
                .buttonStyle(.pressable)
            }

            if let question {
                requestSection(for: question)
            }

            if canAnswerHere, let question, let scope = rememberScope(for: question) {
                rememberSection(scope)
            }

            if canAnswerHere, let question {
                HStack(spacing: 8) {
                    ForEach(Self.buttonOrder(for: question), id: \.index) { option in
                        answerButton(option.title, style: option.style, index: option.index) { onAnswer(option.index) }
                    }
                }
            } else {
                Text("Reply in \(providerName) to continue.")
                    .foregroundColor(.white.opacity(0.55))
                    .panelFont(.footnote)
            }
        }
    }

    // MARK: What's being approved

    private var context: PendingQuestionResponseContext? { session.pendingQuestionResponseContext }

    /// Long requests scroll inside a fixed box; short ones show at their natural size.
    static let longRequestLineCount = 6
    static let requestBoxMaxHeight: CGFloat = 150

    nonisolated static func isLong(_ text: String) -> Bool {
        let wrappedLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, ($1.count + 55) / 56) }
        return wrappedLines > longRequestLineCount
    }

    @ViewBuilder
    private func requestSection(for question: PendingQuestion) -> some View {
        let request = ApprovalDetails.requestText(toolInput: context?.toolInput, fallback: question.question)
        VStack(alignment: .leading, spacing: 6) {
            if let tool = context?.tool, !tool.isEmpty {
                Text(tool)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundColor(tint)
                    .panelFont(.caption, weight: .bold)
            }
            Group {
                if Self.isLong(request) {
                    ScrollView(.vertical) {
                        requestText(request)
                    }
                    .frame(height: Self.requestBoxMaxHeight)
                } else {
                    requestText(request)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))

            // The agent's own explanation, when it differs from the exact request.
            if question.question != request, !question.question.isEmpty {
                Text(question.question)
                    .foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                    .panelFont(.footnote)
            }
        }
    }

    private func requestText(_ text: String) -> some View {
        Text(text)
            .panelFont(.body, weight: .medium, design: .monospaced)
            .foregroundColor(.white.opacity(0.92))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rememberScope(for question: PendingQuestion) -> ApprovalDetails.RememberScope? {
        guard question.options.contains(where: { PermissionRequestDecision(optionLabel: $0.label) == .allowAndRemember }) else {
            return nil
        }
        return ApprovalDetails.rememberScope(from: context?.permissionSuggestions)
    }

    private func rememberSection(_ scope: ApprovalDetails.RememberScope) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("“Always allow” saves")
                .foregroundColor(.white.opacity(0.55))
                .panelFont(.caption, weight: .semibold)
            ForEach(scope.rules, id: \.self) { rule in
                Text(rule)
                    .panelFont(.footnote, weight: .medium, design: .monospaced)
                    .foregroundColor(.white.opacity(0.9))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(scope.destination)
                .foregroundColor(.white.opacity(0.5))
                .panelFont(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }

    @ViewBuilder
    private func answerButton(_ title: String, style: AnswerStyle, index: Int, action: @escaping () -> Void) -> some View {
        if style == .primary {
            answerButtonBody(title, style: style, index: index, action: action)
                .keyboardShortcut(.defaultAction)
                .accessibilityHint("Press Return")
        } else {
            answerButtonBody(title, style: style, index: index, action: action)
        }
    }

    private func answerButtonBody(_ title: String, style: AnswerStyle, index: Int, action: @escaping () -> Void) -> some View {
        let isHovered = hoveredIndex == index
        let showsReturnHint = style == .primary && canAnswerHere
        return Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .lineLimit(1)
                if showsReturnHint {
                    Text("↩")
                        .panelFont(.caption, weight: .semibold)
                        .opacity(0.55)
                }
            }
            .foregroundColor(style == .primary ? .black.opacity(0.85) : .white)
            .panelFont(.headline, weight: .semibold)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(style == .primary
                          ? tint
                          : Color.white.opacity((style == .secondary ? 0.12 : 0.08) + (isHovered ? 0.04 : 0)))
                    .brightness(style == .primary && isHovered ? 0.04 : 0)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(style == .secondary ? tint.opacity(0.6) : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .onHover { hovering in
            if hovering {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
        .animation(MochiMotion.quick, value: isHovered)
    }

    enum AnswerStyle { case primary, secondary, plain }

    struct AnswerOption {
        let index: Int
        let title: String
        let style: AnswerStyle
    }

    /// Deny on the left, Allow (filled) on the right, "Always allow" between them when offered.
    nonisolated static func buttonOrder(for question: PendingQuestion) -> [AnswerOption] {
        var deny: AnswerOption?
        var always: AnswerOption?
        var allow: AnswerOption?
        var others: [AnswerOption] = []
        for (index, option) in question.options.enumerated() {
            switch PermissionRequestDecision(optionLabel: option.label) {
            case .deny: deny = AnswerOption(index: index, title: String(localized: "Deny"), style: .plain)
            case .allowAndRemember: always = AnswerOption(index: index, title: String(localized: "Always allow"), style: .secondary)
            case .allowOnce: allow = AnswerOption(index: index, title: String(localized: "Allow"), style: .primary)
            case nil: others.append(AnswerOption(index: index, title: option.label, style: .plain))
            }
        }
        return [deny, always, allow].compactMap { $0 } + others
    }
}

// MARK: - Timer controls

/// Home row for a running timer: ring, time left, pause and stop.
struct HomeTimerRow: View {
    @ObservedObject var timer: FocusTimer = .shared

    var body: some View {
        HStack(spacing: 10) {
            TimerWingRing(timer: timer)
            Text(timer.isShowingDone ? String(localized: "Timer done") : (timer.isPaused ? String(localized: "Timer paused") : String(localized: "Timer")))
                .foregroundColor(.white.opacity(0.95))
                .panelFont(.headline, weight: .semibold)
            Spacer()
            TimerWingText(timer: timer)
            if timer.isActive {
                Button { timer.isPaused ? timer.resume() : timer.pause() } label: {
                    Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        .foregroundColor(.white)
                        .panelIcon(size: 10, weight: .bold)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(timer.isPaused ? "Resume timer" : "Pause timer")
            }
            Button { timer.cancel() } label: {
                Image(systemName: "xmark")
                    .foregroundColor(.white.opacity(0.6))
                    .panelIcon(size: 10, weight: .bold)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(timer.isShowingDone ? "Dismiss" : "Stop timer")
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
    }
}
