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
}
