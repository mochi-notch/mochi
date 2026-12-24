import SwiftUI

struct UsageBarView: View {
    let usage: QuotaPeriod?
    let hasUnlimitedCredits: Bool
    let unlimitedLabel: String
    let isUsingExtraUsage: Bool
    let isFastMode: Bool
    let isLoading: Bool
    let error: String?
    let statusMessage: String?
    let isStale: Bool
    let recoveryAction: ClaudeUsageRecoveryAction
    let label: String
    var resetLabelPrefix: String?
    var compact: Bool = false
    var isEnabled: Bool = AppSettings.isUsageEnabled
    var onConnect: (() -> Void)?
    var onRetry: (() -> Void)?
    var onOpenDetail: (() -> Void)?
    /// Bar and percentage colour for this provider (Claude orange, Codex blue).
    var tint: Color?
    /// Small provider logo shown before the reset time so the two bars are easy to tell apart.
    var logo: UsageLogo?

    @State private var isPulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        usage: QuotaPeriod?,
        hasUnlimitedCredits: Bool = false,
        unlimitedLabel: String = String(localized: "No spending cap"),
        isUsingExtraUsage: Bool = false,
        isFastMode: Bool = false,
        isLoading: Bool,
        error: String?,
        statusMessage: String?,
        isStale: Bool,
        recoveryAction: ClaudeUsageRecoveryAction,
        label: String = String(localized: "Claude Usage"),
        resetLabelPrefix: String? = nil,
        compact: Bool = false,
        isEnabled: Bool = AppSettings.isUsageEnabled,
        onConnect: (() -> Void)? = nil,
        onRetry: (() -> Void)? = nil,
        onOpenDetail: (() -> Void)? = nil,
        tint: Color? = nil,
        logo: UsageLogo? = nil
    ) {
        self.tint = tint
        self.logo = logo
        self.usage = usage
        self.hasUnlimitedCredits = hasUnlimitedCredits
        self.unlimitedLabel = unlimitedLabel
        self.isUsingExtraUsage = isUsingExtraUsage
        self.isFastMode = isFastMode
        self.isLoading = isLoading
        self.error = error
        self.statusMessage = statusMessage
        self.isStale = isStale
        self.recoveryAction = recoveryAction
        self.label = label
        self.resetLabelPrefix = resetLabelPrefix
        self.compact = compact
        self.isEnabled = isEnabled
        self.onConnect = onConnect
        self.onRetry = onRetry
        self.onOpenDetail = onOpenDetail
    }

    var showsUnlimitedCredits: Bool {
        hasUnlimitedCredits && usage == nil
    }

    var unlimitedCreditsColor: Color {
        isStale ? TerminalColors.dimmedText : TerminalColors.secondaryText
    }

    var shouldShowRecoveryButton: Bool {
        switch recoveryAction {
        case .retry, .reconnect:
            return true
        case .waitForClaudeCode, .none:
            return false
        }
    }

    var recoveryActionLabel: String {
        switch recoveryAction {
        case .retry:
            return String(localized: "Retry")
        case .reconnect:
            return String(localized: "Reconnect")
        case .waitForClaudeCode:
            return String(localized: "Open Claude Code")
        case .none:
            return ""
        }
    }

    func performRecoveryAction() {
        switch recoveryAction {
        case .retry:
            onRetry?()
        case .reconnect, .waitForClaudeCode:
            onConnect?()
        case .none:
            break
        }
    }

    private var effectivePercentage: Int {
        guard let usage, !usage.isExpired else { return 0 }
        return usage.usagePercentage
    }

    var barFillPercentage: Int {
        min(max(effectivePercentage, 0), 100)
    }

    private var usageColor: Color {
        guard usage != nil else { return TerminalColors.dimmedText }
        if isStale { return TerminalColors.dimmedText }
        if let tint { return tint }
        return TerminalColors.usageColor(forPercentUsed: effectivePercentage)
    }

    var shouldShowExtraUsageIndicator: Bool {
        usage != nil && isUsingExtraUsage && !isStale
    }

    var shouldShowFastModeIndicator: Bool {
        usage != nil && isFastMode && !isStale
    }

    var shouldShowConnectPlaceholder: Bool {
        !isEnabled
            && !hasUnlimitedCredits
            && usage == nil
            && !isLoading
            && error == nil
            && statusMessage == nil
            && !isStale
            && recoveryAction == .none
    }

    /// The last window ended and the next one starts with the next message, so there's no countdown.
    var showsWindowNotStarted: Bool {
        guard let usage, logo != nil, !isStale, statusMessage == nil else { return false }
        return usage.isExpired && usage.formattedResetTime == nil
    }

    func resetLabelText(for resetTime: String) -> String {
        if let resetLabelPrefix {
            return String(localized: "\(resetLabelPrefix) resets in \(resetTime)")
        }
        return String(localized: "Resets in \(resetTime)")
    }

    var body: some View {
        if shouldShowConnectPlaceholder {
            Button(action: { onConnect?() }) {
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield")
                        .panelFont(.caption)
                    Text("Tap to show Claude usage")
                        .panelFont(.footnote, weight: .medium)
                }
                .foregroundColor(TerminalColors.dimmedText)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.top, 3)
            .padding(.leading, 2)
            .padding(.bottom, -7)
        } else {
            connectedView
        }
    }

    private var connectedView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let logo {
                    UsageLogoView(logo: logo, color: tint ?? TerminalColors.primaryText)
                }
                if let error, usage == nil {
                    Text(error)
                        .panelFont(.footnote, weight: .medium)
                        .foregroundColor(TerminalColors.red.opacity(0.8))
                } else if showsUnlimitedCredits {
                    Text(unlimitedLabel)
                        .panelFont(.footnote, weight: .medium)
                        .foregroundColor(unlimitedCreditsColor)
                        .lineLimit(1)
                } else if let usage, let resetTime = usage.formattedResetTime {
                    HStack(alignment: .center, spacing: 4) {
                        Text(logo == nil ? resetLabelText(for: resetTime) : resetTime)
                            .panelFont(.footnote, weight: .medium)
                            .foregroundColor(TerminalColors.secondaryText)
                            .lineLimit(1)
                        if let statusMessage {
                            Text("• \(statusMessage)")
                                .panelFont(.caption)
                                .foregroundColor(MochiInk.tertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                } else if let statusMessage, usage != nil {
                    Text(statusMessage)
                        .panelFont(.caption)
                        .foregroundColor(TerminalColors.dimmedText)
                } else if showsWindowNotStarted {
                    Text("Not started")
                        .panelFont(.footnote, weight: .medium)
                        .foregroundColor(TerminalColors.dimmedText)
                        .lineLimit(1)
                } else if logo == nil {
                    Text(label)
                        .panelFont(.footnote, weight: .medium)
                        .foregroundColor(TerminalColors.secondaryText)
                }
                Spacer(minLength: 4)
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        if shouldShowFastModeIndicator {
                            Text("Fast")
                                .panelFont(.caption, weight: .medium)
                                .foregroundColor(TerminalColors.amber)
                                .lineLimit(1)
                        }
                        if shouldShowExtraUsageIndicator {
                            Text("Extra Usage")
                                .panelFont(.caption, weight: .medium)
                                .foregroundColor(TerminalColors.red.opacity(0.85))
                                .lineLimit(1)
                        }
                        if onOpenDetail != nil {
                            Image(systemName: "chart.bar.xaxis")
                                .panelFont(.caption, weight: .medium)
                                .foregroundColor(TerminalColors.secondaryText)
                        }
                        if usage != nil {
                            Text("\(effectivePercentage)%")
                                .panelFont(.footnote, weight: .semibold) { $0.monospacedDigit() }
                                .foregroundColor(usageColor)
                        }
                        if shouldShowRecoveryButton {
                            recoveryButton
                        }
                    }
                    .padding(.bottom, 1)
                }
            }

            if !showsUnlimitedCredits {
                progressBar
            }
        }
        .padding(.top, compact ? 0 : 5)
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail?() }
    }

    private var recoveryButton: some View {
        Button(action: performRecoveryAction) {
            Image(systemName: "arrow.clockwise")
                .panelFont(.footnote, weight: .semibold)
                .foregroundColor(isStale ? TerminalColors.secondaryText : TerminalColors.red.opacity(0.8))
                .opacity(isPulsing ? 0.8 : 1.0)
                .offset(y: -1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: isPulsing)
        }
        .buttonStyle(RecoveryButtonStyle())
        .help(recoveryActionLabel)
        .accessibilityLabel(recoveryActionLabel)
        .onAppear { isPulsing = !reduceMotion }
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(TerminalColors.subtleBackground)

                if usage != nil {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(usageColor)
                        .frame(width: geometry.size.width * Double(barFillPercentage) / 100)
                }
            }
        }
        .frame(height: 4)
    }

}

