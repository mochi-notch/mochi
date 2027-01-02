import Foundation
import os.log

nonisolated private let logger = Logger(subsystem: "com.mktaher.mochi", category: "EmotionAnalyzer")

struct ClaudeSettingsConfig {
    let apiURL: URL
    let apiKey: String
    let model: String

    nonisolated static let defaultBaseURL = "https://api.anthropic.com"
    nonisolated static let defaultAPIURL = URL(string: "\(defaultBaseURL)/v1/messages")!
    nonisolated static let defaultModel = EmotionAnalysisModel.claudeHaiku55.rawValue

    nonisolated static func load(from settingsURL: URL) -> ClaudeSettingsConfig? {
        guard let data = try? Data(contentsOf: settingsURL) else {
            return nil
        }

        do {
            return try parse(from: data)
        } catch {
            logger.error("Failed to parse Claude settings.json: \(error.localizedDescription)")
            return nil
        }
    }

    nonisolated static func parse(from data: Data) throws -> ClaudeSettingsConfig? {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let env = json?["env"] as? [String: String] ?? [:]

        let baseURL = env["ANTHROPIC_BASE_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBaseURL = (baseURL?.isEmpty == false) ? baseURL! : defaultBaseURL

        guard let authToken = env["ANTHROPIC_AUTH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !authToken.isEmpty,
              let apiURL = buildMessagesURL(from: resolvedBaseURL) else {
            return nil
        }

        let model = env["ANTHROPIC_DEFAULT_HAIKU_MODEL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ClaudeSettingsConfig(
            apiURL: apiURL,
            apiKey: authToken,
            model: (model?.isEmpty == false) ? model! : defaultModel
        )
    }

    nonisolated static func buildMessagesURL(from baseURL: String) -> URL? {
        guard let url = EmotionAnalysisProvider.claude.endpointURL(fromBaseURL: baseURL) else {
            // The address can carry a password or a private host name.
            logger.error("Invalid ANTHROPIC_BASE_URL: \(baseURL, privacy: .private)")
            return nil
        }
        return url
    }
}

enum OpenAISettingsConfig {
    nonisolated static let defaultAPIURL = URL(string: "https://api.openai.com/v1/chat/completions")!
    nonisolated static let defaultModelsURL = URL(string: "https://api.openai.com/v1/models")!
}

/// Pulls the readable part out of a non-2xx body. Without it a base-URL or model mismatch shows
/// only "HTTP 400", which is close to undiagnosable from the settings panel.
nonisolated enum APIErrorMessageReader {
    /// Long enough to carry a real explanation, short enough that an HTML error page or a stack
    /// trace cannot flood the UI.
    static let maxLength = 160

    static func message(from data: Data) -> String? {
        guard let text = extract(from: data) else { return nil }

        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > maxLength else { return collapsed }
        return collapsed.prefix(maxLength).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// OpenAI and Anthropic both nest under "error", gateways vary, and a proxy may not send JSON
    /// at all, so fall back to the raw body.
    private static func extract(from data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = readable(object["error"]) {
                return message
            }
            if let message = object["message"] as? String {
                return message
            }
            if let message = readable(object["detail"]) {
                return message
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private static func readable(_ field: Any?) -> String? {
        if let text = field as? String {
            return text
        }
        if let nested = field as? [String: Any] {
            return nested["message"] as? String ?? nested["type"] as? String
        }
        return nil
    }
}

/// Reads an OpenAI-compatible chat completion, tolerating reasoning models that answer in a
/// separate channel or stop before finishing.
enum OpenAIChatResponseReader {
    nonisolated static func emotion(from data: Data) throws -> (emotion: String, intensity: Double) {
        let chatResponse = try JSONDecoder().decode(OpenAIChatCompletionResponse.self, from: data)

        guard let choice = chatResponse.choices.first else {
            throw EmotionAnalysisRequestError.invalidResponse
        }

        if let text = choice.message.content, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                return try EmotionAnalysisResponseParser.parse(text)
            } catch {
                // Partial JSON from a model that hit the cap mid-answer is truncation, not bad output.
                guard choice.finishReason == "length" else { throw error }
                throw EmotionAnalysisRequestError.truncatedResponse
            }
        }

        if let reasoning = choice.message.reasoningContent,
           let result = try? EmotionAnalysisResponseParser.parse(reasoning) {
            return result
        }

        if choice.finishReason == "length" {
            logger.warning("OpenAI response hit the completion token limit before producing content")
            throw EmotionAnalysisRequestError.truncatedResponse
        }

        throw EmotionAnalysisRequestError.invalidResponse
    }
}

extension EmotionAnalysisProvider {
    nonisolated var defaultEndpointURL: URL {
        switch self {
        case .claude:
            ClaudeSettingsConfig.defaultAPIURL
        case .openAI:
            OpenAISettingsConfig.defaultAPIURL
        case .gemini:
            GeminiEmotionAnalysisProvider.defaultModelsURL
        }
    }

    nonisolated var defaultModelsEndpointURL: URL {
        switch self {
        case .claude:
            URL(string: "\(ClaudeSettingsConfig.defaultBaseURL)/v1/models")!
        case .openAI:
            OpenAISettingsConfig.defaultModelsURL
        case .gemini:
            GeminiEmotionAnalysisProvider.defaultModelsURL
        }
    }

    nonisolated private var endpointPathComponents: [String] {
        switch self {
        case .claude:
            ["v1", "messages"]
        case .openAI:
            ["v1", "chat", "completions"]
        case .gemini:
            // Requests go to …/v1beta/models/<model>:generateContent; the model is added per request.
            ["v1beta", "models"]
        }
    }

    nonisolated private var modelsPathComponents: [String] {
        self == .gemini ? ["v1beta", "models"] : ["v1", "models"]
    }

    /// Catalog refresh and free-form model ids only make sense against a self-hosted or proxied
    /// endpoint, so the settings panel keys those affordances off this.
    nonisolated static func hasCustomEndpoint(baseURL: String?) -> Bool {
        !(baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
    }

    /// A custom base URL means the row should name the request shape that is configured rather than
    /// the vendor whose presets happen to be listed.
    nonisolated func displayName(forBaseURL baseURL: String?) -> String {
        guard self == .openAI, Self.hasCustomEndpoint(baseURL: baseURL) else {
            return displayName
        }
        return String(localized: "OpenAI-compatible")
    }

    nonisolated func endpointURL(fromBaseURL baseURL: String?) -> URL? {
        url(fromBaseURL: baseURL, appending: endpointPathComponents, fallingBackTo: defaultEndpointURL)
    }

    nonisolated func modelsEndpointURL(fromBaseURL baseURL: String?) -> URL? {
        guard let url = url(
            fromBaseURL: baseURL,
            appending: modelsPathComponents,
            fallingBackTo: defaultModelsEndpointURL
        ) else {
            return nil
        }
        return Self.appending(catalogQueryItems, to: url)
    }

    /// Anthropic pages /v1/models and defaults to 20, so an unqualified request silently returns a
    /// fraction of the catalog. 1000 is the documented maximum and comfortably covers the list.
    nonisolated private var catalogQueryItems: [URLQueryItem] {
        switch self {
        case .claude:
            [URLQueryItem(name: "limit", value: "1000")]
        case .openAI:
            []
        case .gemini:
            [URLQueryItem(name: "pageSize", value: "1000")]
        }
    }

    /// Keeps whatever query a custom base URL already carries, and yields to it on a name clash so
    /// a gateway with its own paging rules stays in control.
    nonisolated private static func appending(_ items: [URLQueryItem], to url: URL) -> URL {
        guard !items.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }

        let existing = components.queryItems ?? []
        let existingNames = Set(existing.map(\.name))
        let additions = items.filter { !existingNames.contains($0.name) }
        guard !additions.isEmpty else { return url }

        components.queryItems = existing + additions
        return components.url ?? url
    }

    nonisolated private func url(
        fromBaseURL baseURL: String?,
        appending endpoint: [String],
        fallingBackTo defaultURL: URL
    ) -> URL? {
        let trimmed = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return defaultURL
        }

        let urlString = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: urlString),
              let host = components.host,
              !host.isEmpty,
              Self.isProtected(components) else {
            return nil
        }

        let baseComponents = strippingChatEndpoint(from: components.path.split(separator: "/").map(String.init))
        let overlap = (0...min(baseComponents.count, endpoint.count))
            .reversed()
            .first { Array(baseComponents.suffix($0)) == Array(endpoint.prefix($0)) } ?? 0
        components.path = "/" + (baseComponents + endpoint.dropFirst(overlap)).joined(separator: "/")
        return components.url
    }

    /// Every request carries an API key, so plain http is only for a server on this Mac.
    nonisolated private static func isProtected(_ components: URLComponents) -> Bool {
        switch components.scheme?.lowercased() {
        case "https":
            true
        case "http":
            ["localhost", "127.0.0.1", "::1", "[::1]"].contains(components.host?.lowercased() ?? "")
        default:
            false
        }
    }

    /// Why a base URL can't be used, or nil when it can.
    nonisolated static func baseURLError(for baseURL: String?) -> EmotionAnalysisRequestError? {
        guard EmotionAnalysisProvider.claude.endpointURL(fromBaseURL: baseURL) == nil else { return nil }
        let trimmed = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "http",
              components.host?.isEmpty == false else {
            return .invalidBaseURL
        }
        return .insecureBaseURL
    }

    /// Without this, a base URL of ".../v1/messages" yields ".../v1/messages/v1/models".
    nonisolated private func strippingChatEndpoint(from components: [String]) -> [String] {
        let chat = endpointPathComponents
        guard components.count >= chat.count,
              Array(components.suffix(chat.count)) == chat else {
            return components
        }
        return Array(components.dropLast(chat.count))
    }
}

private nonisolated struct ClaudeResponse: Decodable {
    let content: [ContentBlock]
    let stopReason: String?

    enum CodingKeys: String, CodingKey {
        case content
        case stopReason = "stop_reason"
    }

    struct ContentBlock: Decodable {
        let text: String?
    }
}

private nonisolated struct OpenAIChatCompletionResponse: Decodable {
    let choices: [Choice]

    struct Choice: Decodable {
        let message: Message
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    struct Message: Decodable {
        let content: String?
        let reasoningContent: String?

        private enum CodingKeys: String, CodingKey {
            case content
            case reasoningContent = "reasoning_content"
        }
    }
}

private nonisolated struct EmotionResponse: Decodable {
    let emotion: String
    let intensity: Double
}

struct EmotionAnalysisTestResult {
    let emotion: String
    let intensity: Double
    let latencyMilliseconds: Int
}

enum EmotionAnalysisRequestError: LocalizedError, Equatable {
    case missingAPIKey(EmotionAnalysisProvider)
    case invalidBaseURL
    case insecureBaseURL
    case httpStatus(provider: String, statusCode: Int, message: String?)
    case invalidResponse
    case emptyModelCatalog
    case truncatedResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            String(localized: "Missing \(provider.displayName) API key")
        case .invalidBaseURL:
            String(localized: "Invalid API base URL")
        case .insecureBaseURL:
            String(localized: "Use an https:// address. Plain http:// only works for a server on this Mac.")
        case .httpStatus(let provider, let statusCode, let message):
            if let message {
                String(localized: "\(provider) API returned HTTP \(statusCode): \(message)", comment: "The last argument is the error message the endpoint sent.")
            } else {
                String(localized: "\(provider) API returned HTTP \(statusCode)")
            }
        case .invalidResponse:
            String(localized: "Invalid emotion analysis response")
        case .emptyModelCatalog:
            String(localized: "The endpoint listed no models")
        case .truncatedResponse:
            String(localized: "The model ran out of output tokens before answering")
        }
    }

