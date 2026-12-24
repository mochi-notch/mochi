import Foundation
import XCTest
@testable import Mochi

final class CodexHookInstallerTests: XCTestCase {
    private static let hookCommand = "/tmp/mochi-codex-hook.sh"
    // Truncated mid-object, like a hand edit saved halfway.
    private static let invalidHooksJSON = Data(#"{"hooks": {"Stop": ["#.utf8)

    private static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testUpsertHooksJSONReturnsNilForInvalidExistingJSON() {
        XCTAssertNil(CodexHookInstaller.upsertHooksJSON(from: Self.invalidHooksJSON, command: Self.hookCommand))
    }

    func testUpsertFeatureFlagKeepsTheConfigValidHoweverFeaturesIsWritten() {
        let cases: [(String, String?)] = [
            ("features.web = true\n", "features.hooks = true\nfeatures.web = true\n"),
            ("features.web = true", "features.hooks = true\nfeatures.web = true"),
            ("features.hooks = false\n\n[mcp]\nx = 1\n", "features.hooks = true\n\n[mcp]\nx = 1\n"),
            ("features.codex_hooks = true\n", "features.hooks = true\n"),
            ("[mcp]\nfeatures.x = 1\n", "[mcp]\nfeatures.x = 1\n\n[features]\nhooks = true\n"),
            ("[ features ]\nweb = true\n", "[ features ]\nhooks = true\nweb = true\n"),
            ("a = 1\r\n[features]\r\nweb = true\r\n", "a = 1\r\n[features]\r\nhooks = true\r\nweb = true\r\n"),
            ("features = { hooks = true }\n", "features = { hooks = true }\n"),
            ("features = { web = true }\n", nil),
            ("\"features\".web = true\n", nil),
            ("[\"features\"]\nweb = true\n", nil),
            ("x = \"\"\"\n[features]\n\"\"\"\n", nil),
            ("x = \"\"\"\nBe brief.\n\"\"\"\n[features]\nweb = true\n", "x = \"\"\"\nBe brief.\n\"\"\"\n[features]\nhooks = true\nweb = true\n"),
        ]
        for (config, expected) in cases {
            let updated = CodexHookInstaller.upsertFeatureFlag(in: config)
            XCTAssertEqual(updated, expected, config)
            if expected != nil { XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: updated), config) }
        }
    }

    func testUpdateConfigLeavesAFileItCannotReadOrEditAlone() throws {
        let url = try Self.makeTemporaryDirectory().appendingPathComponent("config.toml")
        for original in [Data("model = \"caf".utf8) + Data([0xE9, 0x22, 0x0A]), Data("features = { web = true }\n".utf8)] {
            try original.write(to: url)
            XCTAssertFalse(CodexHookInstaller.updateConfig(at: url))
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
        XCTAssertTrue(CodexHookInstaller.needsManualFeatureFlag(configAt: url))
    }

    func testUpdateHooksJSONLeavesAnUnreadableFileAlone() throws {
        let url = try Self.makeTemporaryDirectory().appendingPathComponent("hooks.json")
        let original = Data(#"{"mine": 1}"#.utf8)
        try original.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)

        XCTAssertFalse(CodexHookInstaller.updateHooksJSON(at: url, command: Self.hookCommand))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testUpsertHooksJSONReturnsNilForHooksItDoesNotRecognise() {
        for config in [#"{"hooks": "off"}"#, #"{"hooks": {"Stop": "x"}}"#] {
            XCTAssertNil(CodexHookInstaller.upsertHooksJSON(from: Data(config.utf8), command: Self.hookCommand))
            XCTAssertNil(HookInstaller.upsertHookSettings(from: Data(config.utf8), command: Self.hookCommand))
        }
        XCTAssertNotNil(CodexHookInstaller.upsertHooksJSON(from: Data(#"{"hooks": null}"#.utf8), command: Self.hookCommand))
    }

    func testUpsertHooksJSONTreatsAWhitespaceOnlyFileAsEmpty() {
        let whitespaceOnly = Data("\n  \n".utf8)

        let data = CodexHookInstaller.upsertHooksJSON(from: whitespaceOnly, command: Self.hookCommand)

        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: data))
    }

    func testUpdateHookConfigsLeavesConfigUntouchedWhenHooksJSONIsInvalid() throws {
        let directory = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let hooksURL = directory.appendingPathComponent("hooks.json")
        let configURL = directory.appendingPathComponent("config.toml")
        let originalConfig = Data("model = \"gpt-5\"\n".utf8)
        try Self.invalidHooksJSON.write(to: hooksURL)
        try originalConfig.write(to: configURL)

        XCTAssertFalse(CodexHookInstaller.updateHookConfigs(hooksJSONAt: hooksURL, configAt: configURL, command: Self.hookCommand))

        XCTAssertEqual(try Data(contentsOf: configURL), originalConfig)
    }

    func testUpdateHooksJSONLeavesAnInvalidFileUntouched() throws {
        let directory = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("hooks.json")
        try Self.invalidHooksJSON.write(to: url)

        _ = CodexHookInstaller.updateHooksJSON(at: url, command: Self.hookCommand)

        XCTAssertEqual(try Data(contentsOf: url), Self.invalidHooksJSON)
    }

    func testUpdateHooksJSONKeepsASymlinkedFileLinked() throws {
        let targetDirectory = try Self.makeTemporaryDirectory()
        let linkDirectory = try Self.makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: targetDirectory)
            try? FileManager.default.removeItem(at: linkDirectory)
        }
        let target = targetDirectory.appendingPathComponent("hooks.json")
        try Data("{}".utf8).write(to: target)
        let link = linkDirectory.appendingPathComponent("hooks.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertTrue(CodexHookInstaller.updateHooksJSON(at: link, command: Self.hookCommand))

        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: try Data(contentsOf: target)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testUpdateHooksJSONWritesThroughASymlinkWhoseTargetDoesNotExistYet() throws {
        let targetDirectory = try Self.makeTemporaryDirectory()
        let linkDirectory = try Self.makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: targetDirectory)
            try? FileManager.default.removeItem(at: linkDirectory)
        }
        // A dotfiles checkout can link the config before the target file is first created.
        let target = targetDirectory.appendingPathComponent("hooks.json")
        let link = linkDirectory.appendingPathComponent("hooks.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertTrue(CodexHookInstaller.updateHooksJSON(at: link, command: Self.hookCommand))

        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: try Data(contentsOf: target)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testUpdateHooksJSONFollowsAChainOfLinksToAMissingTarget() throws {
        let targetDirectory = try Self.makeTemporaryDirectory()
        let linkDirectory = try Self.makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: targetDirectory)
            try? FileManager.default.removeItem(at: linkDirectory)
        }
        let target = targetDirectory.appendingPathComponent("hooks.json")
        let sharedLink = targetDirectory.appendingPathComponent("shared.json")
        let link = linkDirectory.appendingPathComponent("hooks.json")
        try FileManager.default.createSymbolicLink(at: sharedLink, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sharedLink)

        XCTAssertTrue(CodexHookInstaller.updateHooksJSON(at: link, command: Self.hookCommand))

        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: try Data(contentsOf: target)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: sharedLink.path), target.path)
    }

    func testUpdateConfigKeepsASymlinkedConfigLinked() throws {
        let targetDirectory = try Self.makeTemporaryDirectory()
        let linkDirectory = try Self.makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: targetDirectory)
            try? FileManager.default.removeItem(at: linkDirectory)
        }
        let target = targetDirectory.appendingPathComponent("config.toml")
        try Data("model = \"gpt-5\"\n".utf8).write(to: target)
        let link = linkDirectory.appendingPathComponent("config.toml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertTrue(CodexHookInstaller.updateConfig(at: link))

        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: try String(contentsOf: target, encoding: .utf8)))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    func testCodexDirectoryExistsReturnsFalseWhenConfigDirectoryIsMissing() {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        XCTAssertFalse(CodexHookInstaller.codexDirectoryExists(directoryURL: tempRoot))
    }

    func testCodexDirectoryExistsReturnsTrueWhenConfigDirectoryExists() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        XCTAssertTrue(CodexHookInstaller.codexDirectoryExists(directoryURL: tempRoot))
    }

    func testUpsertHooksJSONAddsConfiguredHookCommand() throws {
        let data = CodexHookInstaller.upsertHooksJSON(from: nil, command: "/tmp/mochi-codex-hook.sh")

        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: data))

        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        XCTAssertNotNil(hooks["SessionStart"])
        XCTAssertNotNil(hooks["UserPromptSubmit"])
        XCTAssertNotNil(hooks["Stop"])
        XCTAssertNotNil(hooks["PreToolUse"])
        XCTAssertNotNil(hooks["PostToolUse"])
        XCTAssertNotNil(hooks["PermissionRequest"])
        XCTAssertNotNil(hooks["Interrupt"])
        let sessionStart = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        let hookEntries = try XCTUnwrap(sessionStart.first?["hooks"] as? [[String: Any]])
        XCTAssertEqual(hookEntries.first?["command"] as? String, "/tmp/mochi-codex-hook.sh")
    }

    func testUpsertHooksJSONPreservesExistingEntriesAndAvoidsDuplicates() throws {
        let existing = try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "Stop": [
                    [
                        "hooks": [
                            ["type": "command", "command": "/tmp/mochi-codex-hook.sh"],
                        ],
                    ],
                    [
                        "hooks": [
                            ["type": "command", "command": "echo other"],
                        ],
                    ],
                ],
            ],
        ])

        let updated = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: existing, command: "/tmp/mochi-codex-hook.sh"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: updated) as? [String: Any])
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        let stopHooks = try XCTUnwrap(hooks["Stop"] as? [[String: Any]])

        XCTAssertEqual(stopHooks.count, 2)
        XCTAssertTrue(CodexHookInstaller.isHookInstalled(in: updated))
    }

    func testUpsertFeatureFlagEnablesCodexHooksInExistingFeaturesSection() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        model = "gpt-5.4"

        [features]
        some_other_flag = true
        """)

        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: updated))
        XCTAssertEqual(updated?.contains("some_other_flag = true"), true)
    }

    func testUpsertFeatureFlagAppendsFeaturesSectionWhenMissing() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        model = "gpt-5.4"
        """)

        XCTAssertEqual(updated?.contains("[features]"), true)
        XCTAssertEqual(updated?.contains("hooks = true"), true)
        XCTAssertEqual(updated?.contains("codex_hooks"), false)
    }

    func testUpsertFeatureFlagMigratesLegacyCodexHooksKeyInPlace() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        model = "gpt-5.4"

        [features]
        codex_hooks = true
        js_repl = false
        """)

        XCTAssertEqual(updated, """
        model = "gpt-5.4"

        [features]
        hooks = true
        js_repl = false
        """)
    }

    func testUpsertFeatureFlagDropsLegacyKeyWhenNewKeyAlreadyPresent() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        [features]
        hooks = false
        codex_hooks = true
        """)

        XCTAssertEqual(updated, """
        [features]
        hooks = true

        """)
    }

    func testUpsertFeatureFlagLeavesTopLevelInlineHooksTableAlone() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        hooks = { state = { "/Users/me/.codex/hooks.json:stop:0:0" = { disabled = true } } }

        [features]
        codex_hooks = true
        """)

        XCTAssertEqual(updated, """
        hooks = { state = { "/Users/me/.codex/hooks.json:stop:0:0" = { disabled = true } } }

        [features]
        hooks = true
        """)
    }

    func testUpsertFeatureFlagDoesNotTouchHooksKeysInOtherSections() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        [features]
        js_repl = false

        [plugins.demo]
        hooks = false
        """)

        XCTAssertEqual(updated, """
        [features]
        hooks = true
        js_repl = false

        [plugins.demo]
        hooks = false
        """)
    }

    func testUpsertFeatureFlagHandlesFeaturesHeaderAtEndOfFile() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: "model = \"gpt-5.4\"\n[features]")

        XCTAssertEqual(updated, "model = \"gpt-5.4\"\n[features]\nhooks = true\n")
    }

    func testIsFeatureEnabledOnlyConsidersFeaturesSection() {
        XCTAssertFalse(CodexHookInstaller.isFeatureEnabled(in: "hooks = true\n\n[features]\njs_repl = false\n"))
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: "[features]\nhooks = true\n\n[plugins.demo]\nhooks = false\n"))
        XCTAssertFalse(CodexHookInstaller.isFeatureEnabled(in: "[plugins.demo]\nhooks = true\n"))
    }

    func testUpsertFeatureFlagMigratesCRLFConfigWithoutDuplicatingFeaturesTable() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: "model = \"gpt-5.4\"\r\n\r\n[features]\r\ncodex_hooks = true\r\njs_repl = false\r\n")

        XCTAssertEqual(updated, "model = \"gpt-5.4\"\r\n\r\n[features]\r\nhooks = true\r\njs_repl = false\r\n")
        XCTAssertEqual(updated?.components(separatedBy: "[features]").count, 2)
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: updated))
    }

    func testUpsertFeatureFlagRecognisesFeaturesHeaderWithTrailingComment() {
        let updated = CodexHookInstaller.upsertFeatureFlag(in: """
        [features] # managed by mochi
        js_repl = false
        """)

        XCTAssertEqual(updated, """
        [features] # managed by mochi
        hooks = true
        js_repl = false
        """)
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: updated))
    }

    func testIsFeatureEnabledAcceptsTrailingCommentAndCRLF() {
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: "[features]\nhooks = true # keep\n"))
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: "[features]\r\nhooks = true\r\n"))
        XCTAssertFalse(CodexHookInstaller.isFeatureEnabled(in: "[features]\nhooks = truely\n"))
    }

    func testIsFeatureEnabledIgnoresLegacyKey() {
        XCTAssertFalse(CodexHookInstaller.isFeatureEnabled(in: "[features]\ncodex_hooks = true\n"))
        XCTAssertTrue(CodexHookInstaller.isFeatureEnabled(in: "[features]\nhooks = true\n"))
        XCTAssertFalse(CodexHookInstaller.isFeatureEnabled(in: "[features]\nhooks = false\n"))
    }

    func testUpsertHooksJSONIsIdempotentSoReinstallSkipsRewrite() throws {
        let command = "/tmp/mochi-codex-hook.sh"
        let first = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: nil, command: command))
        let second = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: first, command: command))

        XCTAssertEqual(first, second)
    }

    func testUpsertFeatureFlagIsIdempotentSoReinstallSkipsRewrite() {
        let first = CodexHookInstaller.upsertFeatureFlag(in: nil)
        let second = CodexHookInstaller.upsertFeatureFlag(in: first)

        XCTAssertEqual(first, second)
    }

    func testRemoveManagedHooksJSONKeepsSiblingHookInSameEntry() throws {
        let existing = try JSONSerialization.data(withJSONObject: [
            "hooks": [
                "SessionStart": [
                    [
                        "hooks": [
                            ["type": "command", "command": "/tmp/mochi-codex-hook.sh"],
                            ["type": "command", "command": "echo other"],
                        ],
                    ],
                ],
            ],
        ])

        let updated = try XCTUnwrap(CodexHookInstaller.removeManagedHooksJSON(from: existing))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: updated) as? [String: Any])
        let hooks = try XCTUnwrap(json["hooks"] as? [String: Any])
        let sessionStart = try XCTUnwrap(hooks["SessionStart"] as? [[String: Any]])
        let entryHooks = try XCTUnwrap(sessionStart.first?["hooks"] as? [[String: Any]])

        XCTAssertEqual(sessionStart.count, 1)
        XCTAssertEqual(entryHooks.count, 1)
        XCTAssertEqual(entryHooks.first?["command"] as? String, "echo other")
        XCTAssertFalse(CodexHookInstaller.isHookInstalled(in: updated))
    }

    func testRemoveManagedHooksJSONDropsHooksKeyWhenOnlyMochiHooksExist() throws {
        let existing = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: nil, command: "/tmp/mochi-codex-hook.sh"))

        let updated = try XCTUnwrap(CodexHookInstaller.removeManagedHooksJSON(from: existing))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: updated) as? [String: Any])

        XCTAssertNil(json["hooks"])
        XCTAssertFalse(CodexHookInstaller.isHookInstalled(in: updated))
    }

    func testRemoveManagedHooksJSONReturnsNilWhenNoHooksPresent() throws {
        let existing = try JSONSerialization.data(withJSONObject: ["someOtherKey": "value"])

        XCTAssertNil(CodexHookInstaller.removeManagedHooksJSON(from: existing))
    }

    func testHookCommandQuotesOnlyAPathTheShellWouldSplit() throws {
        // Unchanged for ordinary homes: a new command would make Codex ask everyone to approve the hook again.
        XCTAssertEqual(
            CodexHookInstaller.hookCommand(forScriptAt: "/Users/jo.doe-1/.codex/hooks/mochi-codex-hook.sh"),
            "/Users/jo.doe-1/.codex/hooks/mochi-codex-hook.sh"
        )

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("it's $HOME \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("mochi-codex-hook.sh")
        try Data("#!/bin/sh\necho ran".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let command = CodexHookInstaller.hookCommand(forScriptAt: script.path)

        XCTAssertEqual(runProcess(executable: "/bin/sh", arguments: ["-c", command], timeout: 5), ProcessResult(status: 0, output: Data("ran\n".utf8)))
        let unquoted = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: nil, command: script.path))
        let updated = try XCTUnwrap(CodexHookInstaller.upsertHooksJSON(from: unquoted, command: command))
        XCTAssertEqual(updated, CodexHookInstaller.upsertHooksJSON(from: nil, command: command), "the unquoted hook is replaced")
    }
}
