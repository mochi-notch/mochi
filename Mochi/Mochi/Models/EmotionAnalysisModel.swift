import Foundation

nonisolated struct EmotionAnalysisModel: Identifiable, Hashable {
    let rawValue: String
    let provider: EmotionAnalysisProvider
    private let presetName: String?

    var id: String { rawValue }

    var displayName: String { presetName ?? rawValue }

    var isPreset: Bool { presetName != nil }

    var maxOutputTokens: Int {
        // Answers without reasoning unless asked to, so the short reply is all it spends.
        self == .openAIGPT54Mini ? 80 : Self.customModelOutputTokens
    }

    // Reasoning models spend most of this on reasoning tokens: ~266 for a one-sentence prompt.
    static let customModelOutputTokens = 1024

    /// How much to think before answering, for models that otherwise think more than this small question needs.
    var effort: String? {
        switch self {
        case .claudeHaiku55, .claudeSonnet55: "low"
        case .openAIGPT6Luna: "none"
        default: nil
        }
    }

    private init(rawValue: String, provider: EmotionAnalysisProvider, presetName: String?) {
        self.rawValue = rawValue
        self.provider = provider
        self.presetName = presetName
    }

    static func custom(_ rawValue: String, provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        EmotionAnalysisModel(rawValue: rawValue, provider: provider, presetName: nil)
    }

    private static func preset(
        _ rawValue: String,
        _ presetName: String,
        _ provider: EmotionAnalysisProvider
    ) -> EmotionAnalysisModel {
        EmotionAnalysisModel(rawValue: rawValue, provider: provider, presetName: presetName)
    }

    static let claudeHaiku55 = preset("claude-haiku-5-5", "Claude Haiku 5.5", .claude)
    static let claudeSonnet55 = preset("claude-sonnet-5-5", "Claude Sonnet 5.5", .claude)
    static let openAIGPT6Luna = preset("gpt-6-luna", "GPT-6 Luna", .openAI)
    static let openAIGPT54Mini = preset("gpt-5.4-mini", "GPT-5.4 mini", .openAI)
    static let geminiFlashLite = preset("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite", .gemini)
    static let geminiFlash = preset("gemini-3.8-flash", "Gemini 3.8 Flash", .gemini)

    static func models(for provider: EmotionAnalysisProvider) -> [EmotionAnalysisModel] {
        switch provider {
        case .claude:
            [.claudeHaiku55, .claudeSonnet55]
        case .openAI:
            [.openAIGPT6Luna, .openAIGPT54Mini]
        case .gemini:
            [.geminiFlashLite, .geminiFlash]
        }
    }

    static func defaultModel(for provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        switch provider {
        case .claude:
            .claudeHaiku55
        case .openAI:
            .openAIGPT6Luna
        case .gemini:
            .geminiFlashLite
        }
    }

    /// What to use in place of a model its provider has shut down or is about to.
    static func replacement(forRetired rawValue: String, provider: EmotionAnalysisProvider) -> Self? {
        switch (provider, rawValue) {
        case (.gemini, "gemini-2.5-flash-lite"), (.gemini, "gemini-2.5-flash"),
             (.gemini, "models/gemini-2.5-flash-lite"), (.gemini, "models/gemini-2.5-flash"):
            .geminiFlashLite
        // Shutting down on January 14 and April 1, 2027.
        case (.openAI, "gpt-4.1-mini"), (.openAI, "gpt-5.4-nano"):
            .openAIGPT6Luna
        default:
            nil
        }
    }

    static func resolve(_ rawValue: String, for provider: EmotionAnalysisProvider) -> EmotionAnalysisModel {
        models(for: provider).first { $0.rawValue == rawValue } ?? custom(rawValue, provider: provider)
    }

    // Identity is the id/provider pair: a fetched model and its preset are the same selection.
    static func == (lhs: EmotionAnalysisModel, rhs: EmotionAnalysisModel) -> Bool {
        lhs.rawValue == rhs.rawValue && lhs.provider == rhs.provider
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
        hasher.combine(provider)
    }
}
