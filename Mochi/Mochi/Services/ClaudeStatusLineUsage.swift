import Foundation
import os

nonisolated private let logger = Logger(subsystem: "com.mktaher.mochi", category: "ClaudeStatusLineUsage")

/// Claude Code hands its status line the subscription usage it already knows
/// (5-hour and 7-day percentages plus reset times). A tiny status line script saves
/// that to a file, and Mochi reads it, so usage works without any web request and
/// without Anthropic's usage endpoint, which rate-limits aggressively.
nonisolated enum ClaudeStatusLineUsage {
    struct Snapshot: Equatable {
        let session: QuotaPeriod?
        let weekly: QuotaPeriod?
        let savedAt: Date
    }

    /// Unit tests drive the network path with fakes; real snapshots on disk must not leak in.
    static let isEnabled = NSClassFromString("XCTestCase") == nil

    static var supportDirectory: URL {
        AppPaths.supportDirectory()
    }

    static var snapshotURL: URL { supportDirectory.appendingPathComponent("claude-rate-limits.json") }
    static var scriptURL: URL { supportDirectory.appendingPathComponent("hooks/mochi-statusline.sh") }
    static var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    // MARK: Reading

    /// Claude Code only rewrites the file while its status line is drawing. Past this age the numbers
    /// are probably out of date, so Mochi asks the usage endpoint instead.
    static let maxAge: TimeInterval = 10 * 60

    static func read(now: Date = Date()) -> Snapshot? {
        guard isEnabled, let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return freshSnapshot(from: data, now: now)
    }

    /// The saved usage, or nil when it is missing, unreadable, or older than `maxAge`.
    static func freshSnapshot(from data: Data, now: Date = Date()) -> Snapshot? {
        guard let snapshot = parse(data, now: now), isFresh(snapshot, now: now) else { return nil }
        return snapshot
    }

    static func isFresh(_ snapshot: Snapshot, now: Date = Date()) -> Bool {
        now.timeIntervalSince(snapshot.savedAt) <= maxAge
    }

    static func parse(_ data: Data, now: Date = Date()) -> Snapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limits"] as? [String: Any] else { return nil }
        let savedAt = (root["saved_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? .distantPast

        func period(_ key: String) -> QuotaPeriod? {
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            let resetsAt = (window["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            // Once the window has reset, nothing has been used in the new one yet.
            if let resetsAt, resetsAt <= now {
                return QuotaPeriod(utilization: 0, resetDate: nil)
            }
            return QuotaPeriod(utilization: used.rounded(), resetDate: resetsAt)
        }

        let session = period("five_hour")
        let weekly = period("seven_day")
        guard session != nil || weekly != nil else { return nil }
        return Snapshot(session: session, weekly: weekly, savedAt: savedAt)
    }

    // MARK: Installing

    static let scriptContents = """
    #!/bin/sh
    # Mochi status line: saves the usage numbers Claude Code passes in, for the notch.
    # Prints nothing, so Claude Code's own display is unchanged. Nothing leaves this Mac.
    OUT="$HOME/Library/Application Support/Mochi/claude-rate-limits.json"
    exec /usr/bin/python3 -I -c '
    import json, os, sys, tempfile, time
    try:
        data = json.load(sys.stdin)
    except Exception:
        sys.exit(0)
    limits = data.get("rate_limits")
    if not limits:
        sys.exit(0)
    out = sys.argv[1]
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(out), prefix=".claude-rate-limits-")
    with os.fdopen(fd, "w") as f:
        json.dump({"saved_at": time.time(), "rate_limits": limits}, f)
    os.replace(tmp, out)
    ' "$OUT"

    """

    /// Writes the script and points Claude Code's status line at it, unless the user
    /// already has a status line of their own (then it is left alone).
    static func installIfNeeded() {
        guard isEnabled else { return }
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: scriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let existing = try? String(contentsOf: scriptURL, encoding: .utf8)
            if existing != scriptContents {
                try scriptContents.write(to: scriptURL, atomically: true, encoding: .utf8)
            }
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            logger.error("Could not write status line script: \(error.localizedDescription, privacy: .public)")
            return
        }

        install(settingsURL: claudeSettingsURL, command: command)
    }

    private static var command: String { HookFile.shellQuote(scriptURL.path) }

    /// True when the settings point at Mochi's status line afterwards.
    @discardableResult
    static func install(settingsURL: URL, command: String) -> Bool {
        updateSettings(at: settingsURL) { settings in
            if let existing = settings["statusLine"], !(existing is NSNull) {
                guard isMochis(existing, command: command) else {
                    logger.info("Leaving the existing Claude Code status line in place")
                    return nil
                }
                return settings
            }
            var updated = settings
            updated["statusLine"] = ["type": "command", "command": command, "padding": 0]
            return updated
        }
    }

    /// Takes Mochi's status line out again; one the user set themselves stays.
    static func uninstall(settingsURL: URL, command: String = Self.command) {
        updateSettings(at: settingsURL) { settings in
            guard isMochis(settings["statusLine"], command: command) else { return nil }
            var updated = settings
            updated["statusLine"] = nil
            return updated
        }
    }

    private static func isMochis(_ statusLine: Any?, command: String) -> Bool {
        (statusLine as? [String: Any])?["command"] as? String == command
    }

    /// Writes what `transform` returns, unless it is nil or changes nothing. False when it is nil or the write fails.
    @discardableResult
    private static func updateSettings(at url: URL, transform: ([String: Any]) -> [String: Any]?) -> Bool {
        do {
            guard let data = try HookFile.readExisting(at: url),
                  let settings = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let updated = transform(settings) else { return false }
            guard !NSDictionary(dictionary: settings).isEqual(to: updated) else { return true }
            let output = try JSONSerialization.data(
                withJSONObject: updated,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try HookFile.writeConfig(output, to: url)
            return true
        } catch {
            logger.error("Left Claude settings.json unchanged: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
