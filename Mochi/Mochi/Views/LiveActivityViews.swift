import SwiftUI

// MARK: - Closed-notch slots

/// Right wing while Claude or Codex waits on you: "Allow?" (or "Reply?") in the agent's colour.
struct ApprovalWingView: View {
    let provider: AgentProvider
    let isPermission: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
    @State private var arrivalComplete = false
    @Environment(\.allowsLoopingMotion) private var allowsLoopingMotion

    private var badge: some View {
        // Size stays 9: the wing width is a fixed constant (liveWingWidth) that "Allow?" at 10 would crowd.
        Text(isPermission ? "Allow?" : "Reply?")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.black.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(provider.accentColor))
    }

    var body: some View {
        Group {
            if allowsLoopingMotion && arrivalComplete {
                badge.modifier(ApprovalGlow(color: provider.accentColor))
            } else {
                badge.shadow(color: provider.accentColor.opacity(allowsLoopingMotion ? 0.15 : 0.35),
                             radius: allowsLoopingMotion ? 2 : 4)
            }
        }
        .scaleEffect(reduceMotion || arrived ? 1 : 0.6)
        .opacity(arrived ? 1 : 0)
        .fixedSize()
        .onAppear {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.15)) { arrived = true }
                arrivalComplete = true
            } else {
                withAnimation(MochiMotion.attention, completionCriteria: .logicallyComplete) {
                    arrived = true
                } completion: {
                    arrivalComplete = true
                }
            }
        }
        .accessibilityLabel(Text("\(provider.displayName) needs your answer"))
    }
}

/// Removing the modifier also removes the repeating animation, even mid-pulse.
private struct ApprovalGlow: ViewModifier {
    let color: Color
    @State private var glow = false

    func body(content: Content) -> some View {
        content
            .shadow(color: color.opacity(glow ? 0.55 : 0.15), radius: glow ? 6 : 2)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { glow = true }
            }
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
                    .foregroundColor(isSilent ? MochiInk.tertiary : .white)
                    .contentTransition(.symbolEffect(.replace))
                if isSilent {
                    Image(systemName: "xmark")
                        .font(.system(size: 7, weight: .black))
                        .foregroundColor(MochiAccent.warning)
                        .offset(x: 3, y: 1)
                }
            }
            Text(isSilent ? String(localized: "Off") : "\(Int((level * 100).rounded()))")
                .font(.system(size: PanelTextStyle.body.rawValue, weight: .semibold, design: .monospaced))
                .foregroundColor(isSilent ? MochiInk.tertiary : .white)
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
                Capsule().fill(isMuted ? MochiFill.secondary : MochiFill.primary)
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

struct TimerWingClock<Content: View>: View {
    @ObservedObject var timer: FocusTimer
    @ViewBuilder let content: (Date) -> Content
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    static func ticks(timer: FocusTimer, animationsPaused: Bool) -> Bool {
        timer.isRunning && !animationsPaused
    }

    var body: some View {
        if Self.ticks(timer: timer, animationsPaused: isAnimationPaused) {
            TimelineView(.periodic(from: .now, by: 1)) { context in content(context.date) }
        } else {
            content(.now)
        }
    }
}

/// Left wing for the timer: a ring that drains, or a check mark once it's done.
struct TimerWingRing: View {
    @ObservedObject var timer: FocusTimer = .shared