private struct RecoveryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1.0)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(MochiMotion.quick, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                }
            }
    }
}

/// Which logo marks a usage bar.
enum UsageLogo {
    case claude
    case codex
    case gemini

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }
}

/// The Claude spark or the OpenAI logo for Codex, tinted in the provider's colour.
struct UsageLogoView: View {
    let logo: UsageLogo
    let color: Color
    @Environment(\.panelScale) private var panelScale

    var body: some View {
        let size: CGFloat = 13 * (panelScale > 1 ? 17.0 / 16.0 : 1)
        Group {
            switch logo {
            case .gemini:
                Image(systemName: "sparkle")
                    .resizable().scaledToFit().foregroundColor(color)
            case .claude:
                ClaudeSparkShape()
                    .stroke(color, style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round))
            case .codex:
                Image("OpenAILogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundColor(color)
            }
        }
        .frame(width: size, height: size)
        .help(logo.name)
        .accessibilityLabel(Text(logo.name))
    }
}

/// A simple eight-ray spark, in the spirit of Claude's mark.
struct ClaudeSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 0.18
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4
            let length = index.isMultiple(of: 2) ? outer : outer * 0.82
            path.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * inner, y: center.y + CGFloat(sin(angle)) * inner))
            path.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * length, y: center.y + CGFloat(sin(angle)) * length))
        }
        return path
    }
}