    var shortLabel: String {
        switch self {
        case .missingAPIKey:
            String(localized: "Missing")
        case .invalidBaseURL, .insecureBaseURL:
            String(localized: "Bad URL")
        case .httpStatus(_, let statusCode, _):
            String(localized: "HTTP \(statusCode)")
        case .invalidResponse:
            String(localized: "Invalid")
        case .emptyModelCatalog:
            String(localized: "No models")
        case .truncatedResponse:
            String(localized: "Truncated")
        }
    }
}

private nonisolated struct EmotionAnalysisResponseParser {
    private static let validEmotions: Set<String> = ["happy", "sad", "neutral"]

    static func parse(_ text: String) throws -> (emotion: String, intensity: Double) {
        let jsonString = extractJSON(from: text)
        let emotionResponse = try JSONDecoder().decode(EmotionResponse.self, from: Data(jsonString.utf8))

        let emotion = validEmotions.contains(emotionResponse.emotion) ? emotionResponse.emotion : "neutral"
        let intensity = min(max(emotionResponse.intensity, 0.0), 1.0)

        return (emotion, intensity)
    }

    static func extractJSON(from text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip markdown code blocks: ```json ... ``` or ``` ... ```
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"), start < end {
            cleaned = String(cleaned[start...end])
        }

        return cleaned
    }
}

