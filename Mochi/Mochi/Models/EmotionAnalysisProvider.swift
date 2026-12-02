import Foundation

enum EmotionAnalysisProvider: String, CaseIterable, Identifiable {
    case claude
    case openAI = "openai"
    case gemini

    var id: String { rawValue }

    nonisolated var displayName: String {
        switch self {
        case .claude:
            "Claude"
        case .openAI:
            "OpenAI"
        case .gemini:
            "Gemini"
        }
    }

    var apiKeyPlaceholder: String {
        switch self {
        case .claude:
            String(localized: "Anthropic API Key")
        case .openAI:
            String(localized: "OpenAI API Key")
        case .gemini:
            String(localized: "Gemini API Key")
        }
    }

    var apiBaseURLPlaceholder: String {
        switch self {
        case .claude:
            "api.anthropic.com"
        case .openAI:
            "api.openai.com"
        case .gemini:
            "generativelanguage.googleapis.com"
        }
    }

    var apiKeyURL: URL {
        switch self {
        case .claude:
            URL(string: "https://console.anthropic.com/settings/keys")!
        case .openAI:
            URL(string: "https://platform.openai.com/api-keys")!
        case .gemini:
            URL(string: "https://aistudio.google.com/apikey")!
        }
    }
}