    var body: some View {
        TimerWingClock(timer: timer) { date in
            if timer.isShowingDone {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(MochiAccent.lavender)
            } else {
                ZStack {
                    Circle().stroke(MochiFill.primary, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: timer.fractionRemaining(at: date))
                        .stroke(timer.isPaused ? MochiInk.secondary : MochiAccent.lavender, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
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
        TimerWingClock(timer: timer) { date in
            let remaining = timer.remaining(at: date)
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
    /// Each request gets its own card (see `.id` at the call site), so this is when the request appeared.
    @State private var shownAt = Date()
    /// `.key` only once the panel has keyboard focus. An approval that opens by itself leaves
    /// focus in the terminal, so Return can't reach Allow until the pointer enters the panel.
    @Environment(\.controlActiveState) private var controlActiveState

    private var panelHasKeyFocus: Bool { controlActiveState == .key }
    @AppStorage(MochiPreferences.agentShortcutsEnabledKey) private var agentShortcutsEnabled = true

    /// The ↩ hint promises Return will answer, so it shows only when Return can reach the panel.
    nonisolated static func showsReturnHint(style: AnswerStyle, canAnswerHere: Bool, panelHasKeyFocus: Bool) -> Bool {
        style == .primary && canAnswerHere && panelHasKeyFocus
    }

    /// The option Return answers with: the primary (Allow) button, only when the hint shows.
    /// NotchPanel turns Return into `PanelKeyCommand.activate` before AppKit's default-button
    /// handling sees it, so the drop-down answers from that command rather than a keyboard shortcut.
    nonisolated static func returnKeyAnswerIndex(for question: PendingQuestion?, canAnswerHere: Bool, panelHasKeyFocus: Bool) -> Int? {
        guard let question,
              let primary = buttonOrder(for: question).first(where: { $0.style == .primary }),
              showsReturnHint(style: primary.style, canAnswerHere: canAnswerHere, panelHasKeyFocus: panelHasKeyFocus) else {
            return nil
        }
        return primary.index
    }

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
                        .foregroundColor(MochiInk.secondary)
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
                        answerButton(option.title, style: option.style, index: option.index) {
                            answer(option.index)
                        }
                    }
                }
                // Dropped down while you were typing elsewhere: the keys that answer without clicking.
                if agentShortcutsEnabled && !panelHasKeyFocus {
                    Text("⌃⌥↩ Allow · ⌃⌥⌫ Deny")
                        .foregroundColor(MochiInk.tertiary)
                        .panelFont(.caption)
                }
            } else {
                Text("Reply in \(providerName) to continue.")
                    .foregroundColor(MochiInk.secondary)
                    .panelFont(.footnote)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mochiPanelKeyCommand)) { notification in
            guard notification.object as? PanelKeyCommand == .activate,
                  let index = Self.returnKeyAnswerIndex(for: question, canAnswerHere: canAnswerHere, panelHasKeyFocus: panelHasKeyFocus) else {
                return
            }
            answer(index)
        }
    }

    private func answer(_ index: Int) {
        guard let label = question?.options[index].label,
              ApprovalCardPolicy.accepts(optionLabel: label, shownAt: shownAt) else { return }
        if PermissionRequestDecision(optionLabel: label) != .deny { HapticService.shared.playConfirm() }
        onAnswer(index)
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
        let request = question.request ?? question.question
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
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MochiFill.secondary))