nonisolated enum EmotionAnalysisRequest {
    // A mood that arrives after URLSession's 60 s default is stale; the reply is usually long done.
    static let timeout: TimeInterval = 15

    static func post(to url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        return request
    }
}

protocol EmotionAnalysisProviding {
    var providerName: String { get }
    func analyze(prompt: String, systemPrompt: String) async throws -> (emotion: String, intensity: Double)
}

struct ClaudeEmotionAnalysisProvider: EmotionAnalysisProviding {
    let apiURL: URL
    let apiKey: String
    let model: String
    let maxOutputTokens: Int

    var providerName: String { "Claude" }

    nonisolated static func requestBody(
        prompt: String, systemPrompt: String, maxOutputTokens: Int, model: String
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxOutputTokens,
            "system": systemPrompt,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        if let effort = EmotionAnalysisModel.resolve(model, for: .claude).effort {
            body["output_config"] = ["effort": effort]
        }
        return body
    }

    /// The answer can come after a thinking block, which has no text of its own.
    nonisolated static func responseText(from data: Data) throws -> String {
        let response = try JSONDecoder().decode(ClaudeResponse.self, from: data)
        guard let text = response.content.lazy.compactMap(\.text).first else {
            throw response.stopReason == "max_tokens"
                ? EmotionAnalysisRequestError.truncatedResponse : EmotionAnalysisRequestError.invalidResponse
        }
        return text
    }

