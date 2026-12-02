import Foundation

nonisolated struct ProviderCapabilities: Sendable {
    let supportsPermissionPrompts: Bool
    let supportsUsageResumeTriggers: Bool
    let supportsPromptEmotionAnalysis: Bool
    let supportsDerivedTranscriptFallback: Bool
}

nonisolated enum AgentProvider: String, Codable, CaseIterable, Hashable, Sendable {
    case claude
    case codex
    case gemini

    var displayName: String {
        switch self {
        case .claude:
            "Claude"
        case .codex:
            "Codex"
        case .gemini:
            "Gemini"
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
