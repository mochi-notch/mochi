import Foundation
import os.log

nonisolated private let codexHookLogger = Logger(subsystem: "com.mktaher.mochi", category: "CodexHookInstaller")

struct CodexHookInstaller {
    nonisolated private static let hookScriptName = "mochi-codex-hook.sh"
    nonisolated private static let hooksJSONWritingOptions: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]

    nonisolated static var codexDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    nonisolated static var hooksJSONURL: URL {
        codexDirectoryURL.appendingPathComponent("hooks.json")
    }

    nonisolated static var configURL: URL {
        codexDirectoryURL.appendingPathComponent("config.toml")
    }

    nonisolated static var hooksDirectoryURL: URL {
        codexDirectoryURL.appendingPathComponent("hooks", isDirectory: true)
    }

    nonisolated static var hookScriptURL: URL {
        hooksDirectoryURL.appendingPathComponent(hookScriptName)
    }

    nonisolated static var hookCommand: String {
        hookCommand(forScriptAt: hookScriptURL.path)
    }

    /// Codex runs this through a shell. An ordinary path stays as it is, because Codex asks the user to approve
    /// the hook again whenever the command changes.
    nonisolated static func hookCommand(forScriptAt path: String) -> String {
        let isPlain = path.unicodeScalars.allSatisfy { !$0.isASCII || plainPathCharacters.contains($0) }
        return isPlain ? path : HookFile.shellQuote(path)
    }

    private nonisolated static let plainPathCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+@%:,="))

    @discardableResult
    nonisolated static func installIfNeeded() -> Bool {
        let fileManager = FileManager.default

        guard codexDirectoryExists(fileManager: fileManager, directoryURL: codexDirectoryURL) else {
            codexHookLogger.warning("Codex not installed (config dir not found at \(codexDirectoryURL.path, privacy: .public))")
            return false
        }

        guard HookFile.installBundledScript(
            named: "mochi-codex-hook",
            to: hookScriptURL,
            agentName: "Codex",
            logger: codexHookLogger
        ) else { return false }

        return updateHookConfigs(hooksJSONAt: hooksJSONURL, configAt: configURL, command: hookCommand)
    }

    nonisolated static func updateHookConfigs(hooksJSONAt hooksURL: URL, configAt configURL: URL, command: String) -> Bool {
        // Enabling hooks while hooks.json is unreadable would have Codex load the broken file.
        guard updateHooksJSON(at: hooksURL, command: command) else { return false }
        return updateConfig(at: configURL)
    }

    nonisolated static func uninstall() {
        try? FileManager.default.removeItem(at: hookScriptURL)

        HookConfigJSON.pruneManagedHooks(
            inConfigAt: hooksJSONURL,
            fileDescription: "Codex hooks.json",
            isManaged: isManagedCommand,
            options: hooksJSONWritingOptions,
            logger: codexHookLogger
        )
    }

    nonisolated static func removeManagedHooksJSON(from existingData: Data?) -> Data? {
        HookConfigJSON.removeManagedHooks(from: existingData, isManaged: isManagedCommand, options: hooksJSONWritingOptions)
    }

    nonisolated static func upsertHooksJSON(from existingData: Data?, command: String) -> Data? {
        guard var json = HookConfigJSON.editableObject(from: existingData) else { return nil }

        let desiredHookEvents: [String: [[String: Any]]] = [
            "SessionStart": [makeHookGroup(matcher: "startup|resume", command: command)],
            "UserPromptSubmit": [makeHookGroup(matcher: nil, command: command)],
            "PreToolUse": [makeHookGroup(matcher: nil, command: command)],
            "PermissionRequest": [makeHookGroup(matcher: nil, command: command, timeout: 310)],
            "PostToolUse": [makeHookGroup(matcher: nil, command: command)],
            "Interrupt": [makeHookGroup(matcher: nil, command: command, timeout: 1)],
            "Stop": [makeHookGroup(matcher: nil, command: command, timeout: 30)],
        ]

        guard var hooks = HookConfigJSON.editableHooks(in: json, events: desiredHookEvents.keys) else { return nil }

        for (event, desiredEntries) in desiredHookEvents {
            let existingEntries = hooks[event] as? [[String: Any]] ?? []
            hooks[event] = HookConfigJSON.pruneManagedHooks(from: existingEntries, isManaged: isManagedCommand) + desiredEntries
        }

        json["hooks"] = hooks

        return HookConfigJSON.serialize(json, options: hooksJSONWritingOptions)
    }

    nonisolated private static func isManagedCommand(_ command: String) -> Bool {
        command.contains(hookScriptName)
    }

    private nonisolated static let featureLine = "hooks = true"
    private nonisolated static let hooksKeyPattern = #"(?m)^[ \t]*hooks[ \t]*=[^\r\n]*"#
    private nonisolated static let legacyKeyPattern = #"(?m)^[ \t]*codex_hooks[ \t]*=[^\r\n]*"#
    private nonisolated static let legacyKeyLinePattern = #"(?m)^[ \t]*codex_hooks[ \t]*=[^\r\n]*\r?\n?"#
    private nonisolated static let featuresHeaderPattern = #"(?m)^[ \t]*\[[ \t]*features[ \t]*\][ \t]*(#[^\r\n]*)?\r?$"#
    private nonisolated static let enabledPattern = #"(?m)^[ \t]*hooks[ \t]*=[ \t]*true[ \t]*(#[^\r\n]*)?\r?$"#
    private nonisolated static let anyHeaderPattern = #"(?m)^[ \t]*\["#
    private nonisolated static let dottedFeatureLinePattern = #"(?m)^[ \t]*features[ \t]*\.[^\r\n]*"#
    private nonisolated static let dottedHooksPattern = #"(?m)^[ \t]*features[ \t]*\.[ \t]*(codex_)?hooks[ \t]*=[^\r\n]*"#
    private nonisolated static let dottedEnabledPattern =
        #"(?m)^[ \t]*features[ \t]*\.[ \t]*hooks[ \t]*=[ \t]*true[ \t]*(#[^\r\n]*)?\r?$"#
    private nonisolated static let inlineEnabledPattern =
        #"(?m)^[ \t]*features[ \t]*=[ \t]*\{([^\r\n]*,)?[ \t]*hooks[ \t]*=[ \t]*true[ \t]*[,}]"#
    /// `features = { … }`, or the name in quotes: valid TOML this line-based edit can't add to.
    private nonisolated static let unsupportedFeaturesPattern =
        #"(?m)^[ \t]*(features[ \t]*=|\[?[ \t]*["']features["'])"#
    private nonisolated static let multilineStringPattern = #"(?:"{3})[\s\S]*?"{3}|'{3}[\s\S]*?'{3}"#
    private nonisolated static let settingLikeLinePattern = #"(?m)^[ \t]*(\[|features|hooks|codex_hooks)"#

    /// Nil when the config is written in a way this can't edit without risking an invalid file.
    nonisolated static func upsertFeatureFlag(in existingContents: String?) -> String? {
        var text = existingContents ?? ""
        guard !isFeatureEnabled(in: text) || hasLegacyKey(in: text) else { return text }
        guard !hasMisleadingMultilineString(text) else { return nil }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"

        guard let section = featuresSectionBodyRange(in: &text) else {
            let root = rootRange(of: text)
            guard text[root].range(of: unsupportedFeaturesPattern, options: .regularExpression) == nil,
                  text.range(of: #"(?m)^[ \t]*\[[ \t]*["']features["'][ \t]*\]"#, options: .regularExpression) == nil else { return nil }
            if let updated = upsertDottedFeatureFlag(in: text, root: root, newline: newline) { return updated }
            if !text.isEmpty && !text.hasSuffix("\n") && !text.hasSuffix("\r\n") {
                text += newline
            }
            return text + "\(newline)[features]\(newline)\(featureLine)\(newline)"
        }

        var body = String(text[section])
        if let range = body.range(of: hooksKeyPattern, options: .regularExpression) {
            body.replaceSubrange(range, with: featureLine)
            body = body.replacingOccurrences(of: legacyKeyLinePattern, with: "", options: .regularExpression)
        } else if let range = body.range(of: legacyKeyPattern, options: .regularExpression) {
            body.replaceSubrange(range, with: featureLine)
        } else {
            body = "\(featureLine)\(newline)" + body
        }
        text.replaceSubrange(section, with: body)
        return text
    }

    /// TOML allows a table to be written as dotted keys or as a `[features]` section, never both.
    private nonisolated static func upsertDottedFeatureFlag(
        in text: String, root: Range<String.Index>, newline: String
    ) -> String? {
        var updated = text
        if let range = text.range(of: dottedHooksPattern, options: .regularExpression, range: root) {
            updated.replaceSubrange(range, with: "features.\(featureLine)")
            return updated
        }
        guard let range = text.range(of: dottedFeatureLinePattern, options: .regularExpression, range: root) else { return nil }
        updated.insert(contentsOf: "features.\(featureLine)\(newline)", at: range.lowerBound)
        return updated
    }

    /// Everything before the first table, where top-level keys live.
    private nonisolated static func rootRange(of text: String) -> Range<String.Index> {
        text.startIndex..<(text.range(of: anyHeaderPattern, options: .regularExpression)?.lowerBound ?? text.endIndex)
    }

    private nonisolated static func hasLegacyKey(in text: String) -> Bool {
        var text = text
        guard let section = featuresSectionBodyRange(in: &text) else { return false }
        return text[section].range(of: legacyKeyPattern, options: .regularExpression) != nil
    }

    /// True when a multi-line string holds a line that reads like a table or setting this edit looks for.
    private nonisolated static func hasMisleadingMultilineString(_ text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: multilineStringPattern, options: .regularExpression, range: searchRange) {
            if text[range].range(of: settingLikeLinePattern, options: .regularExpression) != nil { return true }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }

    private nonisolated static func featuresSectionBodyRange(in text: inout String) -> Range<String.Index>? {
        guard let header = text.range(of: featuresHeaderPattern, options: .regularExpression) else {
            return nil
        }
        guard let newlineIndex = text[header.upperBound...].utf8.firstIndex(of: UInt8(ascii: "\n")) else {
            text.insert("\n", at: header.upperBound)
            return featuresSectionBodyRange(in: &text)
        }
        let bodyStart = text.utf8.index(after: newlineIndex)
        let bodyEnd = text[bodyStart...].range(of: anyHeaderPattern, options: .regularExpression)?.lowerBound
            ?? text.endIndex
        return bodyStart..<bodyEnd
    }

    nonisolated static func isHookInstalled(in hooksData: Data?) -> Bool {
        HookConfigJSON.containsManagedHook(in: hooksData, isManaged: isManagedCommand)
    }

    nonisolated static func isFeatureEnabled(in configContents: String?) -> Bool {
        guard var text = configContents else { return false }
        if let section = featuresSectionBodyRange(in: &text) {
            return text[section].range(of: enabledPattern, options: .regularExpression) != nil
        }
        let root = text[rootRange(of: text)]
        return root.range(of: dottedEnabledPattern, options: .regularExpression) != nil
            || root.range(of: inlineEnabledPattern, options: .regularExpression) != nil
    }

    /// True when only the user can turn hooks on, because Mochi can't safely edit their config.
    nonisolated static func needsManualFeatureFlag(configAt url: URL = configURL) -> Bool {
        guard let data = try? HookFile.readExisting(at: url), let contents = String(data: data, encoding: .utf8) else { return false }
        return upsertFeatureFlag(in: contents) == nil
    }

    nonisolated static func isInstalled() -> Bool {
        let hooksData = try? Data(contentsOf: hooksJSONURL)
        let configContents = try? String(contentsOf: configURL, encoding: .utf8)
        return isHookInstalled(in: hooksData) && isFeatureEnabled(in: configContents)
    }

    nonisolated static func codexDirectoryExists(
        fileManager: FileManager = .default,
        directoryURL: URL = codexDirectoryURL
    ) -> Bool {
        fileManager.fileExists(atPath: directoryURL.path)
    }

    nonisolated private static func makeHookGroup(
        matcher: String?,
        command: String,
        timeout: Int? = nil
    ) -> [String: Any] {
        var hook: [String: Any] = [
            "type": "command",
            "command": command,
        ]
        if let timeout {
            hook["timeout"] = timeout
        }

        var group: [String: Any] = [
            "hooks": [hook]
        ]
        if let matcher, !matcher.isEmpty {
            group["matcher"] = matcher
        }

        return group
    }

    nonisolated static func updateHooksJSON(at url: URL, command: String) -> Bool {
        let existingData: Data?
        do {
            existingData = try HookFile.readExisting(at: url)
        } catch {
            codexHookLogger.error("Skipped updating Codex hooks.json: the existing file could not be read")
            return false
        }

        guard let data = upsertHooksJSON(from: existingData, command: command) else {
            codexHookLogger.error("Skipped updating Codex hooks.json: existing file is not valid JSON")
            return false
        }

        guard data != existingData else { return true }

        do {
            try HookFile.writeConfig(data, to: url)
            return true
        } catch {
            codexHookLogger.error("Failed to write Codex hooks.json: \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static func updateConfig(at url: URL) -> Bool {
        let existingContents: String?
        do {
            existingContents = try HookFile.readExisting(at: url).map { data in
                guard let contents = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
                return contents
            }
        } catch {
            codexHookLogger.error("Skipped updating Codex config.toml: the existing file could not be read")
            return false
        }
        guard let updatedContents = upsertFeatureFlag(in: existingContents) else {
            codexHookLogger.error("Skipped updating Codex config.toml: its features setting can't be edited safely")
            return false
        }

        guard updatedContents != existingContents else { return true }

        do {
            try HookFile.writeConfig(Data(updatedContents.utf8), to: url)
            return true
        } catch {
            codexHookLogger.error("Failed to write Codex config.toml: \(error.localizedDescription)")
            return false
        }
    }
}