    func analyze(prompt: String, systemPrompt: String) async throws -> (emotion: String, intensity: Double) {
        var request = EmotionAnalysisRequest.post(to: apiURL)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        request.httpBody = try JSONSerialization.data(
            withJSONObject: Self.requestBody(prompt: prompt, systemPrompt: systemPrompt, maxOutputTokens: maxOutputTokens, model: model)
        )

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EmotionAnalysisRequestError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            logger.warning("Claude API returned HTTP \(httpResponse.statusCode)")
            throw EmotionAnalysisRequestError.httpStatus(
                provider: providerName,
                statusCode: httpResponse.statusCode,
                message: APIErrorMessageReader.message(from: data)
            )
        }

        return try EmotionAnalysisResponseParser.parse(Self.responseText(from: data))
    }
}

struct OpenAIEmotionAnalysisProvider: EmotionAnalysisProviding {
    let apiURL: URL
    let apiKey: String
    let model: String
    let maxOutputTokens: Int

    var providerName: String { "OpenAI" }

    nonisolated static func requestBody(
        prompt: String, systemPrompt: String, maxOutputTokens: Int, model: String
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_completion_tokens": maxOutputTokens,
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "emotion_analysis",
                    "strict": true,
                    "schema": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "emotion": [
                                "type": "string",
                                "enum": ["happy", "sad", "neutral"]
                            ],
                            "intensity": [
                                "type": "number",
                                "minimum": 0,
                                "maximum": 1
                            ]
                        ],
                        "required": ["emotion", "intensity"]
                    ]
                ]
            ],
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": prompt]
            ]
        ]
        if let effort = EmotionAnalysisModel.resolve(model, for: .openAI).effort {
            body["reasoning_effort"] = effort
        }
        return body
    }

    func analyze(prompt: String, systemPrompt: String) async throws -> (emotion: String, intensity: Double) {
        var request = EmotionAnalysisRequest.post(to: apiURL)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        request.httpBody = try JSONSerialization.data(
            withJSONObject: Self.requestBody(prompt: prompt, systemPrompt: systemPrompt, maxOutputTokens: maxOutputTokens, model: model)
        )

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EmotionAnalysisRequestError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            logger.warning("OpenAI API returned HTTP \(httpResponse.statusCode)")
            throw EmotionAnalysisRequestError.httpStatus(
                provider: providerName,
                statusCode: httpResponse.statusCode,
                message: APIErrorMessageReader.message(from: data)
            )
        }

        return try OpenAIChatResponseReader.emotion(from: data)
    }
}

