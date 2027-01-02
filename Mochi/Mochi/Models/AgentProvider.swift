import Foundation

nonisolated struct ProviderCapabilities: Sendable {
    let supportsPermissionPrompts: Bool
    let supportsUsageResumeTriggers: Bool
    let supportsPromptEmotionAnalysis: Bool
    let supportsDerivedTranscriptFallback: Bool
}

/// Whose agent a session or limit belongs to. Claude, Codex and Gemini report to Mochi themselves;
/// every other provider is known only through T3 Code, by the name of its T3 driver.
nonisolated enum AgentProvider: RawRepresentable, Codable, CaseIterable, Hashable, Sendable {
    case claude
    case codex
    case gemini
    case t3(driver: String)

    /// T3's driver for Grok Build still has the name from before Cursor was renamed.
    static let grokDriver = "cursor"
    static let grok = AgentProvider.t3(driver: grokDriver)

    /// The providers with hooks and settings of their own.
    static let allCases: [AgentProvider] = [.claude, .codex, .gemini]

    private static let t3Prefix = "t3-"

    init?(rawValue: String) {
        switch rawValue {
        case "claude": self = .claude
        case "codex": self = .codex
        case "gemini": self = .gemini
        default:
            guard rawValue.hasPrefix(Self.t3Prefix) else { return nil }
            let driver = String(rawValue.dropFirst(Self.t3Prefix.count))
            // Session IDs put a colon after the provider.
            guard !driver.isEmpty, !driver.contains(":") else { return nil }
            self = .t3(driver: driver)
        }
    }

    var rawValue: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .t3(let driver): Self.t3Prefix + driver
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard let provider = Self(rawValue: rawValue) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown provider")
        }
        self = provider
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Set for a provider Mochi knows only through T3 Code.
    var t3Driver: String? {
        if case .t3(let driver) = self { return driver }
        return nil
    }

    var displayName: String {
        switch self {
        case .claude:
            "Claude"
        case .codex:
            "Codex"
        case .gemini:
            "Gemini"
        case .t3(let driver):
            T3CodeProviderMapper.driverName(driver)
        }
    }

    var capabilities: ProviderCapabilities {
        switch self {
        case .claude:
            ProviderCapabilities(
                supportsPermissionPrompts: true,
                supportsUsageResumeTriggers: true,
                supportsPromptEmotionAnalysis: true,
                supportsDerivedTranscriptFallback: true
            )
        case .gemini:
            ProviderCapabilities(
                supportsPermissionPrompts: false,
                supportsUsageResumeTriggers: false,
                supportsPromptEmotionAnalysis: false,
                supportsDerivedTranscriptFallback: false
            )
        case .t3:
            ProviderCapabilities(
                // T3 Code asks for these itself; Mochi can't answer them.
                supportsPermissionPrompts: false,
                supportsUsageResumeTriggers: false,
                supportsPromptEmotionAnalysis: true,
                supportsDerivedTranscriptFallback: false
            )
        case .codex:
            ProviderCapabilities(
                supportsPermissionPrompts: true,
                supportsUsageResumeTriggers: false,
                supportsPromptEmotionAnalysis: true,
                supportsDerivedTranscriptFallback: false
            )
        }
    }
}
