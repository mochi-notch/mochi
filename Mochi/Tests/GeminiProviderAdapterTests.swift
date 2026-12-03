import XCTest
@testable import Mochi

final class GeminiProviderAdapterTests: XCTestCase {
    func testHooksInstallAndUninstallWithoutRemovingExistingHooks() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".gemini")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settings = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"hooks":{"BeforeAgent":[{"hooks":[{"type":"command","command":"local-hook"}]}]},"ui":{"theme":"Default"}}"#.utf8)
        try original.write(to: settings)

        let adapter = GeminiProviderAdapter(home: home, configuredHome: nil)
        XCTAssertTrue(adapter.installIfNeeded())
        XCTAssertTrue(adapter.isInstalled())
        let installed = try Data(contentsOf: settings)
        XCTAssertTrue(adapter.installIfNeeded())
        XCTAssertEqual(try Data(contentsOf: settings), installed)

        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "bak" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), original)

        adapter.uninstall()
        XCTAssertFalse(adapter.isInstalled())
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? NSDictionary
        XCTAssertEqual(restored, try JSONSerialization.jsonObject(with: original) as? NSDictionary)
    }

    func testGeminiAgentEventsProduceSessionUpdates() throws {
        let adapter = GeminiProviderAdapter(configuredHome: nil)
        let cases: [(String, NormalizedAgentEvent)] = [
            ("SessionStart", .sessionStarted), ("BeforeAgent", .userPromptSubmitted),
            ("AfterAgent", .stop), ("SessionEnd", .sessionEnded),
            ("PreToolUse", .preToolUse), ("PostToolUse", .postToolUse), ("Stop", .stop),
        ]
        for (name, expected) in cases {
            let data = try JSONSerialization.data(withJSONObject: [
                "provider": "gemini", "session_id": "sample", "cwd": "/tmp",
                "event": name, "status": "processing", "last_assistant_message": "Hello",
            ])
            let event = try XCTUnwrap(adapter.normalize(JSONDecoder().decode(AgentHookEnvelope.self, from: data)))
            XCTAssertEqual(event.provider, .gemini)
            XCTAssertEqual(event.event, expected)
            XCTAssertEqual(event.lastAssistantMessage, "Hello")
        }
    }
}
