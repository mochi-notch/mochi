import Foundation

/// Adds a silent observer alongside the default display, or chains the user's custom display.
nonisolated struct AntigravityStatusLineInstaller {
    private let settings: URL
    private let backup: URL
    private let script: URL
    private var prefix: String { HookFile.shellQuote(script.path) + " StatusLine" }

    init(home: URL) {
        settings = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        backup = AppPaths.supportDirectory(home: home).appendingPathComponent("antigravity-statusline-backup.json")
        script = AppPaths.supportDirectory(home: home).appendingPathComponent("hooks/mochi-antigravity-hook.sh")
    }

    private func owns(_ line: [String: Any]) -> Bool {
        guard let command = line["command"] as? String else { return false }
        return command == prefix || command.hasPrefix(prefix + " ")
    }

    func isInstalled() -> Bool {
        guard let data = try? Data(contentsOf: settings),
              let json = HookConfigJSON.editableObject(from: data),
              let line = json["statusLine"] as? [String: Any] else { return false }
        return owns(line) && line["enabled"] as? Bool != false
    }

    func install() throws -> Bool {
        let original = try readSettings()
        guard var json = HookConfigJSON.editableObject(from: original),
              json["statusLine"] == nil || json["statusLine"] is [String: Any] else { return false }
        var line = json["statusLine"] as? [String: Any] ?? [:]
        if owns(line) { return isInstalled() }
        let saved: [String: Any] = ["statusLine": json["statusLine"] ?? NSNull()]
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HookFile.writeConfig(JSONSerialization.data(withJSONObject: saved, options: [.sortedKeys]), to: backup)
        let previous = line["enabled"] as? Bool == false ? nil : line["command"] as? String
        line["type"] = "command"
        line["command"] = prefix + (previous.map { " " + HookFile.shellQuote($0) } ?? "")
        line["enabled"] = true
        if previous == nil { line["stack_with_default"] = true }
        json["statusLine"] = line
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try HookFile.writeConfig(JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]), to: settings)
        return true
    }

    func uninstall() throws {
        let original = try readSettings()
        guard var json = HookConfigJSON.editableObject(from: original),
              let line = json["statusLine"] as? [String: Any], owns(line),
              let saved = try? JSONSerialization.jsonObject(with: Data(contentsOf: backup)) as? [String: Any],
              let previous = saved["statusLine"] else { return }
        if previous is NSNull { json.removeValue(forKey: "statusLine") }
        else { json["statusLine"] = previous }
        try HookFile.writeConfig(JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]), to: settings)
    }

    private func readSettings() throws -> Data? {
        do { return try Data(contentsOf: settings) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
}
