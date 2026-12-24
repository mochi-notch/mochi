import Foundation
import XCTest
@testable import Mochi

final class ProcessRunnerTests: XCTestCase {
    // A child blocks once it fills the pipe (64 KB) until someone reads it.
    private static let largeOutputByteCount = 200_000
    private static let commandTimeout: TimeInterval = 2
    private static let shortTimeout: TimeInterval = 0.2
    private static let longRunningSeconds = "5"
    private static let stdoutAfterStderr = "done"

    func testOutputLargerThanThePipeBufferIsReturnedWhole() {
        let output = runProcessWithTimeout(
            executablePath: "/usr/bin/head",
            arguments: ["-c", "\(Self.largeOutputByteCount)", "/dev/zero"],
            commandTimeout: Self.commandTimeout
        )

        XCTAssertEqual(output, Data(count: Self.largeOutputByteCount))
    }

    func testStdoutIsReturnedAfterMoreThanThePipeBufferGoesToStderr() {
        let output = runProcessWithTimeout(
            executablePath: "/bin/sh",
            arguments: ["-c", "head -c \(Self.largeOutputByteCount) /dev/zero >&2; printf '\(Self.stdoutAfterStderr)'"],
            commandTimeout: Self.commandTimeout
        )

        XCTAssertEqual(output, Data(Self.stdoutAfterStderr.utf8))
    }

    func testProcessOutlivingTheTimeoutReturnsNil() {
        let output = runProcessWithTimeout(
            executablePath: "/bin/sleep",
            arguments: [Self.longRunningSeconds],
            commandTimeout: Self.shortTimeout
        )

        XCTAssertNil(output)
    }

    func testProcessThatCannotStartReturnsNil() {
        let output = runProcessWithTimeout(
            executablePath: "/nonexistent/tool",
            arguments: [],
            commandTimeout: Self.commandTimeout
        )

        XCTAssertNil(output)
    }

    func testChildIgnoringTerminationIsKilledSoonAfterTheTimeout() {
        let start = Date()
        let result = runProcess(
            executable: "/bin/sh",
            arguments: ["-c", "trap '' TERM; while :; do sleep 0.1; done"],
            timeout: Self.shortTimeout
        )

        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.shortTimeout + 2)
    }

    func testOutputIsReturnedWhileAGrandchildHoldsThePipeOpen() {
        let output = runProcessWithTimeout(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 4 & printf \(Self.stdoutAfterStderr)"],
            commandTimeout: Self.commandTimeout
        )

        XCTAssertEqual(output, Data(Self.stdoutAfterStderr.utf8))
    }

    func testExitStatusEnvironmentAndFolderReachTheCaller() {
        let result = runProcess(
            executable: "/bin/sh",
            arguments: ["-c", "printf '%s %s' \"$GREETING\" \"$PWD\"; exit 7"],
            environment: ["GREETING": "hello"],
            cwd: "/usr/bin",
            timeout: Self.commandTimeout
        )

        XCTAssertEqual(result, ProcessResult(status: 7, output: Data("hello /usr/bin".utf8)))
    }

    /// gh and agy find their sign-in through HOME, and other tools through PATH.
    func testACommandGetsMochisOwnEnvironmentUnlessGivenAnother() throws {
        let home = try XCTUnwrap(ProcessInfo.processInfo.environment["HOME"])
        let result = runProcess(executable: "/usr/bin/env", arguments: [], timeout: Self.commandTimeout)

        let variables = String(decoding: try XCTUnwrap(result?.output), as: UTF8.self).split(separator: "\n")
        XCTAssertTrue(variables.contains("HOME=\(home)"))
        XCTAssertTrue(variables.contains { $0.hasPrefix("PATH=") })
    }

    func testOneMegabyteArrivesWhole() {
        let result = runProcess(executable: "/usr/bin/head", arguments: ["-c", "1048576", "/dev/zero"], timeout: 5)

        XCTAssertEqual(result?.output.count, 1_048_576)
    }

    func testOutputOfAFailedCommandIsNotReturned() {
        XCTAssertNil(runProcessWithTimeout(
            executablePath: "/bin/sh", arguments: ["-c", "echo '{\"message\":\"Not Found\"}'; exit 1"], commandTimeout: Self.commandTimeout
        ))
    }

    /// A shell's own startup files can leave a failing status behind a perfectly good answer.
    func testShellProbesKeepTheirAnswerWhateverTheExitStatus() {
        let probe = ShellProbeTestHooks.live(commandTimeout: Self.commandTimeout)

        XCTAssertEqual(probe.runProcess("/bin/sh", ["-c", "echo /opt/claude; exit 3"], nil), "/opt/claude\n")
    }

    func testInstallerToolsHaveATimeout() {
        let start = Date()

        XCTAssertThrowsError(try AppInstaller.run("/bin/sleep", ["4"], timeout: Self.shortTimeout))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAppleScriptHasATimeout() async {
        let start = Date()
        let output = await MusicService.runAppleScript("delay 4", timeout: Self.shortTimeout)

        XCTAssertNil(output)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAntigravityUsageGivesUpOnACommandThatIgnoresTermination() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mochi-agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let command = folder.appendingPathComponent("agy")
        try Data("#!/bin/sh\ntrap '' TERM\nfor i in 1 2 3 4 5 6 7 8; do sleep 0.5; done\n".utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)

        let start = Date()
        let status = await AntigravityUsageCLI.fetchStatus(executableURL: command, timeout: Self.shortTimeout)

        XCTAssertNil(status)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
