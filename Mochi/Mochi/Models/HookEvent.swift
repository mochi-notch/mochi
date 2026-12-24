import Foundation

enum NormalizedAgentEvent: String, CaseIterable, Codable, Sendable {
    case userPromptSubmitted = "UserPromptSubmit"
    case sessionStarted = "SessionStart"
    case preToolUse = "PreToolUse"
    case postToolUse = "PostToolUse"
    case permissionRequest = "PermissionRequest"
    case preCompact = "PreCompact"
    case stop = "Stop"
    case subagentStop = "SubagentStop"
    case sessionEnded = "SessionEnd"

    nonisolated static func claudeEvent(named rawValue: String) -> Self? {
        Self(rawValue: rawValue)
    }

    nonisolated static func codexEvent(named rawValue: String) -> Self? {
        switch rawValue {
        case "SessionStart":
            .sessionStarted
        case "UserPromptSubmit":
            .userPromptSubmitted
        case "PreToolUse":
            .preToolUse
        case "PermissionRequest":
            .permissionRequest
        case "PostToolUse":
            .postToolUse
        case "Stop", "Interrupt":
            .stop
        default:
            nil
        }
    }
}

enum CodexOrigin: String, Codable, Sendable {
    case cli
    case desktop
}

struct AgentHookEnvelope: Decodable, Sendable {
    let provider: AgentProvider
    let sessionId: String
    let transcriptPath: String?
    let cwd: String
    let event: String
    let status: String
    let tool: String?
    let toolInput: [String: AnyCodable]?
    let toolUseId: String?
    let userPrompt: String?
    let permissionMode: String?
    let permissionSuggestions: [AnyCodable]?
    let interactive: Bool?
    let claudeProcessId: Int?
    let claudeConfigDir: String?
    let codexProcessId: Int?
    let codexOrigin: CodexOrigin?
    let codexHome: String?
    let hasAttachments: Bool?
    let antigravityStatus: AntigravityStatus?
    let lastAssistantMessage: String?
    /// The request's `tool_input` exactly as the hook sent it, set by the socket server for permission requests.
    var toolInputJSON: Data?

    enum CodingKeys: String, CodingKey {
        case provider
        case sessionId = "session_id"
        case transcriptPath = "transcript_path"
        case cwd, event, status, tool
        case toolInput = "tool_input"
        case toolUseId = "tool_use_id"
        case userPrompt = "user_prompt"
        case permissionMode = "permission_mode"
        case permissionSuggestions = "permission_suggestions"
        case interactive
        case claudeProcessId = "claude_process_id"
        case claudeConfigDir = "claude_config_dir"
        case codexProcessId = "codex_process_id"
        case codexOrigin = "codex_origin"
        case codexHome = "codex_home"
        case hasAttachments = "has_attachments"
        case antigravityStatus = "antigravity_status"
        case lastAssistantMessage = "last_assistant_message"
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        provider = try container.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? .claude
        sessionId = try container.decode(String.self, forKey: .sessionId)
        transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        cwd = try container.decode(String.self, forKey: .cwd)
        event = try container.decode(String.self, forKey: .event)
        status = try container.decode(String.self, forKey: .status)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        toolInput = try container.decodeIfPresent([String: AnyCodable].self, forKey: .toolInput)
        toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
        userPrompt = try container.decodeIfPresent(String.self, forKey: .userPrompt)
        permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        permissionSuggestions = try container.decodeIfPresent([AnyCodable].self, forKey: .permissionSuggestions)
        interactive = try container.decodeIfPresent(Bool.self, forKey: .interactive)
        claudeProcessId = try container.decodeIfPresent(Int.self, forKey: .claudeProcessId)
        claudeConfigDir = try container.decodeIfPresent(String.self, forKey: .claudeConfigDir)
        codexProcessId = try container.decodeIfPresent(Int.self, forKey: .codexProcessId)
        codexOrigin = try container.decodeIfPresent(CodexOrigin.self, forKey: .codexOrigin)
        codexHome = try container.decodeIfPresent(String.self, forKey: .codexHome)
        hasAttachments = try container.decodeIfPresent(Bool.self, forKey: .hasAttachments)
        antigravityStatus = try container.decodeIfPresent(AntigravityStatus.self, forKey: .antigravityStatus)
        lastAssistantMessage = try container.decodeIfPresent(String.self, forKey: .lastAssistantMessage)
    }
}

