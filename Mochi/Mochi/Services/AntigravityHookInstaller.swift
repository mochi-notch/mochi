import Foundation
import os.log

/// Antigravity has a named-hook schema, separate from Gemini CLI's settings.json.
nonisolated struct AntigravityHookInstaller {
    private static let logger = Logger(subsystem: "com.mktaher.mochi", category: "AntigravityHooks")
    private static let name = "mochi"
    private static let events = ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"]
    private let statusLine: AntigravityStatusLineInstaller
    private let directory: URL
    private let runtimeDirectory: URL
    private let script: URL
    private var config: URL { directory.appendingPathComponent("hooks.json") }
    private var command: String { HookFile.shellQuote(script.path) }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        statusLine = AntigravityStatusLineInstaller(home: home)
        directory = home.appendingPathComponent(".gemini/config", isDirectory: true)
        runtimeDirectory = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        script = AppPaths.supportDirectory(home: home).appendingPathComponent("hooks/mochi-antigravity-hook.sh")
    }

    func isAvailable() -> Bool {
        FileManager.default.fileExists(atPath: runtimeDirectory.path)
            || FileManager.default.fileExists(atPath: directory.path)
    }

    func isInstalled() -> Bool {
        guard statusLine.isInstalled(), HookFile.hasExecutablePermissions(at: script),
              let original = try? Data(contentsOf: config),
              let json = HookConfigJSON.editableObject(from: original),
              let definition = json[Self.name] as? [String: Any],
              definition["enabled"] as? Bool != false else { return false }
        return Self.events.allSatisfy { event in
            (definition[event] as? [[String: Any]])?.contains { handler in
                if event == "PreToolUse" || event == "PostToolUse" {
                    return (handler["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == eventCommand(event) } == true
                }
                return handler["command"] as? String == eventCommand(event)
            } == true
        }
    }

    func installIfNeeded() -> Bool {
        guard isAvailable() else { return false }
        do {
            let original = try readConfig()
            guard var json = HookConfigJSON.editableObject(from: original) else { return false }
            // Never overwrite a different hook that happens to use our name.
            if let existing = json[Self.name], !owns(existing) { return false }
            var definition: [String: Any] = [:]
            for event in Self.events {
                let handler: [String: Any] = ["type": "command", "command": eventCommand(event), "timeout": 2]
                definition[event] = (event == "PreToolUse" || event == "PostToolUse")
                    ? [["matcher": ".*", "hooks": [handler]]] : [handler]
            }
            // Tool events use matcher groups, unlike the lifecycle handlers above.
            json[Self.name] = definition
            guard let updated = HookConfigJSON.serialize(json, options: [.prettyPrinted, .sortedKeys]),
                  HookFile.installBundledScript(named: "mochi-antigravity-hook", to: script, agentName: "Antigravity", logger: Self.logger)
            else { return false }
            try writeConfig(updated, replacing: original)
            return try statusLine.install()
        } catch {
            Self.logger.error("Could not install Antigravity hooks: \(error.localizedDescription)")
            return false
        }
    }

    func uninstall() {
        do {
            try statusLine.uninstall()
            let original = try readConfig()
            guard var json = HookConfigJSON.editableObject(from: original),
                  let existing = json[Self.name], owns(existing) else { return }
            json.removeValue(forKey: Self.name)
            guard let updated = HookConfigJSON.serialize(json, options: [.prettyPrinted, .sortedKeys]) else { return }
            try writeConfig(updated, replacing: original)
        } catch {
            Self.logger.error("Could not remove Antigravity hooks: \(error.localizedDescription)")
        }
    }

    private func eventCommand(_ event: String) -> String { command + " " + event }

    private func owns(_ value: Any) -> Bool {
        guard let definition = value as? [String: Any],
              Set(definition.keys).isSubset(of: Set(Self.events + ["enabled"])) else { return false }
        return Self.events.allSatisfy { event in
            guard let handlers = definition[event] as? [[String: Any]], handlers.count == 1 else { return false }
            let handler = handlers[0]
            if event == "PreToolUse" || event == "PostToolUse" {
                let nested = handler["hooks"] as? [[String: Any]]
                return nested?.count == 1 && nested?[0]["command"] as? String == eventCommand(event)
            }
            return handler["command"] as? String == eventCommand(event)
        }
    }

    private func readConfig() throws -> Data? {
        do { return try Data(contentsOf: config) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func writeConfig(_ updated: Data, replacing original: Data?) throws {
        guard original != updated else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let original {
            try HookFile.writeConfig(original, to: directory.appendingPathComponent("hooks.mochi-\(UUID().uuidString).bak"))
        }
        try HookFile.writeConfig(updated, to: config)
    }
}
