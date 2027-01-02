import SwiftUI

/// The color of a provider that only T3 Code knows about, for its bars, its badges and its robot.
/// Stays clear of Claude's orange, Codex's blue and Gemini's purple.
struct ProviderTint: Hashable {
    let red, green, blue: Int

    init(_ red: Int, _ green: Int, _ blue: Int) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    init(driver: String) {
        self = switch driver {
        case AgentProvider.grokDriver: Self(230, 232, 238)
        case "opencode": Self.gold
        case "kiro": Self.pink
        case "pi": Self.green
        case "muse": Self.slate
        default:
            // Swift's own hash changes every launch; this keeps a provider's color the same.
            Self.palette[driver.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % Self.palette.count]
        }
    }

    var color: Color { Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }

    func mixed(with other: Self, by amount: Double) -> Self {
        func mix(_ a: Int, _ b: Int) -> Int { Int((Double(a) + Double(b - a) * amount).rounded()) }
        return Self(mix(red, other.red), mix(green, other.green), mix(blue, other.blue))
    }

    func isClose(to other: Self) -> Bool {
        abs(red - other.red) <= 2 && abs(green - other.green) <= 2 && abs(blue - other.blue) <= 2
    }

    private static let gold = Self(217, 181, 74)
    private static let pink = Self(237, 125, 166)
    private static let green = Self(140, 199, 92)
    private static let slate = Self(148, 156, 176)
    private static let palette = [gold, pink, green, slate]
}

extension AgentProvider {
    var logo: UsageLogo {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        case .t3: self == .grok ? .grok : .letter(name: displayName)
        }
    }
}

extension UsagePool {
    var tint: Color { provider.accentColor }
    var logo: UsageLogo { provider.logo }
}

/// A limit's bar with one piece per account, each filled by how much that account has used.
struct SegmentedUsageBar: View {
    let percents: [Int]
    let color: Color
    var height: CGFloat = 5

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(percents.enumerated()), id: \.offset) { _, percent in
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(TerminalColors.subtleBackground)
                        Capsule()
                            .fill(color)
                            .frame(width: geometry.size.width * Double(min(max(percent, 0), 100)) / 100)
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
