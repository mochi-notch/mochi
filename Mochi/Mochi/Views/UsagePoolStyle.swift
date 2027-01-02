import SwiftUI

extension UsagePool {
    var tint: Color { Self.tint(driver: driver) }

    var logo: UsageLogo {
        switch agentProvider {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        case nil: .other(name: name, symbol: driver == "cursor" ? "cube" : "terminal")
        }
    }

    private static func tint(driver: String) -> Color {
        if let provider = T3CodeProviderMapper.agentProvider(from: driver) { return provider.accentColor }
        if driver == "cursor" { return palette[0] }
        // Swift's own hash changes every launch; this keeps a provider's color the same.
        let sum = driver.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[1 + sum % (palette.count - 1)]
    }

    private static let palette = [
        Color(red: 0.31, green: 0.76, blue: 0.69),
        Color(red: 0.85, green: 0.71, blue: 0.29),
        Color(red: 0.93, green: 0.49, blue: 0.65),
        Color(red: 0.55, green: 0.78, blue: 0.36),
        Color(red: 0.45, green: 0.72, blue: 0.93),
    ]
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
