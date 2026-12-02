import Foundation

/// What a permission request is really asking, spelled out in full for the approval drop-down:
/// the exact command or input (never a summary), and the rule "Always allow" would save.
nonisolated enum ApprovalDetails {
    /// The exact thing being approved: a shell command, a file path plus the change, a URL…
    /// Falls back to the whole tool input as JSON, so nothing is hidden.
    static func requestText(toolInput: [String: AnyCodable]?, fallback: String) -> String {
        guard let input = toolInput?.mapValues({ unwrap($0) }), !input.isEmpty else { return fallback }
        if let command = input["command"] as? String ?? (input["command"] as? [String])?.joined(separator: " "),
           !command.isEmpty {
            return command
        }
        var lines: [String] = []
        for key in ["file_path", "path", "notebook_path", "url", "pattern"] {
            if let value = input[key] as? String, !value.isEmpty { lines.append(value) }
        }
        for key in ["content", "new_string", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty { lines.append(value) }
        }
        if !lines.isEmpty { return lines.joined(separator: "\n\n") }
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return fallback }
        return json
    }

    struct RememberScope: Equatable {
        /// One line per thing that becomes allowed, e.g. "Bash(npm test:*)".
        let rules: [String]
        /// Where it's saved, in plain words.
        let destination: String
    }

    /// The permission "Always allow" would save, from the agent's own suggestion; nil if there's none.
    static func rememberScope(from suggestions: [AnyCodable]?) -> RememberScope? {
        guard let update = HookInteractionResponse.preferredPermissionUpdate(from: suggestions) else { return nil }
        return scope(from: update)
    }

    static func scope(from update: [String: Any]) -> RememberScope {
        var rules: [String] = []
        switch update["type"] as? String {
        case "addRules", "replaceRules":
            for rule in update["rules"] as? [[String: Any]] ?? [] {
                let tool = rule["toolName"] as? String ?? String(localized: "Tool")
                if let content = rule["ruleContent"] as? String, !content.isEmpty {
                    rules.append("\(tool)(\(content))")
                } else {
                    rules.append(String(localized: "\(tool), any use"))
                }
            }
        case "setMode":
            rules.append(String(localized: "Switch to \(update["mode"] as? String ?? "another") mode"))
        case "addDirectories":
            for directory in update["directories"] as? [String] ?? [] {
                rules.append(String(localized: "Access to \(directory)"))
            }
        default:
            break
        }
        if rules.isEmpty {
            rules.append(String(localized: "This kind of request (details not provided)"))
        }
        return RememberScope(rules: rules, destination: destinationDescription(update["destination"] as? String))
    }

    static func destinationDescription(_ destination: String?) -> String {
        switch destination {
        case "localSettings": String(localized: "This project, just for you (.claude/settings.local.json)")
        case "projectSettings": String(localized: "This project, for everyone (.claude/settings.json)")
        case "userSettings": String(localized: "All your projects (~/.claude/settings.json)")
        case "session": String(localized: "This session only")
        case let other?: other
        case nil: String(localized: "Where the agent chooses")
        }
    }

    private static func unwrap(_ value: Any) -> Any {
        switch value {
        case let value as AnyCodable: unwrap(value.value)
        case let array as [AnyCodable]: array.map { unwrap($0) }
        case let dict as [String: AnyCodable]: dict.mapValues { unwrap($0) }
        case let array as [Any]: array.map { unwrap($0) }
        case let dict as [String: Any]: dict.mapValues { unwrap($0) }
        default: value
        }
    }
}
