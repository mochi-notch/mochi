import Foundation
import XCTest
@testable import Mochi

/// Runs the real update helper on throwaway apps. Only the tools that reach the rest of the Mac are swapped out.
final class UpdateHelperScriptTests: XCTestCase {
    private var folder: URL!
    private var target: URL!
    private var stage: URL!
    private var backup: URL!
    private var receipt: URL!
    private var processes: [Process] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi helper \(UUID().uuidString)")
        target = folder.appendingPathComponent("Mochi.app")
        stage = folder.appendingPathComponent(".Mochi-\(UUID().uuidString).app")
        backup = folder.appendingPathComponent(".Mochi-rollback-\(UUID().uuidString).app")
        receipt = folder.appendingPathComponent("work/ready")
        try FileManager.default.createDirectory(at: receipt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeApp(at: target, version: "old")
        try makeApp(at: stage, version: "new")
    }

    override func tearDownWithError() throws {
        for process in processes where process.isRunning { process.terminate() }
        for line in contents("started")?.split(separator: "\n") ?? [] {
            if let pid = Int32(line) { kill(pid, SIGKILL) }
        }
        try FileManager.default.removeItem(at: folder)
    }

    func testBeingStoppedBeforeTheSwapLeavesTheAppInPlace() throws {
        let mochi = try start("/bin/sleep", ["30"])
        let helper = try startHelper(openScript: "exit 0", parent: mochi.processIdentifier)
        XCTAssertTrue(wait(for: 5) { FileManager.default.fileExists(atPath: self.receipt.path + ".installer-ready") })

        // Only the script itself: terminate() would also stop the command it is running, which ends it early.
        kill(helper.processIdentifier, SIGTERM)
        Thread.sleep(forTimeInterval: 0.5)
        mochi.terminate()
        helper.waitUntilExit()

        XCTAssertNotEqual(helper.terminationStatus, 0)
        XCTAssertEqual(version(of: target), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertNil(contents("defaults"))
        XCTAssertTrue(contents("result.txt")?.contains("left untouched") == true)
    }

    func testASuccessfulUpdateKeepsThePreviousVersionAndRecordsWhereItIs() throws {
        let launch = #""$(cd "$app" && pwd -P)/Contents/MacOS/Mochi" 20 & echo $! >> "$folder/started"; touch "$folder/work/ready""#
        let helper = try startHelper(openScript: launch, parent: finishedProcessID())
        helper.waitUntilExit()

        XCTAssertEqual(helper.terminationStatus, 0)
        XCTAssertEqual(version(of: target), "new")
        XCTAssertEqual(version(of: backup), "old")
        XCTAssertEqual(contents("defaults"), "write com.mktaher.mochi updateRollbackPath -string \(backup.path)\n")
        XCTAssertTrue(contents("result.txt")?.contains("installed successfully") == true)
    }

    func testAFailedLaunchRestoresTheAppWithoutTouchingOtherPrograms() throws {
        // Something else that merely mentions Mochi's path, as an editor or a log viewer would.
        let bystander = try start("/bin/sh", ["-c", "sleep 30; : \(target.path)/Contents/MacOS/Mochi"])
        let launch = #"[ -e "$folder/started" ] || { "$(cd "$app" && pwd -P)/Contents/MacOS/Mochi" 20 & echo $! > "$folder/started"; sleep 0.3; kill -0 $! && touch "$folder/was-running"; exit 1; }"#
        let helper = try startHelper(openScript: launch, parent: finishedProcessID())
        helper.waitUntilExit()

        XCTAssertNotEqual(helper.terminationStatus, 0)
        XCTAssertEqual(version(of: target), "old")
        XCTAssertNil(contents("defaults"), "a failed update doesn't replace the version to go back to")
        XCTAssertTrue(contents("result.txt")?.contains("previous app was restored") == true)
        XCTAssertTrue(bystander.isRunning)
        let failed = try XCTUnwrap(contents("started").flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        XCTAssertNotNil(contents("was-running"))
        XCTAssertNotEqual(kill(failed, 0), 0, "the version that failed to start is stopped")
    }

    // MARK: - Helpers

    /// The stand-in for `open` launches by the app's real path, as macOS does. The temporary folder is behind a link.
    private func startHelper(openScript: String, parent: Int32) throws -> Process {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Mochi/Resources/mochi-update.sh")
        var script = try String(contentsOf: source, encoding: .utf8)
        let shared = "folder='\(folder.path)'\nfor app; do :; done\n"
        for (tool, body) in ["open": openScript, "codesign": "exit 0", "defaults": #"echo "$*" >> "$folder/defaults""#] {
            let stub = folder.appendingPathComponent("stub-\(tool)")
            try Data("#!/bin/bash\n\(shared)\(body)\n".utf8).write(to: stub)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
            script = script.replacingOccurrences(of: "/usr/bin/\(tool)", with: "'\(stub.path)'")
        }
        let helper = folder.appendingPathComponent("work/install.sh")
        try Data(script.utf8).write(to: helper)
        return try start("/bin/bash", [
            helper.path, stage.path, target.path, backup.path, folder.appendingPathComponent("result.txt").path,
            receipt.path, String(parent), "update",
        ])
    }

    private func start(_ executable: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        processes.append(process)
        return process
    }

    private func finishedProcessID() throws -> Int32 {
        let process = try start("/usr/bin/true", [])
        process.waitUntilExit()
        return process.processIdentifier
    }

    private func makeApp(at url: URL, version: String) throws {
        let programs = url.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        // A link, because macOS kills a copied system program. The process list still shows the app's own path.
        try FileManager.default.createSymbolicLink(atPath: programs.appendingPathComponent("Mochi").path, withDestinationPath: "/bin/sleep")
        try Data(version.utf8).write(to: url.appendingPathComponent("version"))
    }

    private func version(of app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8)
    }

    private func contents(_ name: String) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func wait(for seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }
}