@MainActor
final class EmotionAnalyzer {
    static let shared = EmotionAnalyzer()

    private static let systemPrompt = """
        Classify the emotional tone of the user's message into exactly one emotion and an intensity score.
        Emotions: happy, sad, neutral.
        Happy: explicit praise ("great job", "you are so good"), gratitude, celebration, affection toward the assistant ("I love you", "love u", "you're the best"), positive profanity ("LETS FUCKING GO").
        Sad: frustration, anger, insults, complaints, feeling stuck, disappointment, negative profanity.
        Neutral: instructions, requests, task descriptions, questions, enthusiasm about work, factual statements. Exclamation marks or urgency about a task do NOT make it happy — only genuine positive sentiment toward the AI or outcome does.
        Default to neutral when unsure. Most coding instructions are neutral regardless of tone.
        Direct affection or praise aimed at the assistant is happy, not neutral, even when casual or abbreviated.
        Intensity: 0.0 (barely noticeable) to 1.0 (very strong). ALL CAPS text indicates stronger emotion — increase intensity by 0.2-0.3 compared to the same message in lowercase.
        Reply with ONLY valid JSON: {"emotion": "...", "intensity": ...}
        """
    private static let testPrompt = "Thanks, this looks great!"
    // Tone usually shows at the start or end of a prompt, so a pasted log or diff in the middle can go.
    private static let analyzedPromptHeadLength = 1_500
    private static let analyzedPromptTailLength = 500
    private static let truncatedPromptSeparator = "\n…\n"

    private init() {}

    func analyze(_ prompt: String) async -> (emotion: String, intensity: Double)? {
        await analyze(prompt, isEnabled: AppSettings.isEmotionAnalysisEnabled, provider: resolveProvider)
    }

    /// `provider` is only asked for while analysis is on, so nothing reads a key while it is off.
    func analyze(
        _ prompt: String,
        isEnabled: Bool,
        provider: () -> EmotionAnalysisProviding?
    ) async -> (emotion: String, intensity: Double)? {
        guard isEnabled else { return nil }
        return await analyze(prompt: prompt, using: provider())
    }

    func analyze(prompt: String, using provider: EmotionAnalysisProviding?) async -> (emotion: String, intensity: Double)? {
        guard let provider else {
            return nil
        }

        let start = ContinuousClock.now
        do {
            let result = try await provider.analyze(prompt: Self.truncatedForAnalysis(prompt), systemPrompt: Self.systemPrompt)
            return result
        } catch {
            // A newer prompt replaced this one; that's not a failure worth logging.
            guard !Task.isCancelled else { return nil }
            let elapsed = ContinuousClock.now - start
            logger.error("\(provider.providerName, privacy: .public) API failed (\(elapsed, privacy: .public)): \(error.localizedDescription)")
            return nil
        }
    }

    private static func truncatedForAnalysis(_ prompt: String) -> String {
        guard prompt.count > analyzedPromptHeadLength + analyzedPromptTailLength else { return prompt }
        return String(prompt.prefix(analyzedPromptHeadLength)) + truncatedPromptSeparator + String(prompt.suffix(analyzedPromptTailLength))
    }

    private func resolveProvider() -> EmotionAnalysisProviding? {
        switch AppSettings.emotionAnalysisProvider {
        case .claude:
            return resolveClaudeProvider()
        case .openAI:
            return resolveOpenAIProvider()
        case .gemini:
            return resolveGeminiProvider()
        }
    }

    static func manualEndpointURL(for provider: EmotionAnalysisProvider, in defaults: UserDefaults = .standard) -> URL? {
        provider.endpointURL(fromBaseURL: AppSettings.apiBaseURL(for: provider, in: defaults))
    }