            // The agent's own explanation, unless the request already says it.
            if !question.question.isEmpty, !request.contains(question.question) {
                Text(question.question)
                    .foregroundColor(MochiInk.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .panelFont(.footnote)
            }
        }
    }

    private func requestText(_ text: String) -> some View {
        Text(text)
            .panelFont(.body, weight: .medium, design: .monospaced)
            .foregroundColor(MochiInk.primary)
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
                .foregroundColor(MochiInk.secondary)
                .panelFont(.caption, weight: .semibold)
            ForEach(scope.rules, id: \.self) { rule in
                Text(rule)
                    .panelFont(.footnote, weight: .medium, design: .monospaced)
                    .foregroundColor(MochiInk.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(scope.destination)
                .foregroundColor(MochiInk.secondary)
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
            // Return is handled by the .activate panel command above, not a keyboard shortcut.
            answerButtonBody(title, style: style, index: index, action: action)
                .accessibilityHint(panelHasKeyFocus ? "Press Return" : "")
        } else {
            answerButtonBody(title, style: style, index: index, action: action)
        }
    }

    private func answerButtonBody(_ title: String, style: AnswerStyle, index: Int, action: @escaping () -> Void) -> some View {
        let isHovered = hoveredIndex == index
        let showsReturnHint = Self.showsReturnHint(style: style, canAnswerHere: canAnswerHere, panelHasKeyFocus: panelHasKeyFocus)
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
                .foregroundColor(MochiInk.primary)
                .panelFont(.headline, weight: .semibold)
            Spacer()
            TimerWingText(timer: timer)
            if timer.isActive {
                Button { timer.isPaused ? timer.resume() : timer.pause() } label: {
                    Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                        .foregroundColor(.white)
                        .panelIcon(size: 10, weight: .bold)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(MochiFill.primary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(timer.isPaused ? "Resume timer" : "Pause timer")
            }
            Button { timer.cancel() } label: {
                Image(systemName: "xmark")
                    .foregroundColor(MochiInk.secondary)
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

/// "1 of 3" above the approval card, with arrows to look at the others waiting.
struct ApprovalQueueStepper: View {
    let position: ApprovalQueuePosition
    let onStep: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("\(position.index + 1) of \(position.count) waiting")
                .foregroundColor(MochiInk.secondary)
                .panelFont(.footnote, weight: .medium)
                .monospacedDigit()
            Spacer()
            stepButton("chevron.left", offset: -1, label: "Previous approval")
            stepButton("chevron.right", offset: 1, label: "Next approval")
        }
        .accessibilityElement(children: .contain)
    }

    private func stepButton(_ symbol: String, offset: Int, label: LocalizedStringKey) -> some View {
        Button { onStep(offset) } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(MochiInk.primary)
                .frame(width: 22, height: 18)
                .background(Capsule().fill(MochiFill.primary))
                .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(Text(label))
    }
}

/// A small count on the closed notch's mascot when more than one approval is waiting.
struct ApprovalCountBadge: View {
    let count: Int
    let provider: AgentProvider

    var body: some View {
        Text("\(count)")
            .font(.system(size: 8, weight: .bold))
            .monospacedDigit()
            .foregroundColor(.black.opacity(0.85))
            .padding(.horizontal, 3.5)
            .frame(minWidth: 12, minHeight: 12)
            .background(Capsule().fill(provider.accentColor))
            .fixedSize()
            .accessibilityLabel(Text("\(count) approvals waiting"))
    }
}

/// Left wing for a budget alert: a gauge in the provider's colour and "Claude 82%".
struct BudgetWingLabel: View {
    let alert: BudgetAlert?

    private var tint: Color {
        guard let alert else { return .white }
        if case .spend = alert.kind { return MochiAccent.warning }
        return alert.isUrgent ? MochiAccent.warning : (alert.provider?.accentColor ?? .white)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: alert.map { if case .spend = $0.kind { "dollarsign.circle.fill" } else { "gauge.with.dots.needle.67percent" } } ?? "gauge")
                .foregroundStyle(tint)
            Text(alert?.title ?? "")
                .lineLimit(1)
                .fixedSize()
                .monospacedDigit()
        }
        .font(.system(size: PanelTextStyle.headline.rawValue, weight: .semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Right wing for a budget alert: when the window resets, or today's spend against the budget.
struct BudgetWingDetail: View {
    let alert: BudgetAlert?

    var body: some View {
        Text(alert?.detail ?? "")
            .font(.system(size: PanelTextStyle.body.rawValue, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(MochiInk.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Left wing for the battery: a bolt or battery glyph and what just happened.
struct BatteryWingLabel: View {
    let event: BatteryEvent?
    let reduceMotion: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .symbolEffect(.bounce, options: .nonRepeating, isActive: !reduceMotion)
            Text(event?.title ?? "")
                .lineLimit(1)
                .fixedSize()
        }
        .font(.system(size: PanelTextStyle.headline.rawValue, weight: .semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch event {
        case .pluggedIn, .charged: "bolt.fill"
        case .unplugged: "powerplug"
        case .low: "battery.25percent"
        case nil: "battery.100percent"
        }
    }

    private var tint: Color {
        switch event {
        case .pluggedIn, .charged: MochiAccent.mint
        case .low: MochiAccent.warning
        case .unplugged, nil: .white
        }
    }
}

/// Right wing for the battery: a small battery that fills to the charge, and the percentage.
struct BatteryWingLevel: View {
    let event: BatteryEvent?
    let percent: Int

    private var fill: CGFloat { CGFloat(max(0, min(100, percent))) / 100 }

    private var tint: Color {
        switch event {
        case .pluggedIn, .charged: MochiAccent.mint
        case .low: MochiAccent.warning
        case .unplugged, nil: .white
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).stroke(MochiInk.secondary, lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(tint)
                        .padding(2)
                        .frame(width: max(5, 24 * fill))
                        .animation(MochiMotion.quick, value: fill)
                }
                .frame(width: 24, height: 11)
                RoundedRectangle(cornerRadius: 1).fill(MochiInk.secondary).frame(width: 2, height: 4)
            }
            Text("\(percent)%")
                .font(.system(size: PanelTextStyle.body.rawValue, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(MochiInk.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue("\(percent) percent")
    }
}
