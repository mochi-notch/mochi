import Foundation
import os.log

nonisolated struct GeminiProviderAdapter: AgentProviderAdapter {
    let provider: AgentProvider = .gemini

    private static let logger = Logger(subsystem: "com.mktaher.mochi", category: "GeminiHooks")
    private static let events: Set<String> = ["SessionStart", "BeforeAgent", "AfterAgent", "SessionEnd"]
    private static let format: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]

    private let antigravity: AntigravityHookInstaller
    private let directory: URL
    private let script: URL

    init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        configuredHome: String? = ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"]
    ) {
        antigravity = AntigravityHookInstaller(home: home)
        let parent = configuredHome.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } ?? home
        directory = parent.appendingPathComponent(".gemini", isDirectory: true)
        script = AppPaths.supportDirectory(home: home).appendingPathComponent("hooks/mochi-gemini-hook.sh")
    }

    private var config: URL { directory.appendingPathComponent("settings.json") }
    private var command: String { HookFile.shellQuote(script.path) }

    private var needsLegacyHooks: Bool {
        FileManager.default.fileExists(atPath: config.path) || !antigravity.isAvailable()
    }

    func isProviderAvailable() -> Bool { antigravity.isAvailable() || isLegacyAvailable() }

    func isInstalled() -> Bool {
        isProviderAvailable()
            && (!antigravity.isAvailable() || antigravity.isInstalled())
            && (!needsLegacyHooks || isLegacyInstalled())
    }

    func installIfNeeded() -> Bool {
        guard isProviderAvailable() else { return false }
        let agyInstalled = !antigravity.isAvailable() || antigravity.installIfNeeded()
        let legacyInstalled = !needsLegacyHooks || installLegacyIfNeeded()
        return agyInstalled && legacyInstalled
    }

    func uninstall() {
        antigravity.uninstall()
        uninstallLegacy()
    }

    private func isLegacyAvailable() -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func isLegacyInstalled() -> Bool {
        guard HookFile.hasExecutablePermissions(at: script),
              let data = try? Data(contentsOf: config),
              let json = HookConfigJSON.editableObject(from: data),
              let hooks = json["hooks"] as? [String: Any] else { return false }

        return Self.events.allSatisfy { event in
            let groups = hooks[event] as? [[String: Any]] ?? []
            return groups.contains { group in
                (group["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String) == command } == true
            }
        }
    }

    func configureForLaunch() {}

    private func installLegacyIfNeeded() -> Bool {
        guard isLegacyAvailable() else { return false }
        do {
            let original = try readConfig()
            guard var json = HookConfigJSON.editableObject(from: original),
                  json["hooks"] == nil || json["hooks"] is [String: Any] else { return false }
            var hooks = json["hooks"] as? [String: Any] ?? [:]
            for event in Self.events {
                guard hooks[event] == nil || hooks[event] is [[String: Any]] else { return false }
                let groups = hooks[event] as? [[String: Any]] ?? []
                var retained = HookConfigJSON.pruneManagedHooks(from: groups) { $0 == command }
                retained.append(["hooks": [["type": "command", "name": "mochi", "command": command, "timeout": 1500]]])
                hooks[event] = retained
            }
            json["hooks"] = hooks
            guard let updated = HookConfigJSON.serialize(json, options: Self.format),
                  HookFile.installBundledScript(named: "mochi-gemini-hook", to: script, agentName: "Gemini", logger: Self.logger)
            else { return false }
            try writeConfig(updated, replacing: original)
            return true
        } catch {
            Self.logger.error("Could not install Gemini CLI hooks: \(error.localizedDescription)")
            return false
        }
    }

    private func uninstallLegacy() {
        do {
            let original = try readConfig()
            guard HookConfigJSON.containsManagedHook(in: original, isManaged: { $0 == command }),
                  let updated = HookConfigJSON.removeManagedHooks(
                    from: original, isManaged: { $0 == command }, options: Self.format
                  ) else { return }
            try writeConfig(updated, replacing: original)
        } catch {
            Self.logger.error("Could not remove Gemini CLI hooks: \(error.localizedDescription)")
        }
    }

    private func readConfig() throws -> Data? {
        do { return try Data(contentsOf: config) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func writeConfig(_ updated: Data, replacing original: Data?) throws {
        guard original != updated else { return }
        if let original {
            let backup = directory.appendingPathComponent("settings.mochi-\(UUID().uuidString).bak")
            try HookFile.writeConfig(original, to: backup)
        }
        try HookFile.writeConfig(updated, to: config)
    }

    func normalize(_ envelope: AgentHookEnvelope) -> HookEvent? {
        guard !envelope.sessionId.isEmpty else { return nil }
        let event: NormalizedAgentEvent
        switch envelope.event {
        case "SessionStart": event = .sessionStarted
        case "BeforeAgent": event = .userPromptSubmitted
        case "PreToolUse": event = .preToolUse
        case "PostToolUse", "StatusLine": event = .postToolUse
        case "Stop": event = .stop
        case "AfterAgent": event = .stop
        case "SessionEnd": event = .sessionEnded
        default: return nil
        }
        return HookEvent(
            provider: .gemini, rawSessionId: envelope.sessionId, transcriptPath: nil,
            cwd: envelope.cwd, event: event, status: envelope.status,
            tool: envelope.tool, toolInput: envelope.toolInput, toolUseId: envelope.toolUseId,
            userPrompt: envelope.userPrompt, interactive: true,
            lastAssistantMessage: envelope.lastAssistantMessage, antigravityStatus: envelope.antigravityStatus
        )
    }
}