    private func resolveClaudeProvider() -> ClaudeEmotionAnalysisProvider? {
        if let apiKey = EmotionAnalysisCredentials.shared.apiKey(for: .claude)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !apiKey.isEmpty {
            guard let apiURL = Self.manualEndpointURL(for: .claude) else {
                return nil
            }
            let model = AppSettings.selectedEmotionAnalysisModel(for: .claude)
            return ClaudeEmotionAnalysisProvider(
                apiURL: apiURL,
                apiKey: apiKey,
                model: model.rawValue,
                maxOutputTokens: model.maxOutputTokens
            )
        }

        guard let config = EmotionAnalysisCredentials.shared.claudeSettingsConfig() else {
            return nil
        }

        let model = AppSettings.storedEmotionAnalysisModel(for: .claude)
            ?? EmotionAnalysisModel.resolve(config.model, for: .claude)
        return ClaudeEmotionAnalysisProvider(
            apiURL: config.apiURL,
            apiKey: config.apiKey,
            model: model.rawValue,
            maxOutputTokens: model.maxOutputTokens
        )
    }

    private func resolveOpenAIProvider() -> OpenAIEmotionAnalysisProvider? {
        guard let apiKey = EmotionAnalysisCredentials.shared.apiKey(for: .openAI)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty,
              let apiURL = Self.manualEndpointURL(for: .openAI) else {
            return nil
        }

        let model = AppSettings.selectedEmotionAnalysisModel(for: .openAI)
        return OpenAIEmotionAnalysisProvider(
            apiURL: apiURL,
            apiKey: apiKey,
            model: model.rawValue,
            maxOutputTokens: model.maxOutputTokens
        )
    }

    private func resolveGeminiProvider() -> GeminiEmotionAnalysisProvider? {
        guard let apiKey = EmotionAnalysisCredentials.shared.apiKey(for: .gemini)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !apiKey.isEmpty,
              let modelsURL = Self.manualEndpointURL(for: .gemini) else {
            return nil
        }

        let model = AppSettings.selectedEmotionAnalysisModel(for: .gemini)
        return GeminiEmotionAnalysisProvider(
            modelsURL: modelsURL,
            apiKey: apiKey,
            model: model.rawValue,
            maxOutputTokens: model.maxOutputTokens
        )
    }

    func testConfiguration(
        provider: EmotionAnalysisProvider,
        model: EmotionAnalysisModel,
        apiKey: String?,
        baseURL: String?
    ) async throws -> EmotionAnalysisTestResult {
        let analysisProvider = try resolveProvider(provider: provider, model: model, apiKey: apiKey, baseURL: baseURL)
        let start = ContinuousClock.now
        let result = try await analysisProvider.analyze(prompt: Self.testPrompt, systemPrompt: Self.systemPrompt)
        let elapsed = (ContinuousClock.now - start).components
        let latency = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)

        return EmotionAnalysisTestResult(
            emotion: result.emotion,
            intensity: result.intensity,
            latencyMilliseconds: latency
        )
    }

    private func resolveProvider(
        provider: EmotionAnalysisProvider,
        model: EmotionAnalysisModel,
        apiKey: String?,
        baseURL: String?
    ) throws -> EmotionAnalysisProviding {
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        switch provider {
        case .claude:
            if !trimmedKey.isEmpty {
                guard let apiURL = provider.endpointURL(fromBaseURL: baseURL) else {
                    throw EmotionAnalysisProvider.baseURLError(for: baseURL) ?? .invalidBaseURL
                }
                return ClaudeEmotionAnalysisProvider(
                    apiURL: apiURL,
                    apiKey: trimmedKey,
                    model: model.rawValue,
                    maxOutputTokens: model.maxOutputTokens
                )
            }

            if let config = EmotionAnalysisCredentials.shared.claudeSettingsConfig() {
                return ClaudeEmotionAnalysisProvider(
                    apiURL: config.apiURL,
                    apiKey: config.apiKey,
                    model: model.rawValue,
                    maxOutputTokens: model.maxOutputTokens
                )
            }

            throw EmotionAnalysisRequestError.missingAPIKey(provider)
        case .openAI:
            guard !trimmedKey.isEmpty else {
                throw EmotionAnalysisRequestError.missingAPIKey(provider)
            }

            guard let apiURL = provider.endpointURL(fromBaseURL: baseURL) else {
                throw EmotionAnalysisProvider.baseURLError(for: baseURL) ?? .invalidBaseURL
            }

            return OpenAIEmotionAnalysisProvider(
                apiURL: apiURL,
                apiKey: trimmedKey,
                model: model.rawValue,
                maxOutputTokens: model.maxOutputTokens
            )
        case .gemini:
            guard !trimmedKey.isEmpty else {
                throw EmotionAnalysisRequestError.missingAPIKey(provider)
            }

            guard let modelsURL = provider.endpointURL(fromBaseURL: baseURL) else {
                throw EmotionAnalysisProvider.baseURLError(for: baseURL) ?? .invalidBaseURL
            }

            return GeminiEmotionAnalysisProvider(
                modelsURL: modelsURL,
                apiKey: trimmedKey,
                model: model.rawValue,
                maxOutputTokens: model.maxOutputTokens
            )
        }
    }
}

