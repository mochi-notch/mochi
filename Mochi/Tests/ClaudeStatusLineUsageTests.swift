import XCTest
@testable import Mochi

final class ClaudeStatusLineUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshotData(savedMinutesAgo minutes: Double?) -> Data {
        var root: [String: Any] = [
            "rate_limits": [
                "five_hour": ["used_percentage": 11, "resets_at": now.timeIntervalSince1970 + 3600],
                "seven_day": ["used_percentage": 17, "resets_at": now.timeIntervalSince1970 + 86_400],
            ],
        ]
        if let minutes { root["saved_at"] = now.timeIntervalSince1970 - minutes * 60 }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testRecentSnapshotIsUsed() throws {
        let snapshot = try XCTUnwrap(ClaudeStatusLineUsage.freshSnapshot(from: snapshotData(savedMinutesAgo: 2), now: now))
        XCTAssertEqual(snapshot.session?.utilization, 11)
        XCTAssertEqual(snapshot.weekly?.utilization, 17)
    }

    /// Regression: a file Claude Code stopped updating hours ago froze the notch's usage.
    func testStaleSnapshotIsIgnoredSoTheEndpointIsAsked() {
        XCTAssertNil(ClaudeStatusLineUsage.freshSnapshot(from: snapshotData(savedMinutesAgo: 232), now: now))
        XCTAssertNotNil(ClaudeStatusLineUsage.parse(snapshotData(savedMinutesAgo: 232), now: now))
    }

    func testSnapshotWithoutSaveTimeIsTreatedAsStale() {
        XCTAssertNil(ClaudeStatusLineUsage.freshSnapshot(from: snapshotData(savedMinutesAgo: nil), now: now))
    }

    func testFreshnessBoundary() throws {
        let edge = try XCTUnwrap(ClaudeStatusLineUsage.parse(snapshotData(savedMinutesAgo: 10), now: now))
        XCTAssertTrue(ClaudeStatusLineUsage.isFresh(edge, now: now))
        let past = try XCTUnwrap(ClaudeStatusLineUsage.parse(snapshotData(savedMinutesAgo: 10.5), now: now))
        XCTAssertFalse(ClaudeStatusLineUsage.isFresh(past, now: now))
    }

    // MARK: Installing

    private func makeSettings(_ json: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("settings.json")
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private func settings(at url: URL) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testInstallKeepsASymlinkedSettingsFileAndItsPermissions() throws {
        let real = try makeSettings(#"{"model": "opus"}"#)
        let link = real.deletingLastPathComponent().appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        XCTAssertTrue(ClaudeStatusLineUsage.install(settingsURL: link, command: "mochi"))

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertEqual((try settings(at: real)["statusLine"] as? [String: Any])?["command"] as? String, "mochi")
        XCTAssertEqual(try settings(at: real)["model"] as? String, "opus")
        let permissions = try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
    }

    func testUninstallRemovesOnlyMochisStatusLine() throws {
        let url = try makeSettings(#"{"model": "opus"}"#)
        XCTAssertTrue(ClaudeStatusLineUsage.install(settingsURL: url, command: "mochi"))
        ClaudeStatusLineUsage.uninstall(settingsURL: url, command: "mochi")
        XCTAssertNil(try settings(at: url)["statusLine"])
        XCTAssertEqual(try settings(at: url)["model"] as? String, "opus")

        let own = try makeSettings(#"{"statusLine": {"type": "command", "command": "mine"}}"#)
        let original = try Data(contentsOf: own)
        XCTAssertFalse(ClaudeStatusLineUsage.install(settingsURL: own, command: "mochi"))
        ClaudeStatusLineUsage.uninstall(settingsURL: own, command: "mochi")
        XCTAssertEqual(try Data(contentsOf: own), original)
    }

    func testInstallLeavesUnreadableSettingsAlone() throws {
        let url = try makeSettings("{ not json")
        XCTAssertFalse(ClaudeStatusLineUsage.install(settingsURL: url, command: "mochi"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ not json")
    }

    func testStatusLineScriptSavesUsagePrivately() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let support = home.appendingPathComponent("Library/Application Support/Mochi")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ClaudeStatusLineUsage.scriptContents]
        process.environment = ["HOME": home.path]
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"rate_limits": {"five_hour": {"used_percentage": 5}}}"#.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["claude-rate-limits.json"])
        let saved = try Data(contentsOf: support.appendingPathComponent("claude-rate-limits.json"))
        XCTAssertEqual(ClaudeStatusLineUsage.parse(saved, now: now)?.session?.utilization, 5)
    }
}
