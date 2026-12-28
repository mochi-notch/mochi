import Foundation

/// What a permission request is really asking, spelled out in full for the approval drop-down:
/// the exact command or input (never a summary), and the rule "Always allow" would save.
nonisolated enum ApprovalDetails {
    /// Everything being approved: the command, or the file and its change, then every other input the tool gets.
    /// Falls back to the whole tool input as JSON, so nothing is hidden.
    static func requestText(toolInput: [String: AnyCodable]?, fallback: String) -> String {
        guard var input = toolInput?.mapValues({ unwrap($0) }), !input.isEmpty else { return revealingHiddenCharacters(fallback) }

        func take(_ key: String) -> String? {
            guard let value = input[key] as? String, !value.isEmpty else { return nil }
            input[key] = nil
            return value
        }

        var sections: [String] = []
        if let command = take("command") ?? (input["command"] as? [String])?.joined(separator: " "), !command.isEmpty {
            input["command"] = nil
            // The agent's own summary of the command, shown apart from the request.
            input["description"] = nil
            input["justification"] = nil
            sections.append(command)
        } else {
            sections += ["file_path", "path", "notebook_path", "url", "pattern"].compactMap(take)
            let change = [take("old_string").map { prefixingLines(of: $0, with: "- ") },
                          take("new_string").map { prefixingLines(of: $0, with: "+ ") }].compactMap { $0 }
            if !change.isEmpty { sections.append(change.joined(separator: "\n")) }
            sections += ["content", "prompt"].compactMap(take)
        }

        guard !sections.isEmpty else { return revealingHiddenCharacters(json(input) ?? fallback) }
        // An explicit null can clear something, so it's shown too.
        let rest = input.sorted { $0.key < $1.key }
            .map { "\($0.key): \(($0.value as? String) ?? json($0.value) ?? String(describing: $0.value))" }
        if !rest.isEmpty { sections.append(rest.joined(separator: "\n")) }
        return revealingHiddenCharacters(sections.joined(separator: "\n\n"))
    }

    /// Spells out characters that are invisible or reorder text, which could make a request read as something else.
    static func revealingHiddenCharacters(_ text: String) -> String {
        var result = ""
        for character in text {
            let scalars = character.unicodeScalars
            // Joiners and variation selectors are how emoji are built.
            let isEmoji = scalars.first.map { !$0.isASCII && $0.properties.isEmoji } == true
            for scalar in scalars {
                if character == "\r\n" || scalar == "\n" || scalar == "\t" || (isEmoji && scalar == "\u{200D}") {
                    result.unicodeScalars.append(scalar)
                    continue
                }
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator:
                    result += String(format: "⟨U+%04X⟩", scalar.value)
                default:
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    private static func prefixingLines(of text: String, with prefix: String) -> String {
        text.components(separatedBy: "\n").map { prefix + $0 }.joined(separator: "\n")
    }

    private static func json(_ value: Any) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: [value],
            options: [.sortedKeys, .withoutEscapingSlashes]
        ), var text = String(data: data, encoding: .utf8) else { return nil }
        text.removeFirst()
        text.removeLast()
        return text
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