struct HookEvent: Sendable {
    let provider: AgentProvider
    let sessionKey: ProviderSessionKey
    let transcriptPath: String?
    let cwd: String
    let event: NormalizedAgentEvent
    let status: String
    let tool: String?
    let toolInput: [String: AnyCodable]?
    /// `toolInput` exactly as Claude sent it, so an approval hands back what was approved, unchanged.
    let toolInputJSON: Data?
    let toolUseId: String?
    let userPrompt: String?
    let userPromptHasAttachments: Bool
    let userPromptImageAttachments: [UserPromptImageAttachment]
    let userPromptHasOtherAttachments: Bool
    let permissionMode: String?
    let permissionSuggestions: [AnyCodable]?
    let interactive: Bool?
    let claudeProcessId: Int?
    /// Raw `CLAUDE_CONFIG_DIR` the Claude session ran with; nil for the default account.
    let claudeConfigDir: String?
    let codexProcessId: Int?
    let codexOrigin: CodexOrigin?
    let codexHome: String?
    let antigravityStatus: AntigravityStatus?
    let lastAssistantMessage: String?
    let interactionRequestId: String?
    let hostBundleIdentifier: String?
    let t3ThreadTitle: String?
    let inactiveSinceOverride: Date?
    let suppressNotificationSound: Bool
    let isWaitingForProviderAction: Bool

    nonisolated var sessionId: String {
        sessionKey.stableId
    }

    nonisolated var rawSessionId: String {
        sessionKey.rawSessionId
    }

    nonisolated init(
        provider: AgentProvider = .claude,
        rawSessionId: String,
        transcriptPath: String?,
        cwd: String,
        event: NormalizedAgentEvent,
        status: String,
        tool: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        toolInputJSON: Data? = nil,
        toolUseId: String? = nil,
        userPrompt: String? = nil,
        userPromptHasAttachments: Bool = false,
        userPromptImageAttachments: [UserPromptImageAttachment] = [],
        userPromptHasOtherAttachments: Bool = false,
        permissionMode: String? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        interactive: Bool? = nil,
        claudeProcessId: Int? = nil,
        claudeConfigDir: String? = nil,
        codexProcessId: Int? = nil,
        codexOrigin: CodexOrigin? = nil,
        codexHome: String? = nil,
        lastAssistantMessage: String? = nil,
        interactionRequestId: String? = nil,
        antigravityStatus: AntigravityStatus? = nil,
        hostBundleIdentifier: String? = nil,
        t3ThreadTitle: String? = nil,
        inactiveSinceOverride: Date? = nil,
        suppressNotificationSound: Bool = false,
        isWaitingForProviderAction: Bool = false
    ) {
        self.provider = provider
        self.sessionKey = ProviderSessionKey(provider: provider, rawSessionId: rawSessionId)
        self.transcriptPath = transcriptPath
        self.cwd = cwd
        self.event = event
        self.status = status
        self.tool = tool
        self.toolInput = toolInput
        self.toolInputJSON = toolInputJSON
        self.toolUseId = toolUseId
        self.userPrompt = userPrompt
        self.userPromptHasAttachments = userPromptHasAttachments
        self.userPromptImageAttachments = userPromptImageAttachments
        self.userPromptHasOtherAttachments = userPromptHasOtherAttachments
        self.permissionMode = permissionMode
        self.permissionSuggestions = permissionSuggestions
        self.interactive = interactive
        self.claudeProcessId = claudeProcessId
        self.claudeConfigDir = claudeConfigDir
        self.codexProcessId = codexProcessId
        self.codexOrigin = codexOrigin
        self.codexHome = codexHome
        self.antigravityStatus = antigravityStatus
        self.lastAssistantMessage = lastAssistantMessage
        self.interactionRequestId = interactionRequestId
        self.hostBundleIdentifier = hostBundleIdentifier
        self.t3ThreadTitle = t3ThreadTitle
        self.inactiveSinceOverride = inactiveSinceOverride
        self.suppressNotificationSound = suppressNotificationSound
        self.isWaitingForProviderAction = isWaitingForProviderAction
    }
}

nonisolated struct AnyCodable: Decodable, @unchecked Sendable {
    let value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Cannot decode value"
            )
        }
    }
}