/// Google Gemini: POST …/v1beta/models/<model>:generateContent with the key in `x-goog-api-key`,
/// asking for JSON that matches the same emotion schema as the other providers.
struct GeminiEmotionAnalysisProvider: EmotionAnalysisProviding {
    nonisolated static let defaultModelsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!

    let modelsURL: URL
    let apiKey: String
    let model: String
    let maxOutputTokens: Int

    var providerName: String { "Gemini" }

    /// …/models/gemini-3.5-flash-lite:generateContent (a "models/" prefix on the id is tolerated).
    nonisolated static func generateURL(modelsURL: URL, model: String) -> URL {
        let id = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        return modelsURL.appendingPathComponent("\(id):generateContent")
    }

    nonisolated static func requestBody(
        prompt: String, systemPrompt: String, maxOutputTokens: Int, model: String = ""
    ) -> [String: Any] {
        var generationConfig: [String: Any] = [
            "maxOutputTokens": maxOutputTokens,
            "responseMimeType": "application/json",
            "responseSchema": [
                "type": "OBJECT",
                "properties": [
                    "emotion": ["type": "STRING", "enum": ["happy", "sad", "neutral"]],
                    "intensity": ["type": "NUMBER"],
                ],
                "required": ["emotion", "intensity"],
            ],
        ]
        // Keep thought tokens low for this small classification request.
        let modelID = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        switch modelID {
        case EmotionAnalysisModel.geminiFlashLite.rawValue:
            generationConfig["thinkingConfig"] = ["thinkingLevel": "minimal"]
        case EmotionAnalysisModel.geminiFlash.rawValue:
            generationConfig["thinkingConfig"] = ["thinkingLevel": "low"]
        default:
            break
        }
        return [
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": generationConfig,
        ]
    }

    nonisolated static func responseText(from data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let candidate = candidates.first else {
            throw EmotionAnalysisRequestError.invalidResponse
        }
        if (candidate["finishReason"] as? String) == "MAX_TOKENS" {
            throw EmotionAnalysisRequestError.truncatedResponse
        }
        guard let content = candidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw EmotionAnalysisRequestError.invalidResponse
        }
        let text = parts.filter { ($0["thought"] as? Bool) != true }
            .compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw EmotionAnalysisRequestError.invalidResponse }
        return text
    }

    func analyze(prompt: String, systemPrompt: String) async throws -> (emotion: String, intensity: Double) {
        var request = EmotionAnalysisRequest.post(to: Self.generateURL(modelsURL: modelsURL, model: model))
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: Self.requestBody(prompt: prompt, systemPrompt: systemPrompt, maxOutputTokens: maxOutputTokens, model: model)
        )

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw EmotionAnalysisRequestError.invalidResponse
        }

        guard httpResponse.statusCode == 200 else {
            logger.warning("Gemini API returned HTTP \(httpResponse.statusCode)")
            throw EmotionAnalysisRequestError.httpStatus(
                provider: providerName,
                statusCode: httpResponse.statusCode,
                message: APIErrorMessageReader.message(from: data)
            )
        }

        return try EmotionAnalysisResponseParser.parse(Self.responseText(from: data))
    }
}
