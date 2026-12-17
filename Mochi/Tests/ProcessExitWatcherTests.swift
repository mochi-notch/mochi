import Foundation
import XCTest
@testable import Mochi

@MainActor
final class ProcessExitWatcherTests: XCTestCase {
    private var watcher: ProcessExitWatcher!

    override func setUp() async throws {
        try await super.setUp()
        watcher = ProcessExitWatcher()
    }

    override func tearDown() async throws {
        watcher.stopAll()
        watcher = nil
        try await super.tearDown()
    }

    func testExitSourceFiresWhenChildExits() async throws {
        let process = try launch("/bin/sleep", arguments: ["0.2"])
        let exited = expectation(description: "exit reported")

        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }

        await fulfillment(of: [exited], timeout: 2)
    }

    func testAlreadyExitedProcessEndsSession() async throws {
        let process = try launch("/usr/bin/true")
        process.waitUntilExit()
        let exited = expectation(description: "exit reported for a process that is already gone")

        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }

        await fulfillment(of: [exited], timeout: 2)
    }

    func testStopCancelsSource() async throws {
        let process = try launch("/bin/sleep", arguments: ["0.2"])
        let exited = expectation(description: "exit not reported after stop")
        exited.isInverted = true

        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }
        watcher.stop(pid: process.processIdentifier)

        await fulfillment(of: [exited], timeout: 1)
        XCTAssertFalse(process.isRunning)
    }

    func testStopCancelsPendingReportForAlreadyExitedProcess() async throws {
        let process = try launch("/usr/bin/true")
        process.waitUntilExit()
        let exited = expectation(description: "exit not reported after stop")
        exited.isInverted = true

        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }
        watcher.stop(pid: process.processIdentifier)

        await fulfillment(of: [exited], timeout: 0.5)
    }

    func testWatchingSamePidTwiceReportsExitOnce() async throws {
        let process = try launch("/bin/sleep", arguments: ["0.2"])
        let exited = expectation(description: "exit reported once")
        exited.assertForOverFulfill = true

        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }
        watcher.watch(pid: process.processIdentifier) {
            exited.fulfill()
        }

        await fulfillment(of: [exited], timeout: 2)
        // Leave time for a duplicate report to arrive and over-fulfill.
        try await Task.sleep(for: .milliseconds(200))
    }

    private func launch(_ path: String, arguments: [String] = []) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        return process
    }
}
