import XCTest
@testable import Mochi

final class AntigravityHookInstallerTests: XCTestCase {
    func testInstallIsIdempotentAndPreservesOtherNamedHooks() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".gemini/config")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = directory.appendingPathComponent("hooks.json")
        let original = Data(#"{"local-linter":{"PostToolUse":[{"matcher":"write_file","hooks":[{"command":"local-lint"}]}]}}"#.utf8)
        try original.write(to: config)
        let installer = AntigravityHookInstaller(home: home)
        XCTAssertTrue(installer.installIfNeeded())
        XCTAssertTrue(installer.isInstalled())
        let installed = try Data(contentsOf: config)
        XCTAssertTrue(installer.installIfNeeded())
        XCTAssertEqual(try Data(contentsOf: config), installed)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "bak" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), original)
        installer.uninstall()
        XCTAssertFalse(installer.isInstalled())
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: original) as? NSDictionary)
    }

    func testCustomStatusLineIsChainedAndRestoredWithOtherSettingsIntact() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settings = directory.appendingPathComponent("settings.json")
        let original = Data(#"{"theme":"dark","statusLine":{"command":"printf custom","padding":2}}"#.utf8)
        try original.write(to: settings)
        let installer = AntigravityStatusLineInstaller(home: home)
        XCTAssertTrue(try installer.install())
        XCTAssertTrue(installer.isInstalled())
        let first = try Data(contentsOf: settings)
        XCTAssertTrue(try installer.install())
        XCTAssertEqual(try Data(contentsOf: settings), first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: first) as? [String: Any])
        let line = try XCTUnwrap(json["statusLine"] as? [String: Any])
        XCTAssertTrue((line["command"] as? String)?.contains("printf custom") == true)
        XCTAssertEqual(line["padding"] as? Int, 2)
        XCTAssertEqual(json["theme"] as? String, "dark")
        try installer.uninstall()
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: original) as? NSDictionary)
    }

    func testDoesNotOverwriteInvalidConfigOrAnotherMochiNamedHook() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appendingPathComponent(".gemini/config")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = directory.appendingPathComponent("hooks.json")
        for text in ["invalid json", #"{"mochi":{"Stop":[{"command":"somebody-elses-hook"}]}}"#] {
            let original = Data(text.utf8)
            try original.write(to: config)
            let installer = AntigravityHookInstaller(home: home)
            XCTAssertFalse(installer.installIfNeeded())
            installer.uninstall()
            XCTAssertEqual(try Data(contentsOf: config), original)
        }
    }

    func testFreshAntigravityInstallDoesNotCreateLegacyGeminiSettings() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".gemini/antigravity-cli"), withIntermediateDirectories: true)
        let adapter = GeminiProviderAdapter(home: home, configuredHome: nil)
        XCTAssertTrue(adapter.isProviderAvailable())
        XCTAssertTrue(adapter.installIfNeeded())
        XCTAssertTrue(adapter.isInstalled())
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/settings.json").path))
    }
}
